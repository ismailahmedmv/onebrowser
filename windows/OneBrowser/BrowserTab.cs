using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;
using OneBrowser.Core.Blocking;
using OneBrowser.Core.Browsing;

namespace OneBrowser;

/// <summary>
/// One tab: a WebView2 control plus everything One Browser does to its
/// pages. Blocking, HTTPS Only, link cleaning, pop-up rules and element
/// hiding all happen here, the same way as on the phones.
/// </summary>
public sealed class BrowserTab
{
    private readonly Services _services;
    private readonly string? _openerProfile;
    private CoreWebView2? _core;
    private string? _pageUrl;
    private string? _pageHost;
    private string _hidingCss = "";
    private bool _shieldsUp = true;
    /// <summary>https address the tab was upgraded to, and the http address it came from.</summary>
    private readonly Dictionary<string, string> _upgraded = [];
    /// <summary>Sites the user let load over http this session.</summary>
    private static readonly HashSet<string> HttpAllowed = new(StringComparer.OrdinalIgnoreCase);
    /// <summary>Dangerous sites the user chose to open anyway, in this tab only (as on Android).</summary>
    private readonly HashSet<string> _dangerAllowed = new(StringComparer.OrdinalIgnoreCase);
    /// <summary>
    /// One of our own pages (start, HTTPS Only, warning) is showing, or about
    /// to: only then are its messages accepted, so a site's about:blank or
    /// data: page can't send them.
    /// </summary>
    private bool _ownPage, _ownPageNext;
    /// <summary>The address the showing warning page is about; "continue anyway" works only for it.</summary>
    private string? _dangerUrl;
    /// <summary>For a pop-up: the opener's page, whose rules apply while the pop-up is about:blank.</summary>
    private string? _openerUrl, _openerHost;

    /// <param name="openerProfile">For a pop-up that keeps its opener: the opener's profile, which WebView2 requires.</param>
    public BrowserTab(Services services, bool isPrivate, string? countryId, string? groupId, string? openerProfile = null)
    {
        _services = services;
        _openerProfile = openerProfile;
        IsPrivate = isPrivate;
        CountryId = countryId;
        GroupId = groupId;
        View = new WebView2();
    }

    public WebView2 View { get; }
    public bool IsPrivate { get; }
    public string? CountryId { get; }
    public string? GroupId { get; }
    public string Title { get; private set; } = "New tab";
    public string Url { get; private set; } = "";
    public int BlockedOnPage { get; private set; }
    public bool IsLoading { get; private set; }
    public CoreWebView2? Core => _core;
    public string? PageHost => _pageHost;
    public string? PageUrl => _pageUrl;
    /// <summary>The engine sign-in name (and browser data folder) this tab runs under.</summary>
    public string? User { get; private set; }
    /// <summary>The WebView2 profile name; a pop-up that keeps its opener must use the same.</summary>
    public string? ProfileName { get; private set; }

    /// <summary>The title, address, loading state or blocked count changed.</summary>
    public event Action<BrowserTab>? Changed;
    /// <summary>The page asked for a new window that should open as a tab.</summary>
    public event Action<BrowserTab, string>? OpenInNewTab;
    /// <summary>
    /// The page opened a window that should be a tab. The handler takes a
    /// deferral, makes the tab and sets <c>NewWindow</c> to its CoreWebView2.
    /// </summary>
    public event Action<BrowserTab, CoreWebView2NewWindowRequestedEventArgs>? NewWindowWanted;
    /// <summary>A pop-up was stopped; the address is what it wanted to open.</summary>
    public event Action<BrowserTab, string>? PopupBlocked;
    /// <summary>
    /// A page in a private tab, or one going out through Tor, a proxy or a
    /// server, wants to open another app. The handler
    /// asks, and opens the address itself if allowed (WebView2 is told not to).
    /// </summary>
    public event Action<BrowserTab, CoreWebView2LaunchingExternalUriSchemeEventArgs>? OtherAppWanted;

    /// <summary>A private tab, or one that goes out through Tor: another app would skip that.</summary>
    public bool IsSensitive => IsPrivate || _services.Network.EffectiveProfile(CountryId, GroupId).Kind != OneBrowser.Core.Network.ProfileKind.Direct;
    public event Action<BrowserTab, bool>? FullScreenChanged;
    /// <summary>A web page finished loading, or its title arrived: for history (normal tabs only).</summary>
    public event Action<BrowserTab>? PageVisited;

    /// <summary>Showing the reader version of a page (F9).</summary>
    public bool IsReader { get; private set; }
    private bool _readerNext;
    /// <summary>Addresses of this tab's reader pages, so Back and Forward into one keep its Reader state.</summary>
    private readonly List<string> _readerUris = [];
    /// <summary>The last navigation loaded: an error page's title isn't history.</summary>
    private bool _lastLoadOk;

    /// <summary>Sets up WebView2 in the right browser process and profile.</summary>
    public async Task InitializeAsync()
    {
        var user = _services.Network.UserFor(CountryId, GroupId);
        User = user;
        var environment = await _services.Web.ForUserAsync(user);
        var options = environment.CreateCoreWebView2ControllerOptions();
        if (IsPrivate)
        {
            // Its own InPrivate profile: nothing shared with other tabs, nothing kept after it closes.
            // (A sign-in pop-up shares its opener's, so the two pages can talk.)
            options.IsInPrivateModeEnabled = true;
            options.ProfileName = _openerProfile ?? "private-" + Guid.NewGuid().ToString("N");
        }
        else
        {
            options.ProfileName = "default";
        }
        ProfileName = options.ProfileName;
        await View.EnsureCoreWebView2Async(environment, options);
        var core = View.CoreWebView2;
        _core = core;
        if (IsClosed)
        {
            // Closed while WebView2 was starting: its private profile goes now too.
            if (_openerProfile == null) DeletePrivateData();
            try { View.Close(); }
            catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
            return;
        }

        var s = core.Settings;
        s.IsPasswordAutosaveEnabled = false;
        s.IsGeneralAutofillEnabled = !IsPrivate;
        s.IsStatusBarEnabled = true;
        s.AreDevToolsEnabled = true;
        // SmartScreen sends each address to Microsoft; the user can turn it off in Settings.
        s.IsReputationCheckingRequired = _services.Settings.SmartScreen;
        core.Profile.PreferredTrackingPreventionLevel = CoreWebView2TrackingPreventionLevel.Strict;

        core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All, CoreWebView2WebResourceRequestSourceKinds.All);
        core.WebResourceRequested += OnWebResourceRequested;
        core.NavigationStarting += OnNavigationStarting;
        core.NavigationCompleted += OnNavigationCompleted;
        core.DOMContentLoaded += OnDomContentLoaded;
        core.NewWindowRequested += OnNewWindowRequested;
        core.BasicAuthenticationRequested += OnBasicAuthenticationRequested;
        core.LaunchingExternalUriScheme += OnLaunchingExternalUriScheme;
        core.DocumentTitleChanged += (_, _) =>
        {
            Title = Clean(core.DocumentTitle, Url);
            Changed?.Invoke(this);
            if (!IsPrivate && _pageHost != null && _lastLoadOk) PageVisited?.Invoke(this);
        };
        core.SourceChanged += (_, _) => { Url = core.Source; Changed?.Invoke(this); };
        core.HistoryChanged += (_, _) => Changed?.Invoke(this);
        core.WebMessageReceived += OnWebMessageReceived;
        core.ContainsFullScreenElementChanged += (_, _) => FullScreenChanged?.Invoke(this, core.ContainsFullScreenElement);
        await UpdatePageScriptsAsync(core);
    }

    public void Navigate(string url)
    {
        if (_core == null) return;
        try { _core.Navigate(url); }
        catch (ArgumentException) { _core.Navigate(_services.Settings.SearchEngine.SearchUrl(url)); }
    }

    /// <summary>Opens what the user typed: an address or a search.</summary>
    public void Open(string typed)
    {
        var url = AddressParser.UrlFor(typed, _services.Settings.SearchEngine);
        if (url != null) Navigate(url);
    }

    public void ShowBlank()
    {
        Title = IsPrivate ? "Private tab" : "New tab";
        if (_core != null) ShowOwn(_core, StartPage.Html(IsPrivate));
    }

    /// <summary>Shows one of our own pages; only these may send the app messages.</summary>
    private void ShowOwn(CoreWebView2 core, string html, string? dangerUrl = null)
    {
        _ownPageNext = true;
        _dangerUrl = dangerUrl;
        core.NavigateToString(html);
    }

    /// <summary>
    /// For a pop-up that keeps its opener: blocking follows the opener's page
    /// until the pop-up loads an address of its own.
    /// </summary>
    public void AdoptOpener(string? url, string? host)
    {
        if (host == null || url == null) return;
        _openerUrl = url;
        _openerHost = host;
        SetPage(url, host);
        IsLoading = false;
    }

    /// <summary>
    /// WebView2 applies request filters added before NewWindow is set only to
    /// the old document, so they are added again once the tab is the pop-up.
    /// </summary>
    public void RenewRequestFilter()
    {
        if (_core == null) return;
        try
        {
            _core.RemoveWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All, CoreWebView2WebResourceRequestSourceKinds.All);
            _core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All, CoreWebView2WebResourceRequestSourceKinds.All);
        }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.Runtime.InteropServices.COMException)
        {
            _services.LogError(e);
        }
    }

    /// <summary>
    /// Shows the page as plain text and pictures (Mozilla Readability, as on
    /// Android). False if the page has no article.
    /// </summary>
    public async Task<bool> ShowReaderAsync()
    {
        var script = Services.ReaderScript.Value;
        if (_core == null || script == null || _pageHost == null) return false;
        try
        {
            var result = await _core.ExecuteScriptAsync(script);
            var html = System.Text.Json.JsonSerializer.Deserialize<string?>(result);
            if (string.IsNullOrEmpty(html)) return false;
            _readerNext = true;
            _core.NavigateToString(html);
            return true;
        }
        catch (Exception e) when (e is InvalidOperationException or ArgumentException or System.Text.Json.JsonException or System.Runtime.InteropServices.COMException)
        {
            _readerNext = false;
            return false;
        }
    }

    /// <summary>Back from the reader version to the page.</summary>
    public void LeaveReader()
    {
        if (IsReader && _core?.CanGoBack == true) _core.GoBack();
    }

    /// <summary>Locked private tabs hide their page until Windows Hello unlocks them.</summary>
    public void SetHidden(bool hidden) => View.Visibility = hidden ? Microsoft.UI.Xaml.Visibility.Collapsed : Microsoft.UI.Xaml.Visibility.Visible;

    /// <summary>
    /// A private tab's profile (cookies, cache, site data) is deleted from
    /// disk now, not just at the next start. WebView2 finishes the job when
    /// the browser process exits, and keeps trying at later starts if a file
    /// is held open.
    /// </summary>
    public void DeletePrivateData()
    {
        if (!IsPrivate || _core == null) return;
        try { _core.Profile.Delete(); }
        catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException)
        {
            // The start-up sweep removes it instead.
            _services.LogError(e);
        }
    }

    /// <summary>
    /// The local port asks this browser for its password (once per profile);
    /// a website's own sign-in prompt is left to WebView2's dialog.
    /// </summary>
    private void OnBasicAuthenticationRequested(CoreWebView2 sender, CoreWebView2BasicAuthenticationRequestedEventArgs e)
    {
        if (!_services.Network.IsFrontChallenge(e.Challenge)) return;
        if (_services.Network.IsLost(User))
        {
            // The port is someone else's now: never give them the password.
            e.Cancel = true;
            return;
        }
        e.Response.UserName = OneBrowser.Core.Network.AppNetwork.FrontUser;
        e.Response.Password = _services.Network.FrontPassword;
    }

    /// <summary>Set by Close; a tab can close before WebView2 has started.</summary>
    public bool IsClosed { get; private set; }

    public void Close()
    {
        IsClosed = true;
        try { View.Close(); }
        catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
    }

    private static string Clean(string? title, string url) =>
        string.IsNullOrWhiteSpace(title) || title.StartsWith("data:", StringComparison.Ordinal) ? (Site.HostOf(url) ?? "New tab") : title;

    // Navigation

    private void OnNavigationStarting(CoreWebView2 sender, CoreWebView2NavigationStartingEventArgs e)
    {
        var uri = e.Uri;
        _lastLoadOk = false;
        if (!Uri.TryCreate(uri, UriKind.Absolute, out var parsed) || (parsed.Scheme != "http" && parsed.Scheme != "https"))
        {
            _ownPage = _ownPageNext;
            _ownPageNext = false;
            if (_readerNext)
            {
                _readerUris.Add(uri);
                if (_readerUris.Count > 20) _readerUris.RemoveAt(0);
            }
            IsReader = _readerNext || _readerUris.Contains(uri);
            _readerNext = false;
            if (!_ownPage) _dangerUrl = null;
            // A pop-up the opener writes into keeps the opener's blocking.
            if (uri == "about:blank" && _openerHost != null) SetPage(_openerUrl!, _openerHost);
            else SetPage(uri, null);
            return;
        }
        _ownPage = false;
        _ownPageNext = false;
        _dangerUrl = null;
        IsReader = false;
        _readerNext = false;
        var settings = _services.Settings;
        if (_services.Network.Store.ProfilesUnreadable)
        {
            // Better no page than one that goes out directly by mistake.
            e.Cancel = true;
            ShowOwn(sender, StartPage.MessageHtml("Your country profiles couldn't be opened", NetworkDialog.UnreadableMessage));
            return;
        }
        // A form being sent (POST) can't be re-sent by a new navigation without losing it.
        var isForm = e.RequestHeaders.Contains("Content-Type");
        // Follows the setting from the next page on, without reopening the tab.
        if (sender.Settings.IsReputationCheckingRequired != settings.SmartScreen)
            sender.Settings.IsReputationCheckingRequired = settings.SmartScreen;

        if (!isForm && settings.CleanTrackingLinks && LinkCleaner.Clean(uri) is { } cleaned && cleaned != uri)
        {
            e.Cancel = true;
            sender.Navigate(cleaned);
            return;
        }

        if (settings.HttpsOnly && parsed.Scheme == "http" && !Site.IsLocal(parsed.Host) && !HttpAllowed.Contains(parsed.Host))
        {
            e.Cancel = true;
            if (isForm)
            {
                // Don't send a form unencrypted, and don't turn it into a plain visit either.
                ShowOwn(sender, StartPage.NoHttpsHtml(uri));
                return;
            }
            var https = new UriBuilder(parsed) { Scheme = "https", Port = parsed.IsDefaultPort ? -1 : parsed.Port }.Uri.AbsoluteUri;
            _upgraded[https] = uri;
            sender.Navigate(https);
            return;
        }

        if (!_dangerAllowed.Contains(parsed.Host) && _services.IsDangerous(parsed.Host))
        {
            e.Cancel = true;
            Title = "Dangerous site";
            ShowOwn(sender, StartPage.DangerHtml(uri), dangerUrl: uri);
            return;
        }

        SetPage(uri, parsed.Host);
    }

    // Page scripts ("Block video ads")

    private readonly List<string> _scriptIds = [];
    private string? _scriptsState;

    /// <summary>
    /// Adds or removes the page scripts so they match the settings, the remote
    /// switches and the site's Shields. They apply to documents created after
    /// this, in every frame, before the page's own scripts.
    /// </summary>
    private async Task UpdatePageScriptsAsync(CoreWebView2 core)
    {
        var s = _services.Settings;
        var sw = _services.Switches;
        var video = _shieldsUp && s.BlockVideoAds;
        // Each script runs only while its setting, the site's Shields and its remote switch allow it.
        (string Key, string? Script)[] wanted =
        [
            ("v", video && sw.IsOn(RemoteSwitches.VideoAds) ? Services.VideoAdsScript.Value : null),
            ("y", video && sw.IsOn(RemoteSwitches.YouTube) ? Services.YouTubeScript.Value : null),
            ("c", _shieldsUp && s.BlockCookieBanners && sw.IsOn(RemoteSwitches.CookieBanners) ? Services.CookieBannersScript.Value : null),
            ("f", _shieldsUp && s.FingerprintProtection && sw.IsOn(RemoteSwitches.Fingerprint) ? Services.FingerprintScript(IsPrivate ? "private:" + ProfileName : "user:" + User) : null),
        ];
        var state = string.Concat(wanted.Where(w => w.Script != null).Select(w => w.Key));
        if (state == _scriptsState) return;
        _scriptsState = state;
        try
        {
            foreach (var id in _scriptIds) core.RemoveScriptToExecuteOnDocumentCreated(id);
            _scriptIds.Clear();
            foreach (var (_, script) in wanted)
                if (script != null) _scriptIds.Add(await core.AddScriptToExecuteOnDocumentCreatedAsync(script));
        }
        catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException)
        {
            _scriptsState = null;
        }
    }

    private void SetPage(string url, string? host)
    {
        _pageUrl = url;
        _pageHost = host;
        BlockedOnPage = 0;
        IsLoading = true;
        _shieldsUp = host == null || _services.Settings.ShieldsUp(host);
        _hidingCss = host != null && _shieldsUp && _services.Settings.BlockTrackers
            ? _services.Blocker.StyleSheet(url, host)
            : "";
        if (_core != null && host != null) _ = UpdatePageScriptsAsync(_core);
        Changed?.Invoke(this);
    }

    private void OnNavigationCompleted(CoreWebView2 sender, CoreWebView2NavigationCompletedEventArgs e)
    {
        IsLoading = false;
        var source = sender.Source;
        if (!e.IsSuccess && _upgraded.TryGetValue(source, out var http) && IsNoHttps(e.WebErrorStatus))
        {
            ShowOwn(sender, StartPage.NoHttpsHtml(http));
        }
        _lastLoadOk = e.IsSuccess;
        if (e.IsSuccess && !IsPrivate && _pageHost != null) PageVisited?.Invoke(this);
        if (BlockedOnPage > 0)
        {
            _services.Settings.TotalBlocked += BlockedOnPage;
        }
        Changed?.Invoke(this);
    }

    private static bool IsNoHttps(CoreWebView2WebErrorStatus status) => status is
        CoreWebView2WebErrorStatus.CannotConnect or
        CoreWebView2WebErrorStatus.ConnectionAborted or
        CoreWebView2WebErrorStatus.ConnectionReset or
        CoreWebView2WebErrorStatus.CertificateCommonNameIsIncorrect or
        CoreWebView2WebErrorStatus.CertificateExpired or
        CoreWebView2WebErrorStatus.ClientCertificateContainsErrors or
        CoreWebView2WebErrorStatus.CertificateIsInvalid or
        CoreWebView2WebErrorStatus.Timeout;

    private void OnWebMessageReceived(CoreWebView2 sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        // Only our own pages (start page, HTTPS Only and dangerous-site pages) send messages.
        if (!_ownPage) return;
        if (!sender.Source.StartsWith("data:", StringComparison.Ordinal) && sender.Source != "about:blank") return;
        string message;
        try { message = e.TryGetWebMessageAsString(); }
        catch (ArgumentException) { return; }
        if (message.StartsWith("http-ok:", StringComparison.Ordinal))
        {
            var url = message["http-ok:".Length..];
            if (Uri.TryCreate(url, UriKind.Absolute, out var u) && u.Scheme == "http")
            {
                HttpAllowed.Add(u.Host);
                sender.Navigate(url);
            }
        }
        else if (message.StartsWith("danger-ok:", StringComparison.Ordinal) && _dangerUrl != null)
        {
            var url = message["danger-ok:".Length..];
            if (url == _dangerUrl && Uri.TryCreate(url, UriKind.Absolute, out var u) && u.Scheme is "http" or "https")
            {
                _dangerAllowed.Add(u.Host);
                sender.Navigate(url);
            }
        }
        else if (message == "danger-back")
        {
            if (sender.CanGoBack) sender.GoBack(); else ShowBlank();
        }
        else if (message.StartsWith("open:", StringComparison.Ordinal))
        {
            Open(message["open:".Length..]);
        }
    }

    private void OnLaunchingExternalUriScheme(CoreWebView2 sender, CoreWebView2LaunchingExternalUriSchemeEventArgs e)
    {
        // Other tabs get WebView2's own "open this app?" prompt.
        if (!_services.Settings.AskBeforeOtherApps || !IsSensitive || OtherAppWanted == null) return;
        e.Cancel = true;
        OtherAppWanted(this, e);
    }

    private async void OnDomContentLoaded(CoreWebView2 sender, CoreWebView2DOMContentLoadedEventArgs e)
    {
        if (_hidingCss.Length == 0) return;
        try { await sender.ExecuteScriptAsync(CosmeticFilter.InjectionScript(_hidingCss)); }
        catch (Exception ex) when (ex is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
    }

    // Blocking

    private void OnWebResourceRequested(CoreWebView2 sender, CoreWebView2WebResourceRequestedEventArgs e)
    {
        var settings = _services.Settings;
        if (!settings.BlockTrackers || !_shieldsUp || _pageHost == null) return;
        var url = e.Request.Uri;
        if (IsThePage(e, url)) return;
        if (!Uri.TryCreate(url, UriKind.Absolute, out var parsed) || parsed.Host.Length == 0) return;
        if (parsed.Scheme is not ("http" or "https" or "ws" or "wss")) return;
        var type = TypeOf(e.ResourceContext);
        if (_services.Blocker.ShouldBlock(url, parsed.Host, type, _pageUrl, _pageHost))
        {
            e.Response = sender.Environment.CreateWebResourceResponse(null, 403, "Blocked", "Content-Type: text/plain");
            BlockedOnPage++;
            Changed?.Invoke(this);
        }
    }

    /// <summary>
    /// The page itself is never blocked. A document request is the page when
    /// the browser says so (Sec-Fetch-Dest: document) or when it's the page's
    /// address, ignoring the #part, which requests don't carry.
    /// </summary>
    private bool IsThePage(CoreWebView2WebResourceRequestedEventArgs e, string url)
    {
        if (e.ResourceContext != CoreWebView2WebResourceContext.Document) return false;
        var headers = e.Request.Headers;
        if (headers.Contains("Sec-Fetch-Dest"))
            return headers.GetHeader("Sec-Fetch-Dest") == "document";
        return WithoutFragment(url) == WithoutFragment(_pageUrl);
    }

    private static string? WithoutFragment(string? url) => url?.Split('#', 2)[0];

    /// <summary>WebView2 says what a request is for, so no guessing as on Android.</summary>
    internal static int TypeOf(CoreWebView2WebResourceContext context) => context switch
    {
        CoreWebView2WebResourceContext.Document => RequestType.Subdocument,
        CoreWebView2WebResourceContext.Stylesheet => RequestType.Stylesheet,
        CoreWebView2WebResourceContext.Image => RequestType.Image,
        CoreWebView2WebResourceContext.Media => RequestType.Media,
        CoreWebView2WebResourceContext.Font => RequestType.Font,
        CoreWebView2WebResourceContext.Script => RequestType.Script,
        CoreWebView2WebResourceContext.XmlHttpRequest => RequestType.Xhr,
        CoreWebView2WebResourceContext.Fetch => RequestType.Xhr,
        CoreWebView2WebResourceContext.Websocket => RequestType.WebSocket,
        CoreWebView2WebResourceContext.Ping => RequestType.Ping,
        CoreWebView2WebResourceContext.CspViolationReport => RequestType.Other,
        CoreWebView2WebResourceContext.Manifest => RequestType.Other,
        CoreWebView2WebResourceContext.SignedExchange => RequestType.Other,
        CoreWebView2WebResourceContext.EventSource => RequestType.Xhr,
        CoreWebView2WebResourceContext.TextTrack => RequestType.Media,
        _ => RequestType.Unknown,
    };

    // Pop-ups

    private void OnNewWindowRequested(CoreWebView2 sender, CoreWebView2NewWindowRequestedEventArgs e)
    {
        e.Handled = true;
        var url = e.Uri;
        var settings = _services.Settings;
        var host = Site.HostOf(url);
        var opener = _pageHost ?? "";
        // Ads on the list never open, even after a click.
        if (host != null && settings.BlockTrackers && _shieldsUp &&
            _services.Blocker.ShouldBlockPopup(url, host, _pageUrl, opener))
        {
            BlockedOnPage++;
            Changed?.Invoke(this);
            return;
        }
        if (settings.BlockPopups && !e.IsUserInitiated && !settings.PopupsAllowed(_pageHost))
        {
            PopupBlocked?.Invoke(this, url);
            return;
        }
        // The new tab becomes the page's window, so sign-in and payment pop-ups
        // keep window.opener and about:blank pop-ups get their content.
        if (NewWindowWanted != null)
        {
            NewWindowWanted(this, e);
            return;
        }
        OpenInNewTab?.Invoke(this, url);
    }
}
