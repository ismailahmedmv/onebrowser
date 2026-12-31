import Foundation
import Observation

/// Keeps the network engine and Tor in step with the user's settings.
@MainActor
@Observable
final class AppNetwork {
    let profiles: ProfileStore
    let engine = NetworkEngine()
    let tor = TorService()

    init(profiles: ProfileStore) {
        self.profiles = profiles
        tor.onSocksPortChange = { [weak self] _ in
            self?.applyEngine()
            self?.keepBridgesFresh()
        }
        tor.onReady = { [weak self] in self?.keepBridgesFresh() }
        tor.onRouteChange = { [weak self] in self?.engine.closeConnections(of: BrowsingProfile.torID) }
    }

    /// Asks for fresh bridges over Tor, about once a day while Tor uses the
    /// built-in ones. Tor is connected, so it keeps the bridges it has and
    /// takes the new ones the next time it's set up.
    private func keepBridgesFresh() {
        guard profiles.torEnabled, profiles.bridgeMode.isBuiltin, tor.state == .ready, tor.socksPort != 0,
              TorBridges.isRefreshDue() else { return }
        let port = tor.socksPort
        Task { await TorBridges.refresh(torPort: port) }
    }

    var privateDNSOn: Bool { profiles.dohURL(presets: engine.dnsPresets) != nil }

    /// Whether Direct tabs go through the engine too: for private DNS, and for
    /// sites that always use a profile, which only the engine can send there.
    /// Also while the profiles can't be read, so nothing goes out.
    var directThroughEngine: Bool { privateDNSOn || !profiles.rules.isEmpty || profiles.unreadable }

    /// Call at launch and after any change to profiles, DNS or Tor.
    func apply() {
        guard !profiles.unreadable else { return applyEngine() }
        do {
            let bridges = try TorBridges.lines(for: profiles.bridgeMode, custom: profiles.customBridges)
            tor.apply(enabled: profiles.torEnabled, exitCountry: profiles.torExitCountry, bridges: bridges)
        } catch {
            // Without the bridges the user asked for, Tor stays off rather
            // than connecting openly.
            tor.apply(enabled: false, exitCountry: "", bridges: [])
            tor.problem = profiles.torEnabled ? error.localizedDescription : nil
        }
        applyEngine()
    }

    /// Call when the app comes back on screen: iOS can take the engine's port
    /// away while the app is suspended. Cheap when nothing is wrong.
    func refresh() {
        applyEngine()
        keepBridgesFresh()
    }

    /// True while the engine keeps its old settings (`hold`).
    @ObservationIgnored private(set) var isHeld = false
    @ObservationIgnored private var rebuildAfterHold = false

    /// Keeps the engine on its old settings for a moment, whoever asks for the
    /// new ones, and then calls `change`: once, also for calls in between.
    func hold(rebuildAll: Bool, then change: @escaping @MainActor (_ rebuildAll: Bool) -> Void) {
        rebuildAfterHold = rebuildAfterHold || rebuildAll
        guard !isHeld else { return }
        isHeld = true
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            isHeld = false
            let rebuildAll = rebuildAfterHold
            rebuildAfterHold = false
            change(rebuildAll)
        }
    }

    private func applyEngine() {
        if profiles.unreadable {
            engine.refuse(ProfileStore.unreadableMessage)
        } else if !isHeld {
            engine.apply(profiles, torSocksPort: tor.socksPort)
        }
    }

    /// Short status for a profile, shown beside it in lists.
    func status(of profile: BrowsingProfile) -> String? {
        if case .failed(let message) = engine.state, profile.usesProxy { return message }
        if profile.kind == .tor {
            if let problem = tor.problem { return problem }
            switch tor.state {
            case .off: return "Off"
            case .starting(let progress, _): return "Connecting \(progress)%"
            case .ready: return nil
            case .failed(let message): return message
            }
        }
        return nil
    }
}
