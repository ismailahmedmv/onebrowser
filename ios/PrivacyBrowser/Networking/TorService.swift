import Foundation
import Observation
import Onecore
#if TOR
import CTor
import TorCore
#endif

/// Built-in Tor. On iPhone and iPad it's Tor.framework, running inside the
/// app. On Mac (no Tor.framework for Mac Catalyst) the network engine runs
/// the Tor Project's tor program, bundled in the app (netcore/tor_process.go).
/// Either way Tor's SOCKS port is given to the network engine, which sends
/// Tor profiles' traffic there.
/// Tor can only start once per launch, so turning it off pauses it
/// (DisableNetwork) and setting changes are applied live with SETCONF.
@MainActor
@Observable
final class TorService {
    enum State: Equatable {
        case off
        case starting(progress: Int, summary: String)
        case ready
        case failed(String)
    }

    private(set) var state: State = .off
    private(set) var socksPort = 0
    /// The countries Tor has exits in, as last heard from Tor. Empty until
    /// Tor has connected for the first time.
    private(set) var exitCountries: [TorExitCountry] = TorExitCountry.saved()
    /// Why Tor can't start with the chosen settings, shown in Settings.
    var problem: String?

    #if TOR
    @ObservationIgnored private var thread: TorThread?
    @ObservationIgnored private var controller: TorController?
    /// Settings changed before Tor's control port answered, sent once it does.
    @ObservationIgnored private var pendingConfs: [(String, String)]?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    #else
    @ObservationIgnored private var engineTorStarted = false
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    #endif
    @ObservationIgnored private var transportPorts = "{}"
    @ObservationIgnored private var countriesAsked = Date.distantPast
    @ObservationIgnored private var appliedOptions: [(String, String)] = []
    @ObservationIgnored var onSocksPortChange: ((Int) -> Void)?
    /// Tor has connected.
    @ObservationIgnored var onReady: (() -> Void)?
    /// Tor uses other circuits now: a new address, exit country or bridge.
    @ObservationIgnored var onRouteChange: (() -> Void)?

    private var dataDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Tor", isDirectory: true)
    }

    private var transportStateDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("TorTransports", isDirectory: true)
    }

    /// Starts Tor, or applies new settings if it's running.
    func apply(enabled: Bool, exitCountry: String, bridges: [String]) {
        #if TOR
        if enabled { problem = nil }
        guard enabled else {
            if thread != nil { setConfs([("DisableNetwork", "1")]) }
            state = .off
            return
        }
        let options: [(String, String)]
        do {
            options = try torOptions(exitCountry: exitCountry, bridges: bridges)
        } catch {
            state = .failed(error.localizedDescription)
            return
        }
        if thread == nil {
            start(options)
        } else {
            // Undo what the last settings set, then apply the new ones.
            var confs: [(String, String)] = [("ExitNodes", ""), ("StrictNodes", "0"), ("UseBridges", "0")]
                .filter { reset in !options.contains { $0.0 == reset.0 } }
            confs += options
            confs.append(("DisableNetwork", "0"))
            setConfs(confs)
            if case .ready = state {} else { state = .starting(progress: 0, summary: "Connecting") }
        }
        appliedOptions = options
        #else
        applyWithEngine(enabled: enabled, exitCountry: exitCountry, bridges: bridges)
        #endif
    }

    private func torOptions(exitCountry: String, bridges: [String]) throws -> [(String, String)] {
        if !bridges.isEmpty && transportPorts == "{}" {
            try FileManager.default.createDirectory(at: transportStateDirectory, withIntermediateDirectories: true)
            var error: NSError?
            transportPorts = OnecoreStartBridgeTransports(transportStateDirectory.path, &error)
            if let error { throw error }
        }
        let bridgesJSON = String(decoding: (try? JSONEncoder().encode(bridges)) ?? Data("[]".utf8), as: UTF8.self)
        var error: NSError?
        let text = OnecoreTorrcOptions(exitCountry, bridgesJSON, transportPorts, &error)
        if let error { throw error }
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            return (String(parts[0]), String(parts[1]))
        }
    }

    private static func resource(_ name: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "Tor")
            ?? Bundle.main.url(forResource: name, withExtension: nil)
    }

    #if TOR
    private func start(_ options: [(String, String)]) {
        state = .starting(progress: 0, summary: "Starting")
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)

        let configuration = TorConfiguration()
        configuration.ignoreMissingTorrc = true
        configuration.cookieAuthentication = true
        configuration.autoControlPort = true
        configuration.avoidDiskWrites = true
        configuration.clientOnly = true
        configuration.dataDirectory = dataDirectory
        if let geoip = Self.resource("geoip"), let geoip6 = Self.resource("geoip6") {
            configuration.geoipFile = geoip
            configuration.geoip6File = geoip6
        }
        // IsolateSOCKSAuth (on by default) gives each Tor profile its own circuits.
        var arguments = ["--SocksPort", "auto", "--ClientUseIPv6", "1", "--Log", "notice stdout"]
        for (key, value) in options { arguments += ["--" + key, value] }
        configuration.arguments = NSMutableArray(array: arguments)

        // Left from the last launch: they'd point at a port nobody listens on.
        for name in ["controlport", "control_auth_cookie"] {
            try? FileManager.default.removeItem(at: dataDirectory.appendingPathComponent(name))
        }
        let thread = TorThread(configuration: configuration)
        thread.start()
        self.thread = thread

        Task { await connectController(configuration) }
    }

    private func connectController(_ configuration: TorConfiguration) async {
        // Tor writes its control port and cookie files once it's listening.
        var connected: TorController?
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(100))
            guard let file = configuration.controlPortFile, FileManager.default.fileExists(atPath: file.path),
                  configuration.cookie != nil else { continue }
            let candidate = TorController(controlPortFile: file)
            // Making it connects it already, and connecting twice is an error.
            if candidate.isConnected || (try? candidate.connect()) != nil {
                connected = candidate
                break
            }
        }
        guard let controller = connected, let cookie = configuration.cookie else {
            state = .failed("Tor didn't start.")
            return
        }
        controller.authenticate(with: cookie) { [weak self] success, error in
            Task { @MainActor in
                guard let self else { return }
                guard success else {
                    self.state = .failed(error?.localizedDescription ?? "Couldn't sign in to Tor.")
                    return
                }
                self.controller = controller
                // For the engine's own connection, which gives profiles
                // with a country their circuits.
                OnecoreSetTorControl(Self.controlAddress(configuration.controlPortFile), cookie.map { String(format: "%02x", $0) }.joined())
                self.watch(controller)
                if let pending = self.pendingConfs {
                    self.pendingConfs = nil
                    self.setConfs(pending)
                }
            }
        }
    }

    private func watch(_ controller: TorController) {
        controller.addObserver(forStatusEvents: { [weak self] type, _, action, arguments in
            guard type == "STATUS_CLIENT", action == "BOOTSTRAP" else { return false }
            let progress = Int(arguments?["PROGRESS"] ?? "") ?? 0
            let summary = arguments?["SUMMARY"] ?? ""
            Task { @MainActor in self?.bootstrapped(progress, summary) }
            return true
        })
        // Tor only sends these events once it's asked to.
        controller.listen(forEvents: ["STATUS_CLIENT"], completion: nil)
        followStart(controller)
    }

    /// Asks where Tor is until it has connected. On a slow device an event or
    /// an answer can be missed, and Tor would then seem to stay at 0%.
    private func followStart(_ controller: TorController) {
        startTask?.cancel()
        readStatus(controller)
        startTask = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled else { return }
                switch self.state {
                case .off, .failed: return
                case .ready where self.socksPort != 0: return
                default: self.readStatus(controller, again: true)
                }
            }
        }
    }

    private func bootstrapped(_ progress: Int, _ summary: String) {
        if case .off = state { return }
        state = progress >= 100 ? .ready : .starting(progress: progress, summary: summary)
        if progress >= 100 {
            onReady?()
            loadExitCountries()
        }
    }

    /// Asks how far Tor has got (events only report what's new) and which
    /// port it listens on. The port changes when Tor is turned off and on.
    private func readStatus(_ controller: TorController, again: Bool = false) {
        ask(controller, "status/bootstrap-phase") { [weak self] value in
            let progress = Self.bootstrapProgress(value)
            Task { @MainActor in
                guard let self, let progress else { return }
                // Asking again is only for what was missed.
                if again, case .starting(let known, _) = self.state, known >= progress { return }
                if again, self.state == .ready { return }
                self.bootstrapped(progress, "")
            }
        }
        ask(controller, "net/listeners/socks") { [weak self] value in
            // e.g. "127.0.0.1:49152" (quoted), maybe several.
            let first = value.split(separator: " ").first.map(String.init) ?? ""
            let port = Int(first.trimmingCharacters(in: CharacterSet(charactersIn: "\"")).split(separator: ":").last ?? "") ?? 0
            Task { @MainActor in
                guard let self else { return }
                if again, port == self.socksPort { return }
                self.socksPort = port
                self.onSocksPortChange?(port)
            }
        }
    }

    /// Asks Tor for one value. Not TorController's getInfoForKeys: that takes
    /// the reply to any command for its own, and then answers with nothing.
    private func ask(_ controller: TorController, _ key: String, answer: @escaping @Sendable (String) -> Void) {
        controller.sendCommand("GETINFO", arguments: [key], data: nil) { _, lines, stop in
            guard let value = Self.value(of: key, in: lines) else { return false }
            stop.pointee = true
            answer(value)
            return true
        }
    }

    private func setConfs(_ confs: [(String, String)]) {
        guard let controller else {
            pendingConfs = confs
            return
        }
        let list = confs.map { ["key": $0.0, "value": Self.quoted($0.1)] }
        controller.setConfs(list) { [weak self] success, error in
            let message = error?.localizedDescription
            Task { @MainActor in
                guard let self else { return }
                if success {
                    self.onRouteChange?()
                    self.followStart(controller)
                } else {
                    self.state = .failed(message ?? "Tor didn't accept the settings.")
                }
            }
        }
    }

    #endif

    /// A value for Tor's SETCONF: quoted, since bridge lines have spaces.
    nonisolated static func quoted(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// The value in a reply to GETINFO such as `key=value`, nil if the reply is to something else.
    nonisolated static func value(of key: String, in lines: [Data]) -> String? {
        let start = key + "="
        return lines.lazy.map { String(decoding: $0, as: UTF8.self) }.first { $0.hasPrefix(start) }
            .map { String($0.dropFirst(start.count)) }
    }

    /// The address in Tor's control port file, `PORT=127.0.0.1:49151`.
    nonisolated static func controlAddress(_ file: URL?) -> String {
        guard let file, let text = try? String(contentsOf: file, encoding: .utf8) else { return "" }
        let line = text.split(whereSeparator: \.isNewline).first { $0.hasPrefix("PORT=") }
        return line.map { String($0.dropFirst(5)) } ?? ""
    }

    /// Asks Tor where it has exits, once in a while.
    private func loadExitCountries() {
        guard Date.now.timeIntervalSince(countriesAsked) > 3600 else { return }
        countriesAsked = .now
        Task { [weak self] in
            let json: String? = await Task.detached {
                var error: NSError?
                let json = OnecoreTorExitCountriesJSON(&error)
                return error == nil ? json : nil
            }.value
            guard let self else { return }
            guard let json, let list = TorExitCountry.parse(json), !list.isEmpty else {
                self.countriesAsked = .distantPast
                return
            }
            self.exitCountries = list
            TorExitCountry.save(json)
        }
    }

    /// The percentage in `NOTICE BOOTSTRAP PROGRESS=85 TAG=... SUMMARY="..."`.
    nonisolated static func bootstrapProgress(_ phase: String) -> Int? {
        guard let start = phase.range(of: "PROGRESS=")?.upperBound else { return nil }
        return Int(phase[start...].prefix { $0.isNumber })
    }

    /// Asks Tor for new circuits, so Tor tabs get a new address.
    func newIdentity() {
        #if TOR
        // Not TorController's resetConnection: it also makes Tor reload, which
        // drops the exit country and bridges that setConfs sent.
        controller?.sendCommand("SIGNAL", arguments: ["NEWNYM"], data: nil) { [weak self] _, _, stop in
            stop.pointee = true
            Task { @MainActor in self?.onRouteChange?() }
            return true
        }
        #else
        Task { [weak self] in
            await Task.detached {
                var error: NSError?
                _ = OnecoreTorNewIdentity(&error)
            }.value
            self?.onRouteChange?()
        }
        #endif
    }

    #if !TOR
    // MARK: - Mac: Tor run by the network engine

    private func applyWithEngine(enabled: Bool, exitCountry: String, bridges: [String]) {
        if enabled { problem = nil }
        guard enabled else {
            if engineTorStarted {
                Task.detached {
                    var error: NSError?
                    _ = OnecoreTorDisable(&error)
                }
            }
            state = .off
            return
        }
        let text: String
        do {
            text = try torOptions(exitCountry: exitCountry, bridges: bridges)
                .map { "\($0.0) \($0.1)" }.joined(separator: "\n")
        } catch {
            state = .failed(error.localizedDescription)
            return
        }
        // Copied into the app by the "Bundle tor" build step (tools/fetch_tor_mac.sh).
        guard let torPath = Bundle.main.url(forAuxiliaryExecutable: "tor")?.path else {
            state = .failed("Tor is missing from this build of the app.")
            return
        }
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let dataPath = dataDirectory.path
        let geoipPath = Self.resource("geoip")?.deletingLastPathComponent().path ?? ""
        if case .ready = state {} else { state = .starting(progress: 0, summary: "Starting") }
        engineTorStarted = true
        Task { [weak self] in
            let (message, port) = await Task.detached { () -> (String?, Int) in
                var error: NSError?
                // Starts tor, or applies the new options if it's running.
                _ = OnecoreStartTor(torPath, dataPath, geoipPath, text, &error)
                return (error?.localizedDescription, OnecoreTorSocksPort())
            }.value
            guard let self else { return }
            if let message {
                self.state = .failed(message)
                return
            }
            self.onRouteChange?()
            if port != self.socksPort {
                self.socksPort = port
                self.onSocksPortChange?(port)
            }
            self.watchEngineTor()
        }
    }

    /// Follows Tor's progress: often while it connects, then now and then
    /// in case it stops.
    private func watchEngineTor() {
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                let json = await Task.detached { OnecoreTorStatusJSON() }.value
                guard let self, let status = try? JSONDecoder().decode(EngineTorStatus.self, from: Data(json.utf8)) else { return }
                if case .off = self.state { return }
                if !status.running {
                    self.state = .failed(status.error.isEmpty ? "Tor stopped." : status.error)
                    if self.socksPort != 0 {
                        self.socksPort = 0
                        self.onSocksPortChange?(0)
                    }
                    self.engineTorStarted = false
                    return
                }
                if status.progress >= 100 {
                    let isNew = self.state != .ready
                    self.state = .ready
                    if isNew {
                        self.onReady?()
                        self.loadExitCountries()
                    }
                } else {
                    self.state = .starting(progress: status.progress, summary: status.summary)
                }
                try? await Task.sleep(for: status.progress >= 100 ? .seconds(5) : .milliseconds(500))
            }
        }
    }

    private struct EngineTorStatus: Decodable {
        var running: Bool
        var progress: Int
        var summary: String
        var error: String
    }
    #endif
}

/// A country Tor can leave from, and how many exits it has there.
struct TorExitCountry: Codable, Hashable, Identifiable {
    var code: String
    var exits: Int
    var id: String { code }

    /// How the list describes it.
    var detail: String {
        switch exits {
        case 50...: "Many exits"
        case 10...: "Some exits"
        default: "Few, may be slow"
        }
    }

    private static let key = "torExitCountries"

    static func parse(_ json: String) -> [TorExitCountry]? {
        try? JSONDecoder().decode([TorExitCountry].self, from: Data(json.utf8))
    }

    static func saved() -> [TorExitCountry] {
        UserDefaults.standard.string(forKey: key).flatMap(parse) ?? []
    }

    static func save(_ json: String) { UserDefaults.standard.set(json, forKey: key) }
}

/// Bridges the user chose, from the bundled list or their own lines.
enum TorBridges {
    /// The Tor Project's built-in bridges, refreshed from the network when
    /// possible and otherwise from the copy in the app.
    static func builtin(_ transport: String) -> [String] {
        if let cached = UserDefaults.standard.data(forKey: "torBuiltinBridges"),
           let map = try? JSONDecoder().decode([String: [String]].self, from: cached),
           let lines = map[transport], !lines.isEmpty {
            return lines
        }
        guard let url = Bundle.main.url(forResource: "tor-bridges", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [] }
        return map[transport] ?? []
    }

    /// Asks the Tor Project for its current built-in bridges, over Tor when its
    /// SOCKS port is given. Without one the network sees the question, so only
    /// do that when the person picks a bridge.
    static func refresh(torPort: Int? = nil) async {
        UserDefaults.standard.set(Date.now, forKey: askedKey)
        let json: String? = await Task.detached {
            var error: NSError?
            let out = if let torPort { OnecoreBuiltinBridgesThroughTor(torPort, &error) } else { OnecoreBuiltinBridges(&error) }
            return error == nil ? out : nil
        }.value
        if let json { UserDefaults.standard.set(Data(json.utf8), forKey: "torBuiltinBridges") }
    }

    private static let askedKey = "torBridgesAsked"

    /// A day or more since the app last asked, also if no answer came. A time
    /// in the future comes from a clock that was wrong then.
    static func isRefreshDue(now: Date = .now) -> Bool {
        guard let asked = UserDefaults.standard.object(forKey: askedKey) as? Date else { return true }
        return !(0..<86_400).contains(now.timeIntervalSince(asked))
    }

    static func lines(for mode: BridgeMode, custom: String) throws -> [String] {
        switch mode {
        case .none: return []
        case .snowflake, .webtunnel:
            let lines = builtin(mode.rawValue)
            if lines.isEmpty {
                throw NSError(domain: "Tor", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "There are no built-in bridges of this type yet. Choose another type, or paste your own bridges."])
            }
            return lines
        case .custom:
            var error: NSError?
            let json = OnecoreParseBridgeLines(custom, &error)
            if let error { throw error }
            return (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
        }
    }
}
