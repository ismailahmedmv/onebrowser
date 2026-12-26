using OneBrowser.Core.Network;
using OneBrowser.Core.Settings;
using Sentry;

namespace OneBrowser;

/// <summary>
/// Crash reports for fixing bugs, sent to Sentry only when the user has
/// turned on "Send crash reports". Nothing starts, and nothing leaves the
/// PC, while the switch is off.
///
/// A report holds the error itself (stack trace, app version, Windows
/// version) and nothing about the person: no browsing history, URLs, page
/// titles, search terms, proxy or server details, IP addresses, computer or
/// account names. <see cref="CrashScrubber"/> removes anything like that from
/// the text of a report before it is sent. The same rules are in the
/// iPhone/Mac and Android apps.
/// </summary>
internal static class CrashReporting
{
    /// <summary>
    /// The Sentry project's DSN: project onebrowser-windows in org delevance
    /// (Sentry > Project Settings > Client Keys). A
    /// DSN only lets an app send reports, so it isn't a secret. Empty means
    /// crash reporting is left out of the build.
    /// </summary>
    private const string Dsn = "https://33b4929d6884d5ccf842a64972f9945d@o4512606591647744.ingest.us.sentry.io/4512606617600000";

    private static IDisposable? _sdk;
    /// <summary>Counts switch changes, so a start that finishes after the switch went off is dropped.</summary>
    private static int _generation;

    public static bool IsAvailable => Dsn.Length > 0;

    /// <summary>
    /// Starts or stops reporting to match the user's choice. Reports go
    /// through the engine as "app" (the default country, Tor included), never
    /// straight from this PC, so reporting starts once the engine has a port.
    /// </summary>
    public static void Apply(bool enabled, AppNetwork network)
    {
        if (!IsAvailable) return;
        var generation = Interlocked.Increment(ref _generation);
        if (!enabled)
        {
            Interlocked.Exchange(ref _sdk, null)?.Dispose();
            return;
        }
        if (_sdk == null) _ = StartAsync(network, generation);
    }

    private static async Task StartAsync(AppNetwork network, int generation)
    {
        int port;
        try { port = await network.PortForAsync(EngineUsers.App); }
        catch (EngineException) { return; } // No route: nothing is sent.
        if (generation != Volatile.Read(ref _generation) || _sdk != null) return;
        _sdk = Start(port);
    }

    /// <summary>Errors the app survives (it keeps its tabs open) are sent too, as errors rather than crashes.</summary>
    public static void Report(Exception e)
    {
        if (_sdk != null) SentrySdk.CaptureException(e);
    }

    private static IDisposable Start(int enginePort)
    {
        var version = typeof(CrashReporting).Assembly.GetName().Version?.ToString(3) ?? "0.0.0";
        return SentrySdk.Init(o =>
        {
            o.Dsn = Dsn;
            o.HttpProxy = new System.Net.WebProxy($"http://127.0.0.1:{enginePort}");
            o.Release = $"app.onebrowser.windows@{version}";
#if DEBUG
            o.Environment = "debug";
#else
            o.Environment = "production";
#endif
            // A desktop app: one user, one scope for the whole process.
            o.IsGlobalModeEnabled = true;

            // Errors only: no personal data, no activity trail, no
            // performance data, nothing added to the app's own requests.
            o.SendDefaultPii = false;
            o.ServerName = "";
            o.MaxBreadcrumbs = 0;
            o.AutoSessionTracking = false;
            o.TracesSampleRate = null;
            o.CaptureFailedRequests = false;
            o.SendClientReports = false;
            o.SetBeforeBreadcrumb(_ => null);
            // No list of loaded libraries: their paths can hold the account name.
            o.ReportAssembliesMode = ReportAssembliesMode.None;
            o.SetBeforeSend(Clean);
        });
    }

    private static SentryEvent? Clean(SentryEvent e)
    {
        e.User = new SentryUser();
        e.Request = new SentryRequest();
        e.ServerName = null;
        e.TransactionName = null;
        e.Contexts.Device.Name = null;
        e.Contexts.Device.DeviceUniqueIdentifier = null;
        e.Contexts.App.Hash = null;
        e.Modules.Clear();
        foreach (var key in e.Extra.Keys.ToList()) e.SetExtra(key, null);
        if (e.Message != null)
        {
            e.Message = new SentryMessage { Formatted = CrashScrubber.Scrub(e.Message.Formatted ?? e.Message.Message ?? "") };
        }
        foreach (var exception in e.SentryExceptions ?? [])
        {
            if (exception.Value != null) exception.Value = CrashScrubber.Scrub(exception.Value);
            ScrubFrames(exception.Stacktrace);
        }
        foreach (var thread in e.SentryThreads ?? [])
        {
            if (thread.Name != null) thread.Name = CrashScrubber.Scrub(thread.Name);
            ScrubFrames(thread.Stacktrace);
        }
        // Where the app's files are on this PC can include the account name.
        foreach (var image in e.DebugImages ?? [])
        {
            if (image.CodeFile != null) image.CodeFile = CrashScrubber.Scrub(image.CodeFile);
            if (image.DebugFile != null) image.DebugFile = CrashScrubber.Scrub(image.DebugFile);
        }
        return e;
    }

    /// <summary>File names stay (they're the build machine's, and give line numbers); a home folder in them doesn't.</summary>
    private static void ScrubFrames(SentryStackTrace? stack)
    {
        foreach (var frame in stack?.Frames ?? [])
        {
            if (frame.AbsolutePath != null) frame.AbsolutePath = CrashScrubber.Scrub(frame.AbsolutePath);
            if (frame.FileName != null) frame.FileName = CrashScrubber.Scrub(frame.FileName);
            frame.Vars.Clear();
        }
    }
}
