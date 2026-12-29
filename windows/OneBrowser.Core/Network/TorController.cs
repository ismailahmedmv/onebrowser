using System.Text.Json;
using System.Text.Json.Nodes;

namespace OneBrowser.Core.Network;

/// <summary>
/// Built-in Tor. The Tor Project's own tor.exe (from the Tor Expert Bundle)
/// ships in the app; the network engine starts and controls it, and runs the
/// bridge transports. Tor's SOCKS port then goes into the engine config so
/// Tor profiles reach it.
/// </summary>
public sealed class TorController
{
    private EngineHost _host;
    private readonly string _torFolder;
    private readonly string _dataFolder;
    private string? _runningOptions;
    private string? _cachedBridges;
    private CancellationTokenSource? _watch;

    public TorController(EngineHost host, string torFolder, string dataFolder)
    {
        _host = host;
        _torFolder = torFolder;
        _dataFolder = dataFolder;
    }

    public enum Phase { Off, Starting, Ready, Failed }

    /// <summary>A restarted engine helper: Tor went with the old one, so it starts again on the next apply.</summary>
    public void Attach(EngineHost host)
    {
        _watch?.Cancel();
        _host = host;
        _runningOptions = null;
        State = Phase.Off;
        SocksPort = 0;
        Changed?.Invoke();
    }

    public Phase State { get; private set; } = Phase.Off;
    public int Progress { get; private set; }
    public string Summary { get; private set; } = "";
    public int SocksPort { get; private set; }

    public event Action? Changed;
    /// <summary>Tor's SOCKS port became known or changed; the engine config needs it.</summary>
    public event Action? PortChanged;

    private string TorExe => Path.Combine(_torFolder, "tor.exe");
    private string GeoIpFolder => Path.Combine(_torFolder, "data");
    private string TorData => Path.Combine(_dataFolder, "tor");
    private string TransportState => Path.Combine(_dataFolder, "tor-transports");

    /// <summary>Starts Tor, restarts it with new options, or stops it.</summary>
    public async Task ApplyAsync(bool enabled, string exitCountry, IReadOnlyList<string> bridges)
    {
        if (!enabled)
        {
            if (State != Phase.Off) await DisableAsync();
            return;
        }
        try
        {
            var transportPorts = new JsonObject();
            if (bridges.Count > 0)
            {
                Directory.CreateDirectory(TransportState);
                transportPorts = await _host.CallAsync("startBridgeTransports", new JsonObject { ["stateDir"] = TransportState }) as JsonObject ?? [];
            }
            var options = (await _host.CallAsync("torrcOptions", new JsonObject
            {
                ["exitCountry"] = exitCountry,
                ["bridges"] = new JsonArray(bridges.Select(b => (JsonNode?)b).ToArray()),
                ["transportPorts"] = transportPorts,
            }))?.GetValue<string>() ?? "";
            if (options == _runningOptions && State is Phase.Starting or Phase.Ready) return;

            if (!File.Exists(TorExe)) throw new EngineException("Tor is missing from this build.");
            Directory.CreateDirectory(TorData);
            State = Phase.Starting;
            Progress = 0;
            Summary = "Starting";
            Changed?.Invoke();
            // Starts tor.exe, or applies the new options to the one already running.
            var result = await _host.CallAsync("startTor", new JsonObject
            {
                ["torPath"] = TorExe,
                ["dataDir"] = TorData,
                ["geoipDir"] = Directory.Exists(GeoIpFolder) ? GeoIpFolder : "",
                ["options"] = options,
            });
            SocksPort = (int?)result?["socksPort"] ?? 0;
            _runningOptions = options;
            Watch();
        }
        catch (Exception e) when (e is EngineException or JsonException or InvalidOperationException)
        {
            // Tor may still run with the old options (an exit country or bridge
            // the person just changed): stop it, so Tor tabs fail instead.
            _watch?.Cancel();
            _runningOptions = null;
            try { await _host.CallAsync("torDisable"); } catch (EngineException) { }
            SocksPort = 0;
            State = Phase.Failed;
            Summary = e.Message;
            Changed?.Invoke();
        }
    }

    /// <summary>Pauses Tor (no network) but keeps it ready, so turning it back on is quick.</summary>
    public async Task DisableAsync()
    {
        _watch?.Cancel();
        _runningOptions = null;
        try { await _host.CallAsync("torDisable"); } catch (EngineException) { }
        State = Phase.Off;
        Changed?.Invoke();
    }

    /// <summary>Where Tor has exits, or all countries while it isn't connected.</summary>
    public async Task<IReadOnlyList<TorExitCountry>> CountriesAsync()
    {
        if (State == Phase.Ready && _countries == null)
        {
            try { _countries = await _host.CallAsync("torCountries"); }
            catch (EngineException) { }
        }
        return TorExitCountry.List(_countries);
    }

    private JsonNode? _countries;

    /// <summary>New Tor circuits, so sites see a different address.</summary>
    public Task NewIdentityAsync() => _host.CallAsync("torNewIdentity");

    /// <summary>Follows Tor's start-up until it's connected or fails.</summary>
    private void Watch()
    {
        _watch?.Cancel();
        var cts = _watch = new CancellationTokenSource();
        _ = Task.Run(async () =>
        {
            while (!cts.IsCancellationRequested)
            {
                try
                {
                    var status = await _host.CallAsync("torStatus", cancel: cts.Token) as JsonObject;
                    var port = (int?)await _host.CallAsync("torSocksPort", cancel: cts.Token) ?? 0;
                    if (port != SocksPort)
                    {
                        SocksPort = port;
                        PortChanged?.Invoke();
                    }
                    var progress = (int?)status?["progress"] ?? 0;
                    var summary = (string?)status?["summary"] ?? "";
                    var error = (string?)status?["error"];
                    if (!string.IsNullOrEmpty(error))
                    {
                        State = Phase.Failed;
                        Summary = error;
                    }
                    else
                    {
                        Progress = progress;
                        Summary = summary;
                        State = progress >= 100 ? Phase.Ready : Phase.Starting;
                    }
                    Changed?.Invoke();
                    if (State is Phase.Ready or Phase.Failed) return;
                }
                catch (Exception e) when (e is EngineException or OperationCanceledException) { return; }
                await Task.Delay(500, cts.Token).ContinueWith(_ => { });
            }
        });
    }

    /// <summary>
    /// Built-in bridges for a transport: fresh ones from the Tor Project if
    /// fetched this run, else the list in the Tor Expert Bundle
    /// (pluggable_transports/pt_config.json).
    /// </summary>
    public IReadOnlyList<string> BuiltinBridges(string transport)
    {
        var fromCache = Pick(_cachedBridges, transport);
        if (fromCache.Count > 0) return fromCache;
        var ptConfig = Path.Combine(_torFolder, "pluggable_transports", "pt_config.json");
        try
        {
            if (File.Exists(ptConfig) && JsonNode.Parse(File.ReadAllText(ptConfig)) is JsonObject o && o["bridges"] is JsonObject b)
                return Pick(b.ToJsonString(), transport);
        }
        catch (Exception e) when (e is IOException or JsonException) { }
        return [];
    }

    /// <summary>Asks the Tor Project for its current bridges.</summary>
    public async Task<bool> RefreshBridgesAsync()
    {
        try
        {
            _cachedBridges = (await _host.CallAsync("builtinBridges"))?.ToJsonString();
            return true;
        }
        catch (EngineException)
        {
            return false;
        }
    }

    internal static IReadOnlyList<string> Pick(string? json, string transport)
    {
        if (string.IsNullOrEmpty(json)) return [];
        try
        {
            if (JsonNode.Parse(json) is not JsonObject o) return [];
            // Only Snowflake and WebTunnel are used; obfs4 and meek were removed with the GPL code.
            if (o[transport] is not JsonArray lines) return [];
            return lines.Select(l => (string?)l ?? "").Where(l => l.Length > 0).ToList();
        }
        catch (JsonException)
        {
            return [];
        }
    }
}
