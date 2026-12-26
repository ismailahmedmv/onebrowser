using OneBrowser.Core.Browsing;
using OneBrowser.Core.Blocking;
using OneBrowser.Core.Network;
using OneBrowser.Core.Settings;

namespace OneBrowser;

/// <summary>Where things live, and the app-wide objects every window uses.</summary>
public sealed class Services
{
    public static Services? Current { get; private set; }

    /// <summary>Files that ship with the app (next to OneBrowser.exe).</summary>
    public static string AppFolder => AppContext.BaseDirectory;

    /// <summary>The user's data: %LOCALAPPDATA%\OneBrowser (inside the package's own folder when installed from the Store).</summary>
    public static string DataFolder { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "OneBrowser");

    public static string ListsFolder => Path.Combine(AppFolder, "Lists");
    public static string UpdatedListsFolder => Path.Combine(DataFolder, "lists");
    public static string EngineExe => Path.Combine(AppFolder, "Engine", "onecore-host.exe");
    public static string TorFolder => Path.Combine(AppFolder, "Tor");
    public static string LegalFolder => Path.Combine(AppFolder, "Legal");
    public static string PageScriptsFolder => Path.Combine(AppFolder, "PageScripts");

    /// <summary>video-ads.js: runs on every site (ad SDKs and ad tags that video players use).</summary>
    public static Lazy<string?> VideoAdsScript { get; } = new(() => ReadScript("video-ads.js"));
    /// <summary>youtube.js: site-specific, for youtube.com only (the script checks the site itself too).</summary>
    public static Lazy<string?> YouTubeScript { get; } = new(() => ReadScript("youtube.js"));

    public static Lazy<string?> CookieBannersScript { get; } = new(() => ReadScript("cookie-banners.js"));
    private static readonly Lazy<string?> FingerprintTemplate = new(() => ReadScript("fingerprint.js"));
    private static readonly byte[] FingerprintKey = System.Security.Cryptography.RandomNumberGenerator.GetBytes(32);

    /// <summary>
    /// fingerprint.js with a seed of its own for each identity (a private
    /// tab's profile, or a sign-in name for normal tabs), made fresh at each
    /// launch: a site can't link a normal, a private and a Tor tab by it.
    /// </summary>
    public static string? FingerprintScript(string identity)
    {
        var template = FingerprintTemplate.Value;
        if (template == null) return null;
        var mac = System.Security.Cryptography.HMACSHA256.HashData(FingerprintKey, System.Text.Encoding.UTF8.GetBytes(identity));
        var seed = (BitConverter.ToInt32(mac, 0) & int.MaxValue) | 1;
        return template.Replace("__ONE_SEED__", seed.ToString(System.Globalization.CultureInfo.InvariantCulture));
    }
    /// <summary>Mozilla Readability plus One Browser's reading page (reader.js, shared with Android).</summary>
    public static Lazy<string?> ReaderScript { get; } = new(() => ReadScript("reader.js"));

    private static string? ReadScript(string name)
    {
        try { return File.ReadAllText(Path.Combine(PageScriptsFolder, name)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }
    public static string WebDataFolder => Path.Combine(DataFolder, "web");

    public required AppSettings Settings { get; init; }
    public required Blocker Blocker { get; init; }
    public required AppNetwork Network { get; init; }
    public required WebEnvironments Web { get; init; }
    /// <summary>Remote off-switches from the lists manifest (RemoteSwitches.cs).</summary>
    public required RemoteSwitches Switches { get; init; }
    /// <summary>Bookmarks, history and the last session, on this PC only.</summary>
    public required BrowsingLibrary Library { get; init; }
    /// <summary>Known phishing and malware sites; replaced whole after each update, read from any thread.</summary>
    public PhishingList Phishing { get => Volatile.Read(ref _phishing); private set => Volatile.Write(ref _phishing, value); }
    private PhishingList _phishing = PhishingList.Empty;
    private Timer? _listTimer;

    /// <summary>True if a page on this host should show the dangerous-site warning first.</summary>
    public bool IsDangerous(string host) =>
        Settings.WarnDangerousSites && Switches.IsOn(RemoteSwitches.PhishingWarnings) && Phishing.Contains(host);

    public static Task<Services> CreateAsync()
    {
        Directory.CreateDirectory(DataFolder);
        var settings = AppSettings.Load(Path.Combine(DataFolder, "settings.json"));
        // Before any browser opens its data folder.
        RunPendingClear(settings.ClearOnExit);
        ListUpdater.DiscardUnsigned(UpdatedListsFolder);
        var blocker = new Blocker();
        _ = Task.Run(() => blocker.Load(ListsFolder, UpdatedListsFolder));
        var store = new NetworkStore(Path.Combine(DataFolder, "network"), new DpapiSealer());
        var network = new AppNetwork(store, DataFolder);
        var services = new Services
        {
            Settings = settings,
            Blocker = blocker,
            Network = network,
            Web = new WebEnvironments(network, WebDataFolder),
            Switches = new RemoteSwitches(Path.Combine(UpdatedListsFolder, "switches.json")),
            Library = new BrowsingLibrary(Path.Combine(DataFolder, "library")),
        };
        Current = services;
        _ = Task.Run(() => services.Phishing = PhishingList.Load(UpdatedListsFolder));
        // The window opens straight away; tabs wait for the engine (AppNetwork.Started).
        _ = network.StartAsync(EngineExe, TorFolder, DataFolder);
        // Due once a day; checked now and every few hours, for people who leave the app open.
        services._listTimer = new Timer(_ => _ = services.UpdateListsAsync(), null, TimeSpan.Zero, TimeSpan.FromHours(4));
        return Task.FromResult(services);
    }

    private int _updating;

    /// <summary>
    /// Daily list and switch update, through the engine as "app" so the
    /// default country's route and private DNS apply, as on the phones.
    /// </summary>
    private async Task UpdateListsAsync()
    {
        if (Interlocked.Exchange(ref _updating, 1) == 1) return;
        try
        {
            var port = await Network.PortForAsync(OneBrowser.Core.Network.EngineUsers.App);
            using var handler = new HttpClientHandler { Proxy = new System.Net.WebProxy($"http://127.0.0.1:{port}") { Credentials = Network.FrontCredential }, UseProxy = true };
            using var http = new HttpClient(handler) { Timeout = TimeSpan.FromMinutes(2) };
            var updater = new ListUpdater(UpdatedListsFolder, http, switches: Switches, keys: ListUpdater.LoadKeys(Path.Combine(AppFolder, ListUpdater.KeysFile)));
            if (await updater.UpdateIfDueAsync())
            {
                // Parsing takes a moment: never on the window's thread.
                await Task.Run(() =>
                {
                    Blocker.Load(ListsFolder, UpdatedListsFolder);
                    Phishing = PhishingList.Load(UpdatedListsFolder);
                });
            }
        }
        catch (Exception e)
        {
            LogError(e);
        }
        finally
        {
            Volatile.Write(ref _updating, 0);
        }
    }

    // Clearing data that a running browser holds

    private static string PendingClearPath => Path.Combine(DataFolder, "clear-on-start.txt");

    /// <summary>
    /// A browser folder that is in use (its WebView2 process still runs) is
    /// deleted at the next start instead, before anything opens it.
    /// </summary>
    public static void ScheduleClear(string user)
    {
        try
        {
            var users = File.Exists(PendingClearPath) ? File.ReadAllLines(PendingClearPath).ToHashSet() : [];
            if (users.Add(user)) File.WriteAllLines(PendingClearPath, users);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Current?.LogError(e); }
    }

    /// <summary>
    /// Deletes what was scheduled, every normal browser's data if "clear when
    /// One Browser closes" is on, and private tabs' profile folders left by a
    /// crash (private tabs keep nothing once closed).
    /// </summary>
    private static void RunPendingClear(bool clearAll)
    {
        // If the app didn't get to clear when it last closed, its own history goes now.
        if (clearAll) TryDelete(Path.Combine(DataFolder, "library", "history.jsonl"));
        if (!Directory.Exists(WebDataFolder)) { TryDelete(PendingClearPath); return; }
        var pending = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        try { if (File.Exists(PendingClearPath)) pending.UnionWith(File.ReadAllLines(PendingClearPath).Where(l => l.Length > 0)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        var failed = new List<string>();
        foreach (var folder in Directory.GetDirectories(WebDataFolder))
        {
            var name = Path.GetFileName(folder);
            if (name.Contains(DeletingMark, StringComparison.Ordinal))
            {
                // Renamed away last time but not fully deleted: nothing uses it any more.
                TryDeleteFolder(folder);
                continue;
            }
            if (clearAll || pending.Contains(name))
            {
                if (!ClearFolder(folder)) failed.Add(name);
                continue;
            }
            var profiles = Path.Combine(folder, "EBWebView");
            if (!Directory.Exists(profiles)) continue;
            foreach (var p in Directory.GetDirectories(profiles, "private-*")) TryDeleteFolder(p);
        }
        // What couldn't be moved away stays scheduled, so it isn't forgotten.
        try
        {
            if (failed.Count > 0) File.WriteAllLines(PendingClearPath, failed);
            else TryDelete(PendingClearPath);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    private const string DeletingMark = ".deleting-";

    /// <summary>
    /// Moves the folder aside first, so the browser starts with nothing even if
    /// a file in it can't be deleted yet; the moved copy goes at the next start.
    /// False if the folder couldn't even be moved.
    /// </summary>
    private static bool ClearFolder(string folder)
    {
        var aside = folder + DeletingMark + Guid.NewGuid().ToString("N")[..8];
        try { Directory.Move(folder, aside); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return TryDeleteFolder(folder); }
        TryDeleteFolder(aside);
        return true;
    }

    private static void TryDelete(string file)
    {
        try { File.Delete(file); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    internal static bool TryDeleteFolder(string folder)
    {
        try { if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true); return true; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    public void LogError(Exception e)
    {
        try
        {
            File.AppendAllText(Path.Combine(DataFolder, "errors.log"), $"{DateTime.Now:u} {e.GetType().Name}: {e.Message}\n{e.StackTrace}\n\n");
        }
        catch (IOException)
        {
        }
    }
}
