using Microsoft.Web.WebView2.Core;
using OneBrowser.Core.Network;

namespace OneBrowser;

/// <summary>
/// One WebView2 browser process per sign-in name ("app", a country profile,
/// or a tab group). Each has its own data folder, so cookies never cross
/// between countries or groups, and its own proxy port on the engine.
/// Private tabs run in their sign-in's process, each in a throwaway InPrivate
/// profile of its own.
/// </summary>
public sealed class WebEnvironments(AppNetwork network, string dataFolder)
{
    /// <summary>A port nothing listens on: pages fail instead of going around the engine.</summary>
    private const int DeadPort = 9;

    private readonly Dictionary<string, Task<CoreWebView2Environment>> _environments = [];

    public Task<CoreWebView2Environment> ForUserAsync(string user)
    {
        if (!_environments.TryGetValue(user, out var task) || task.IsFaulted)
        {
            task = CreateAsync(user);
            _environments[user] = task;
        }
        return task;
    }

    public IEnumerable<string> Users => _environments.Keys;

    /// <summary>The next tab for this sign-in name starts a new browser process (once the old one has closed).</summary>
    public void Forget(string user) => _environments.Remove(user);

    private async Task<CoreWebView2Environment> CreateAsync(string user)
    {
        int port;
        try
        {
            port = await network.PortForAsync(user);
        }
        catch (EngineException)
        {
            port = DeadPort;
        }
        var options = new CoreWebView2EnvironmentOptions
        {
            AdditionalBrowserArguments = string.Join(' ',
                $"--proxy-server=http://127.0.0.1:{port}",
                // Pages can't reach programs on this computer around the engine (which refuses them).
                "--proxy-bypass-list=<-loopback>",
                // WebRTC may only use the proxy, so calls and video chats can't reveal the real address.
                "--force-webrtc-ip-handling-policy=disable_non_proxied_udp",
                "--webrtc-ip-handling-policy=disable_non_proxied_udp",
                // No DNS prefetching or pre-connecting around the engine.
                "--dns-prefetch-disable"),
            // Crash reports stay on this PC instead of going to Microsoft.
            IsCustomCrashReportingEnabled = true,
            EnableTrackingPrevention = true,
        };
        var folder = Path.Combine(dataFolder, user);
        Directory.CreateDirectory(folder);
        return await CoreWebView2Environment.CreateWithOptionsAsync("", folder, options);
    }

    /// <summary>Clears history, cookies and site data of every normal tab.</summary>
    public async Task ClearAllAsync(IEnumerable<CoreWebView2Profile> profiles)
    {
        foreach (var profile in profiles)
        {
            try { await profile.ClearBrowsingDataAsync(); }
            catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
        }
    }
}
