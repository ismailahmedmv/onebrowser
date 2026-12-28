using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace OneBrowser.Core.Network;

/// <summary>
/// Ties the country profiles, the network engine and Tor together, and
/// decides which sign-in name (and so which local port) each tab uses.
///
/// WebView2 sets its proxy per browser process, so tabs are grouped by
/// sign-in name: "app" for tabs that follow the default profile, a profile
/// id for tabs with a country of their own, and "group-…" for a tab group.
/// Each name has its own browser data folder and port.
/// </summary>
public sealed class AppNetwork
{
    private readonly string _portsPath;
    private readonly Dictionary<string, int> _ports;
    private readonly object _portsLock = new();
    private readonly SemaphoreSlim _applyLock = new(1, 1);

    public AppNetwork(NetworkStore store, string dataFolder)
    {
        Store = store;
        _portsPath = Path.Combine(dataFolder, "ports.json");
        _ports = LoadPorts();
    }

    public NetworkStore Store { get; }
    public EngineHost? Host { get; private set; }
    public TorController? Tor { get; private set; }

    /// <summary>The password browsers give the engine. New each launch.</summary>
    public string Token { get; } = Convert.ToHexString(RandomNumberGenerator.GetBytes(24)).ToLowerInvariant();

    /// <summary>
    /// The password the local ports ask for, so other programs on the PC
    /// can't send traffic through the user's servers. New each launch.
    /// </summary>
    public string FrontPassword { get; } = Convert.ToHexString(RandomNumberGenerator.GetBytes(24)).ToLowerInvariant();

    /// <summary>The realm the local ports name in their challenge, so a website's own sign-in prompt is never answered with the password.</summary>
    public string FrontRealm { get; } = "One Browser " + Convert.ToHexString(RandomNumberGenerator.GetBytes(8)).ToLowerInvariant();

    public const string FrontUser = "onebrowser";

    /// <summary>For the app's own downloads through a local port.</summary>
    public System.Net.NetworkCredential FrontCredential => new(FrontUser, FrontPassword);

    /// <summary>True when a sign-in challenge comes from a local port, not a website.</summary>
    public bool IsFrontChallenge(string? challenge) =>
        challenge != null && challenge.Contains($"realm=\"{FrontRealm}\"", StringComparison.Ordinal);

    public IReadOnlyList<DnsPreset> DnsPresets { get; private set; } = [];

    /// <summary>Null when the engine is running; otherwise why it isn't.</summary>
    public string? Problem { get; private set; }

    public event Action? Changed;

    /// <summary>
    /// After a restart of the helper, a sign-in name's old port was taken by
    /// another program. Browsers still point there, so their tabs must close
    /// (whoever holds the port would see their traffic). Raised off the UI thread.
    /// </summary>
    public event Action<string>? PortLost;

    private readonly HashSet<string> _lost = [];

    /// <summary>True while the sign-in name's browser points at a port another program took.</summary>
    public bool IsLost(string? user)
    {
        if (user == null) return false;
        lock (_lost) return _lost.Contains(user);
    }

    private readonly TaskCompletionSource _started = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private string? _hostPath;
    private string? _torFolder;
    private string? _dataFolder;
    private readonly List<DateTimeOffset> _restarts = [];
    /// <summary>Ports handed to browsers this run; a restarted engine must open the same ones.</summary>
    private readonly HashSet<string> _listening = [];
    private bool _paused;

    /// <summary>Done once the first start has finished (well or not).</summary>
    public Task Started => _started.Task;

    /// <summary>Starts the helper and the engine. Call once at launch; the window needn't wait for it.</summary>
    public async Task StartAsync(string hostPath, string torFolder, string dataFolder)
    {
        // Set before anything else, so a browser asking for its port straight
        // away waits for the start instead of being told there's no engine.
        _hostPath = hostPath;
        _torFolder = torFolder;
        _dataFolder = dataFolder;
        try
        {
            await Task.Run(StartHostAsync);
        }
        finally
        {
            _started.TrySetResult();
        }
    }

    private async Task StartHostAsync()
    {
        try
        {
            var host = EngineHost.Start(_hostPath!);
            Host = host;
            host.Exited += () => _ = OnHostExitedAsync(host);
            DnsPresets = DnsPreset.ParseList(await host.DnsPresetsJsonAsync());
            if (Tor == null)
            {
                Tor = new TorController(host, _torFolder!, _dataFolder!);
                Tor.Changed += () => Changed?.Invoke();
                Tor.PortChanged += () => _ = ApplyEngineAsync();
            }
            else
            {
                Tor.Attach(host);
            }
            await ApplyAsync();
            // Browsers opened before a restart still point at their old ports.
            string[] users;
            lock (_listening) users = [.. _listening];
            foreach (var user in users)
            {
                try { await PortForAsync(user, exact: true); }
                catch (EngineException) { }
            }
        }
        catch (Exception e) when (e is EngineException or System.ComponentModel.Win32Exception or IOException)
        {
            Problem = "The network engine didn't start: " + e.Message;
            Changed?.Invoke();
        }
    }

    /// <summary>The helper crashed: start it again (a few times), so browsing carries on without a restart.</summary>
    private async Task OnHostExitedAsync(EngineHost dead)
    {
        if (!ReferenceEquals(dead, Host) || _closing) return;
        var now = DateTimeOffset.UtcNow;
        _restarts.RemoveAll(t => now - t > TimeSpan.FromMinutes(10));
        if (_restarts.Count >= 3)
        {
            Problem = "The network engine keeps stopping. Restart One Browser to browse again.";
            Changed?.Invoke();
            return;
        }
        _restarts.Add(now);
        Problem = "The network engine stopped. Starting it again…";
        Changed?.Invoke();
        await Task.Delay(TimeSpan.FromSeconds(_restarts.Count));
        await StartHostAsync();
    }

    private bool _closing;

    /// <summary>Stops the helper for good (the app is closing).</summary>
    public async Task CloseAsync()
    {
        _closing = true;
        if (Host != null) await Host.DisposeAsync();
    }

    /// <summary>Applies the current settings without dropping open pages.</summary>
    public async Task ApplyAsync()
    {
        if (Host == null) return;
        await _applyLock.WaitAsync();
        try
        {
            if (Store.ProfilesUnreadable)
            {
                // Without the profiles the engine can't know the chosen route;
                // the app's own requests (list updates, crash reports) stop too.
                await RefusedAsync(new EngineException("Your country profiles couldn't be opened."));
                return;
            }
            var torPort = 0;
            if (Tor != null)
            {
                await Tor.ApplyAsync(Store.Prefs.TorEnabled, Store.Prefs.TorExitCountry, BridgeLinesOrThrow());
                torPort = Tor.SocksPort;
            }
            await SendConfigAsync(Store.EngineConfig(Token, torPort, DnsPresets, Store.Prefs.DefaultProfileId));
        }
        catch (EngineException e)
        {
            await RefusedAsync(e);
        }
        finally
        {
            _applyLock.Release();
            Changed?.Invoke();
        }
    }

    private async Task SendConfigAsync(string config)
    {
        await Host!.StartAsync(config);
        Problem = null;
        if (_paused)
        {
            await Host.CallAsync("pause", new JsonObject { ["paused"] = false });
            _paused = false;
        }
    }

    /// <summary>
    /// The engine refused the new settings. It would keep using the old
    /// ones, which may be the route the person just turned off, so every
    /// page stops until settings it accepts are saved.
    /// </summary>
    private async Task RefusedAsync(EngineException e)
    {
        Problem = e.Message + " Pages are stopped until this is fixed.";
        try
        {
            if (Host is { HasExited: false } host) await host.CallAsync("pause", new JsonObject { ["paused"] = true });
            _paused = true;
        }
        catch (EngineException)
        {
        }
    }

    /// <summary>Hands the engine a fresh config (Tor's port changed) without touching Tor.</summary>
    private async Task ApplyEngineAsync()
    {
        if (Host == null) return;
        await _applyLock.WaitAsync();
        try
        {
            await SendConfigAsync(Store.EngineConfig(Token, Tor?.SocksPort ?? 0, DnsPresets, Store.Prefs.DefaultProfileId));
        }
        catch (EngineException e)
        {
            await RefusedAsync(e);
        }
        finally
        {
            _applyLock.Release();
        }
        Changed?.Invoke();
    }

    /// <summary>
    /// The sign-in name for a tab: its group's, else its own country
    /// profile's if that still exists, else "app" (the default profile).
    /// </summary>
    public string UserFor(string? countryId, string? groupId, string? ruleId = null)
    {
        var group = Store.Group(groupId);
        if (ruleId != null) return group?.RuleUser(ruleId) ?? ruleId;
        if (group != null) return group.EngineUser;
        if (countryId != null && Store.Profile(countryId) != null) return countryId;
        return EngineUsers.App;
    }

    /// <summary>The profile a tab goes out through, for its label.</summary>
    public CountryProfile EffectiveProfile(string? countryId, string? groupId, string? ruleId = null)
    {
        if (Store.RuleTarget(ruleId) is { } rule) return rule;
        var group = Store.Group(groupId);
        if (group != null) return Store.ProfileFor(group);
        return Store.Profile(countryId) ?? Store.DefaultProfile;
    }

    /// <summary>
    /// The profile a site rule puts a tab on when it opens a page on
    /// <paramref name="host"/>, or null if the tab goes its own way. The whole
    /// page goes through it, not only what comes from the site itself, so
    /// nothing on the page sees the real address.
    /// A rule to Direct covers the site's own addresses only, as the engine
    /// does by itself: the rest of the page would lose its protection.
    /// </summary>
    /// <param name="current">What the tab is on now by a rule.</param>
    /// <param name="stays">
    /// Keep that on sites without a rule: while the page itself leads there (a
    /// sign-in, a payment, a redirect), not the person.
    /// </param>
    public string? RuleAfter(string? host, string? current, string? countryId, string? groupId, bool stays)
    {
        if (Store.ProfilesUnreadable) return current;
        if (Store.RuleProfile(host) is { } rule && rule.Kind != ProfileKind.Direct)
            return rule.Id == EffectiveProfile(countryId, groupId).Id ? null : rule.Id;
        return stays && Store.RuleTarget(current) != null && Store.Prefs.Rules.Any(r => r.ProfileId == current) ? current : null;
    }

    /// <summary>The local port for a sign-in name; the same as last launch when it's free.</summary>
    /// <param name="exact">Only the remembered port will do: a browser already points at it.</param>
    public async Task<int> PortForAsync(string user, bool exact = false)
    {
        if (_hostPath != null) await Started;
        var host = Host;
        if (host == null && _hostPath == null) throw new EngineException(Problem ?? "The network engine isn't running.");
        lock (_listening) _listening.Add(user);
        int wanted;
        lock (_portsLock) _ports.TryGetValue(user, out wanted);
        if (host is { HasExited: false })
        {
            try
            {
                var port = await host.ListenAsAsync(user, wanted, FrontPassword, FrontRealm, exact && wanted > 0);
                if (port != wanted) RememberPort(user, port);
                lock (_lost) _lost.Remove(user);
                return port;
            }
            catch (EngineException) when (exact && !host.HasExited)
            {
                // Its browser points at a port someone else holds now: stop it.
                lock (_lost) _lost.Add(user);
                lock (_listening) _listening.Remove(user);
                lock (_portsLock) { _ports.Remove(user); }
                PortLost?.Invoke(user);
                throw;
            }
            catch (EngineException) when (host.HasExited)
            {
                // It stopped while asked: fall through to the port it will open again.
            }
        }
        // The engine is down or starting again. The browser gets the port the
        // restarted engine will open for it (pages fail until then), rather
        // than a dead one it would keep until One Browser restarts.
        if (wanted == 0)
        {
            wanted = FreePort();
            RememberPort(user, wanted);
        }
        return wanted;
    }

    private void RememberPort(string user, int port)
    {
        lock (_portsLock)
        {
            _ports[user] = port;
            try { SavePorts(); }
            // Only costs the same port next launch.
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }

    private static int FreePort()
    {
        var listener = new System.Net.Sockets.TcpListener(System.Net.IPAddress.Loopback, 0);
        listener.Start();
        try { return ((System.Net.IPEndPoint)listener.LocalEndpoint).Port; }
        finally { listener.Stop(); }
    }

    /// <summary>
    /// The bridge lines, or an error when a bridge setting is chosen but
    /// gives none: Tor must not quietly start without the bridge someone
    /// relies on.
    /// </summary>
    private IReadOnlyList<string> BridgeLinesOrThrow()
    {
        if (!Store.Prefs.TorEnabled || Store.Prefs.BridgeMode == BridgeMode.None) return BridgeLines();
        var lines = BridgeLines();
        if (lines.Count == 0)
            throw new EngineException(Store.Prefs.BridgeMode == BridgeMode.Custom
                ? "No bridges are entered, so Tor wasn't started. Add your bridge lines or choose another bridge type."
                : $"No {Store.Prefs.BridgeMode.DisplayName} bridges were found, so Tor wasn't started. Choose another bridge type or add your own.");
        return lines;
    }

    /// <summary>The bridge lines for the chosen bridge setting.</summary>
    public IReadOnlyList<string> BridgeLines()
    {
        var mode = Store.Prefs.BridgeMode;
        if (mode == BridgeMode.None) return [];
        if (mode == BridgeMode.Custom)
            return Store.Prefs.CustomBridges.Split('\n').Select(l => l.Trim()).Where(l => l.Length > 0).ToList();
        return Tor?.BuiltinBridges(mode.Key) ?? [];
    }

    private Dictionary<string, int> LoadPorts()
    {
        try
        {
            if (File.Exists(_portsPath) && JsonNode.Parse(File.ReadAllText(_portsPath)) is JsonObject o)
                return o.Where(kv => kv.Value is JsonValue v && v.TryGetValue<int>(out _))
                    .ToDictionary(kv => kv.Key, kv => (int)kv.Value!);
        }
        catch (Exception e) when (e is IOException or JsonException) { }
        return [];
    }

    private void SavePorts()
    {
        var o = new JsonObject();
        foreach (var (k, v) in _ports) o[k] = v;
        Settings.AtomicFile.Write(_portsPath, o.ToJsonString());
    }
}
