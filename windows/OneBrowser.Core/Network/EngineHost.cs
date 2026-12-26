using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace OneBrowser.Core.Network;

/// <summary>An error the network engine returned.</summary>
public sealed class EngineException(string message) : Exception(message);

/// <summary>
/// Runs the network engine's helper program (onecore-host.exe, built from
/// netcore/cmd/onecore-host) and talks to it: one JSON request per line on
/// its input, one answer per line on its output. The helper quits by itself
/// when this app's end of the pipe closes, so it never outlives the browser.
/// </summary>
public sealed class EngineHost : IAsyncDisposable
{
    private readonly ConcurrentDictionary<long, TaskCompletionSource<JsonNode?>> _pending = new();
    private readonly SemaphoreSlim _writeLock = new(1, 1);
    private readonly Process _process;
    private long _nextId;

    /// <summary>One line per engine event; never holds passwords or tokens.</summary>
    public event Action<string>? Log;

    /// <summary>The helper stopped (crashed or was killed).</summary>
    public event Action? Exited;

    public bool HasExited => _process.HasExited;

    private EngineHost(Process process)
    {
        _process = process;
        _process.EnableRaisingEvents = true;
        _process.Exited += (_, _) =>
        {
            foreach (var (id, tcs) in _pending)
                if (_pending.TryRemove(id, out _)) tcs.TrySetException(new EngineException("The network engine stopped."));
            Exited?.Invoke();
        };
        _ = Task.Run(ReadLoop);
    }

    /// <summary>Starts the helper at <paramref name="path"/>.</summary>
    public static EngineHost Start(string path)
    {
        var info = new ProcessStartInfo(path)
        {
            UseShellExecute = false,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true,
            StandardOutputEncoding = System.Text.Encoding.UTF8,
        };
        var process = Process.Start(info) ?? throw new EngineException("The network engine didn't start.");
        // Go writes crashes to stderr; keep reading it so the pipe never fills.
        process.ErrorDataReceived += (_, _) => { };
        process.BeginErrorReadLine();
        return new EngineHost(process);
    }

    private async Task ReadLoop()
    {
        try
        {
            while (await _process.StandardOutput.ReadLineAsync().ConfigureAwait(false) is { } line)
            {
                JsonObject? msg;
                try { msg = JsonNode.Parse(line) as JsonObject; }
                catch (JsonException) { continue; }
                if (msg == null) continue;
                if (msg["log"] is JsonValue log)
                {
                    Log?.Invoke(log.ToString());
                    continue;
                }
                var id = msg["id"] is JsonValue idv && idv.TryGetValue<long>(out var n) ? n : 0;
                if (!_pending.TryRemove(id, out var tcs)) continue;
                if (msg["error"] is JsonValue err && err.ToString() is { Length: > 0 } text) tcs.TrySetException(new EngineException(text));
                else tcs.TrySetResult(msg["result"]?.DeepClone());
            }
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException or InvalidOperationException)
        {
        }
    }

    /// <summary>How long a call may take when the caller gives no limit of its own.</summary>
    public static TimeSpan DefaultTimeout { get; set; } = TimeSpan.FromSeconds(90);

    /// <summary>Calls an engine method and returns its result. Without a token, gives up after <see cref="DefaultTimeout"/>.</summary>
    public async Task<JsonNode?> CallAsync(string method, JsonObject? parameters = null, CancellationToken cancel = default)
    {
        if (!cancel.CanBeCanceled)
        {
            using var timeout = new CancellationTokenSource(DefaultTimeout);
            try
            {
                return await CallAsync(method, parameters, timeout.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (timeout.IsCancellationRequested)
            {
                throw new EngineException("The network engine didn't answer.");
            }
        }
        var id = Interlocked.Increment(ref _nextId);
        var tcs = new TaskCompletionSource<JsonNode?>(TaskCreationOptions.RunContinuationsAsynchronously);
        _pending[id] = tcs;
        var request = new JsonObject { ["id"] = id, ["method"] = method, ["params"] = parameters ?? new JsonObject() };
        await _writeLock.WaitAsync(cancel).ConfigureAwait(false);
        try
        {
            if (_process.HasExited) throw new EngineException("The network engine stopped.");
            await _process.StandardInput.WriteLineAsync(request.ToJsonString()).ConfigureAwait(false);
            await _process.StandardInput.FlushAsync(cancel).ConfigureAwait(false);
        }
        catch (IOException)
        {
            _pending.TryRemove(id, out _);
            throw new EngineException("The network engine stopped.");
        }
        finally
        {
            _writeLock.Release();
        }
        using (cancel.Register(() => { if (_pending.TryRemove(id, out var t)) t.TrySetCanceled(cancel); }))
            return await tcs.Task.ConfigureAwait(false);
    }

    // Typed helpers. JSON strings from the engine come back as JSON text.

    public async Task<string> VersionAsync() => (await CallAsync("version"))?.ToString() ?? "";

    /// <summary>Starts the engine, or applies a new config, and returns its port.</summary>
    public async Task<int> StartAsync(string configJson)
    {
        var r = await CallAsync("start", new JsonObject { ["config"] = JsonNode.Parse(configJson) });
        return (int?)r?["port"] ?? 0;
    }

    public Task UpdateAsync(string configJson) =>
        CallAsync("update", new JsonObject { ["config"] = JsonNode.Parse(configJson) });

    /// <summary>A port of its own for a sign-in name; <paramref name="wanted"/> is the port it had before.</summary>
    /// <remarks>With a password, the port only serves requests that carry it (any user name).</remarks>
    /// <remarks>With <paramref name="exact"/>, a taken <paramref name="wanted"/> port fails instead of picking another.</remarks>
    public async Task<int> ListenAsAsync(string user, int wanted = 0, string? password = null, string? realm = null, bool exact = false)
    {
        var args = new JsonObject { ["user"] = user, ["port"] = wanted };
        if (exact) args["exact"] = true;
        if (!string.IsNullOrEmpty(password))
        {
            args["password"] = password;
            args["realm"] = realm;
        }
        var r = await CallAsync("listenAs", args);
        return (int?)r?["port"] ?? 0;
    }

    public async Task<TestResult> TestProfileAsync(string id, int timeoutMs = 20000)
    {
        var r = await CallAsync("testProfile", new JsonObject { ["id"] = id, ["timeoutMs"] = timeoutMs });
        return TestResult.From(r as JsonObject);
    }

    public async Task<string> DnsPresetsJsonAsync() => (await CallAsync("dnsPresets"))?.ToJsonString() ?? "[]";

    public async Task<CountryProfile> ParseLinkAsync(string link)
    {
        var r = await CallAsync("parseLink", new JsonObject { ["link"] = link }) as JsonObject
            ?? throw new EngineException("That link wasn't understood.");
        r["id"] = Guid.NewGuid().ToString();
        return new CountryProfile(r);
    }

    /// <summary>Lists the servers in an account the user already has.</summary>
    public async Task<IReadOnlyList<CountryProfile>> ImportAccountAsync(string method, JsonObject parameters)
    {
        var r = await CallAsync(method, parameters) as JsonArray ?? [];
        return r.OfType<JsonObject>().Select(o =>
        {
            var copy = (JsonObject)o.DeepClone();
            copy["id"] = Guid.NewGuid().ToString();
            return new CountryProfile(copy);
        }).ToList();
    }

    public async ValueTask DisposeAsync()
    {
        try
        {
            _process.StandardInput.Close();
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(3));
            await _process.WaitForExitAsync(timeout.Token).ConfigureAwait(false);
        }
        catch (Exception e) when (e is OperationCanceledException or InvalidOperationException or IOException)
        {
        }
        if (!_process.HasExited)
        {
            try { _process.Kill(); } catch (InvalidOperationException) { }
        }
        _process.Dispose();
    }
}

/// <summary>What testing a profile found.</summary>
public sealed record TestResult(bool Ok, long LatencyMs, string? Ip, string? Country, string? Error, string? SshHostKey)
{
    public static TestResult From(JsonObject? o)
    {
        if (o == null) return new TestResult(false, 0, null, null, "No answer from the network engine.", null);
        string? S(string key) => o[key] is JsonValue v && v.TryGetValue<string>(out var s) && s.Length > 0 ? s : null;
        return new TestResult(
            o["ok"] is JsonValue ok && ok.TryGetValue<bool>(out var b) && b,
            o["latencyMs"] is JsonValue l && l.TryGetValue<long>(out var ms) ? ms : 0,
            S("ip"), S("country"), S("error"), S("sshHostKey"));
    }
}
