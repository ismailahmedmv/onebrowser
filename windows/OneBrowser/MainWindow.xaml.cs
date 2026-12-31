using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using OneBrowser.Core.Browsing;
using OneBrowser.Core.Network;

namespace OneBrowser;

public sealed partial class MainWindow : Window
{
    private readonly Services _services;
    private readonly Dictionary<TabViewItem, BrowserTab> _tabs = [];
    private string? _lastBlockedPopup;
    private BrowserTab? _popupTab;

    public MainWindow(Services services)
    {
        _services = services;
        InitializeComponent();
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(DragRegion);
        AppWindow.SetIcon(Path.Combine(Services.AppFolder, "Assets", "OneBrowser.ico"));
        AppWindow.Resize(new Windows.Graphics.SizeInt32(1280, 860));
        AddKeyboardShortcuts();
        InitFeatures();
        services.Network.Changed += () => DispatcherQueue.TryEnqueue(ShowEngineProblem);
        services.Network.PortLost += user => DispatcherQueue.TryEnqueue(() => _ = CloseLostTabsAsync(user));
        services.Network.Store.ProfileDeleted += (groups, wasDefault) =>
        {
            // At once: the engine sends these tabs through the new default next.
            var store = services.Network.Store;
            foreach (var tab in _tabs.Values.Where(t => t.RuleId == null).ToList())
                if (store.Group(tab.GroupId) is { } group ? groups.Contains(group.Id) || (wasDefault && group.ProfileId == null) : wasDefault && tab.CountryId == null)
                    tab.StopLostPage();
        };
        AppWindow.Closing += (sender, e) =>
        {
            if (_shutDown) return;
            e.Cancel = true;
            _ = ShutDownAsync();
        };
        ShowEngineProblem();
    }

    private BrowserTab? CurrentTab => Tabs.SelectedItem is TabViewItem item && _tabs.TryGetValue(item, out var tab) ? tab : null;

    public async Task OpenFirstTabAsync(string? url)
    {
        if (await RestoreSessionAsync(url)) return;
        await NewTabAsync(url, _services.Settings.AlwaysPrivate);
    }

    // Tabs

    /// <summary>Opens a tab. Private, country and group come from the caller (or the setting).</summary>
    public async Task<BrowserTab> NewTabAsync(string? url, bool isPrivate, string? countryId = null, string? groupId = null, bool select = true, int index = -1,
        Microsoft.Web.WebView2.Core.CoreWebView2NewWindowRequestedEventArgs? asWindowFor = null, BrowserTab? opener = null, string? ruleId = null)
    {
        // A page's pop-ups and links stay where a site rule put the page.
        ruleId = asWindowFor != null ? opener?.RuleId
            : _services.Network.RuleAfter(url == null ? null : Site.HostOf(url), ruleId, countryId, groupId, stays: true);
        var tab = new BrowserTab(_services, isPrivate, countryId, groupId, ruleId, opener);
        var item = new TabViewItem { Header = "New tab" };
        _tabs[item] = tab;
        if (index >= 0 && index <= Tabs.TabItems.Count) Tabs.TabItems.Insert(index, item); else Tabs.TabItems.Add(item);
        UpdateHeader(item, tab);
        tab.Changed += t => DispatcherQueue.TryEnqueue(() => OnTabChanged(item, t));
        tab.OpenInNewTab += (t, u) => DispatcherQueue.TryEnqueue(async () =>
            await NewTabAsync(u, t.IsPrivate, t.CountryId, t.GroupId, select: true, index: Tabs.TabItems.IndexOf(item) + 1, ruleId: t.RuleId));
        tab.NewWindowWanted += (t, e) =>
        {
            var deferral = e.GetDeferral();
            _ = NewTabAsync(null, t.IsPrivate, t.CountryId, t.GroupId, select: true, index: Tabs.TabItems.IndexOf(item) + 1,
                asWindowFor: e, opener: t).ContinueWith(_ => DispatcherQueue.TryEnqueue(deferral.Complete));
        };
        tab.PopupBlocked += (t, u) => DispatcherQueue.TryEnqueue(() => ShowPopupBlocked(t, u));
        tab.OtherAppWanted += (t, e) =>
        {
            var uri = e.Uri;
            DispatcherQueue.TryEnqueue(async () => await AskOtherAppAsync(t, uri));
        };
        tab.FullScreenChanged += (_, full) => DispatcherQueue.TryEnqueue(() => SetFullScreen(full));
        tab.ViewReplaced += (t, old) =>
        {
            if (t != CurrentTab) return;
            PageHost.Children.Remove(old);
            PageHost.Children.Add(t.View);
            CloseFind();
        };
        HookFeatures(tab);
        if (select) Tabs.SelectedItem = item;
        try
        {
            await tab.InitializeAsync();
            if (tab.IsClosed) return tab;
        }
        catch (Exception e)
        {
            _services.LogError(e);
            ShowNotice("This tab couldn't start", "Microsoft Edge WebView2 may be missing or out of date: " + e.Message, InfoBarSeverity.Error);
            return tab;
        }
        if (asWindowFor != null)
        {
            // The opener's page fills this tab (and keeps window.opener).
            tab.AdoptOpener(opener?.PageUrl, opener?.PageHost);
            try
            {
                asWindowFor.NewWindow = tab.Core;
                tab.RenewRequestFilter();
            }
            catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.Runtime.InteropServices.COMException)
            {
                _services.LogError(e);
                tab.Navigate(asWindowFor.Uri);
            }
            return tab;
        }
        if (string.IsNullOrWhiteSpace(url))
        {
            tab.ShowBlank();
            if (select) AddressBox.Focus(FocusState.Programmatic);
        }
        else
        {
            tab.OpenFirst(url);
        }
        return tab;
    }

    private void UpdateHeader(TabViewItem item, BrowserTab tab)
    {
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        var group = _services.Network.Store.Group(tab.GroupId);
        if (group != null)
        {
            panel.Children.Add(new Border
            {
                Width = 8, Height = 8, CornerRadius = new CornerRadius(4), VerticalAlignment = VerticalAlignment.Center,
                Background = new SolidColorBrush(ColorFromArgb(group.Argb)),
            });
        }
        if (tab.IsPrivate)
            panel.Children.Add(new FontIcon { Glyph = "", FontSize = 12 });
        var profile = tab.Route;
        if (tab.CountryId != null || tab.RuleId != null || group?.ProfileId != null)
            panel.Children.Add(new TextBlock { Text = profile.Flag, FontSize = 12, VerticalAlignment = VerticalAlignment.Center });
        var hidden = IsLockedTab(tab);
        var title = hidden ? "Private tab" : tab.Title;
        panel.Children.Add(new TextBlock { Text = hidden ? title : tab.IsLoading ? "Loading…" : title, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 180, VerticalAlignment = VerticalAlignment.Center });
        item.Header = panel;
        var tip = title;
        if (group != null) tip += " · " + group.Name;
        if (tab.IsPrivate) tip += " · Private";
        ToolTipService.SetToolTip(item, tip);
        item.IconSource = null;
        if (tab.IsPrivate) item.Background = (Brush)Application.Current.Resources["PrivateTabBrush"];
    }

    private void OnTabChanged(TabViewItem item, BrowserTab tab)
    {
        if (!_tabs.ContainsKey(item)) return;
        UpdateHeader(item, tab);
        if (tab == CurrentTab) UpdateToolbar();
        SaveSessionSoon();
    }

    private void OnAddTabClick(TabView sender, object args) => _ = NewTabAsync(null, _services.Settings.AlwaysPrivate);

    private void OnTabCloseRequested(TabView sender, TabViewTabCloseRequestedEventArgs args) => CloseTab(args.Tab);

    /// <summary>
    /// Another program took the local port these tabs' browser uses (after the
    /// network engine restarted), so the tabs close before any more traffic
    /// goes there. New tabs get a new port.
    /// </summary>
    private async Task CloseLostTabsAsync(string user)
    {
        var lost = _tabs.Where(kv => kv.Value.User == user || kv.Value.Views.Any(v => v.User == user)).Select(kv => kv.Key).ToList();
        if (lost.Count == 0) return;
        _services.Web.Forget(user);
        if (lost.Count == _tabs.Count)
        {
            try
            {
                await new ContentDialog
                {
                    XamlRoot = Content.XamlRoot,
                    Title = "One Browser has to close",
                    Content = new TextBlock { TextWrapping = TextWrapping.Wrap, Text = "Another program on this computer took the connection One Browser's tabs use, so they can't safely go on. Start One Browser again." },
                    CloseButtonText = "Close",
                }.ShowAsync();
            }
            catch (Exception e) { _services.LogError(e); }
        }
        foreach (var item in lost) CloseTab(item);
        if (_tabs.Count > 0)
            ShowNotice("Some tabs were closed", "Another program on this computer took the connection they used. Open them again in a new tab.", InfoBarSeverity.Warning);
    }

    private void CloseTab(TabViewItem item, bool remember = true)
    {
        if (_tabs.Count == 1 && _tabs.ContainsKey(item))
        {
            // The last tab: clear (if asked) while its browser can still be reached, then close.
            _ = ShutDownAsync();
            return;
        }
        if (!_tabs.Remove(item, out var tab)) return;
        if (remember) RememberClosed(tab);
        else SaveSessionSoon();
        var index = Tabs.TabItems.IndexOf(item);
        Tabs.TabItems.Remove(item);
        PageHost.Children.Remove(tab.View);
        // A pop-up shares its opener's private profile: delete it with the last tab using it.
        if (tab.IsPrivate && !_tabs.Values.Any(t => t.IsPrivate && t.SharesPrivateData(tab)))
            tab.DeletePrivateData();
        tab.Close();
        if (Tabs.TabItems.Count == 0)
        {
            _ = ShutDownAsync();
            return;
        }
        Tabs.SelectedIndex = Math.Clamp(index, 0, Tabs.TabItems.Count - 1);
    }

    private void OnTabSelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        PageHost.Children.Clear();
        var tab = CurrentTab;
        if (tab != null) PageHost.Children.Add(tab.View);
        ShowLockIfNeeded(tab);
        CloseFind();
        Notice.IsOpen = false;
        UpdateToolbar();
    }

    private void UpdateToolbar()
    {
        var tab = CurrentTab;
        var core = tab?.Core;
        BackButton.IsEnabled = tab?.CanGoBack == true;
        ForwardButton.IsEnabled = core?.CanGoForward == true;
        ReloadIcon.Glyph = tab?.IsLoading == true ? "" : "";
        var locked = IsLockedTab(tab);
        AddressBox.IsEnabled = !locked;
        AddressBox.PlaceholderText = locked ? "Locked" : AddressPlaceholder;
        if (locked)
            AddressBox.Text = "";
        else if (tab != null && !ReferenceEquals(FocusManager.GetFocusedElement(Content.XamlRoot), AddressBox))
            AddressBox.Text = IsOwnPage(tab.Url) ? "" : tab.Url;
        var shieldsUp = _services.Settings.BlockTrackers && _services.Settings.ShieldsUp(tab?.PageHost);
        ShieldIcon.Glyph = shieldsUp ? "" : "";
        ShieldCount.Text = tab?.BlockedOnPage.ToString() ?? "0";
        var profile = tab == null ? _services.Network.Store.DefaultProfile : tab.Route;
        CountryText.Text = profile.Id == CountryProfile.TorId ? "🧅" : profile.Flag;
        ToolTipService.SetToolTip(CountryButton, "Going out through " + profile.Name);
        Title = tab == null ? "One Browser" : locked ? "Private tab - One Browser" : $"{tab.Title} - One Browser";
        UpdateFeatureButtons(tab);
    }

    private static bool IsOwnPage(string url) => url.Length == 0 || url == "about:blank" || url.StartsWith("data:", StringComparison.Ordinal);

    // Toolbar

    private void OnBackClick(object sender, RoutedEventArgs e) => CurrentTab?.GoBack();
    private void OnForwardClick(object sender, RoutedEventArgs e) => CurrentTab?.Core?.GoForward();

    private void OnReloadClick(object sender, RoutedEventArgs e)
    {
        var tab = CurrentTab;
        if (tab?.IsLoading == true) tab.Core?.Stop(); else tab?.Core?.Reload();
    }

    private void OnAddressKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter)
        {
            e.Handled = true;
            CurrentTab?.Open(AddressBox.Text);
            CurrentTab?.View.Focus(FocusState.Programmatic);
        }
        else if (e.Key == VirtualKey.Escape)
        {
            UpdateToolbar();
            CurrentTab?.View.Focus(FocusState.Programmatic);
        }
    }

    private void OnAddressGotFocus(object sender, RoutedEventArgs e) => AddressBox.SelectAll();

    private void OnShieldClick(object sender, RoutedEventArgs e)
    {
        var tab = CurrentTab;
        var host = tab?.PageHost;
        var flyout = new MenuFlyout();
        if (host == null)
        {
            flyout.Items.Add(new MenuFlyoutItem { Text = $"{_services.Settings.TotalBlocked:N0} ads and trackers blocked so far", IsEnabled = false });
        }
        else
        {
            var site = Site.Normalized(host);
            var up = _services.Settings.ShieldsUp(host);
            flyout.Items.Add(new MenuFlyoutItem { Text = $"{tab!.BlockedOnPage} blocked on {site}", IsEnabled = false });
            flyout.Items.Add(new MenuFlyoutSeparator());
            var shields = new ToggleMenuFlyoutItem { Text = "Block ads and trackers on this site", IsChecked = up };
            shields.Click += (_, _) => { _services.Settings.SetShields(!up, host); tab.Core?.Reload(); };
            flyout.Items.Add(shields);
            var popups = new ToggleMenuFlyoutItem { Text = "Allow pop-ups on this site", IsChecked = _services.Settings.PopupsAllowed(host) };
            popups.Click += (_, _) => _services.Settings.SetPopupsAllowed(popups.IsChecked, host);
            flyout.Items.Add(popups);
            flyout.Items.Add(new MenuFlyoutSeparator());
            flyout.Items.Add(new MenuFlyoutItem { Text = $"{_services.Settings.TotalBlocked:N0} blocked in total", IsEnabled = false });
        }
        flyout.ShowAt((FrameworkElement)sender);
    }

    /// <summary>Picks the country profile for this tab. The page reopens in that country's browser.</summary>
    private async void OnCountryClick(object sender, RoutedEventArgs e)
    {
        var tab = CurrentTab;
        var store = _services.Network.Store;
        var flyout = new MenuFlyout();
        if (tab?.GroupId != null)
        {
            var group = store.Group(tab.GroupId);
            flyout.Items.Add(new MenuFlyoutItem { Text = $"This tab is in the group \"{group?.Name}\", which sets its country.", IsEnabled = false });
        }
        else if (tab != null)
        {
            var follow = new RadioMenuFlyoutItem { Text = $"Default ({store.DefaultProfile.Flag} {store.DefaultProfile.Name})", IsChecked = tab.CountryId == null, GroupName = "c" };
            follow.Click += (_, _) => _ = ReopenAsync(tab, null, tab.GroupId);
            flyout.Items.Add(follow);
            foreach (var p in store.Choices(tab.CountryId))
            {
                var item = new RadioMenuFlyoutItem { Text = $"{(p.Id == CountryProfile.TorId ? "🧅" : p.Flag)} {p.Name}", IsChecked = tab.CountryId == p.Id, GroupName = "c" };
                item.Click += (_, _) => _ = ReopenAsync(tab, p.Id, tab.GroupId);
                flyout.Items.Add(item);
            }
            var countries = new MenuFlyoutSubItem { Text = "Tor country" };
            foreach (var c in await _services.Network.Tor.CountriesAsync())
            {
                var item = new MenuFlyoutItem { Text = c.Label };
                item.Click += async (_, _) =>
                {
                    var id = CountryProfile.Tor(c.Code).Id;
                    store.TurnTorOnFor(id);
                    await _services.Network.ApplyAsync();
                    await ReopenAsync(tab, id, tab.GroupId);
                };
                countries.Items.Add(item);
            }
            flyout.Items.Add(countries);
        }
        flyout.Items.Add(new MenuFlyoutSeparator());
        var manage = new MenuFlyoutItem { Text = "Country profiles, Tor and DNS…" };
        manage.Click += async (_, _) => await NetworkDialog.ShowAsync(Content.XamlRoot, _services);
        flyout.Items.Add(manage);
        flyout.ShowAt((FrameworkElement)sender);
    }

    /// <summary>Replaces a tab with one in another country or group, at the same address.</summary>
    private async Task ReopenAsync(BrowserTab tab, string? countryId, string? groupId)
    {
        var item = _tabs.FirstOrDefault(kv => kv.Value == tab).Key;
        if (item == null) return;
        var index = Tabs.TabItems.IndexOf(item);
        var url = IsOwnPage(tab.Url) ? null : tab.Url;
        await NewTabAsync(url, tab.IsPrivate, countryId, groupId, select: true, index: index + 1);
        // Moved, not closed: no "closed tab" entry for it.
        CloseTab(item, remember: false);
    }

    // Menu

    private void OnMenuOpening(object? sender, object e)
    {
        MainMenu.Items.Clear();
        Add("New tab", "", () => _ = NewTabAsync(null, false), VirtualKey.T);
        Add("New private tab", "", () => _ = NewTabAsync(null, true), VirtualKey.N, shift: true);
        var inGroup = new MenuFlyoutSubItem { Text = "New tab in group", Icon = new FontIcon { Glyph = "" } };
        foreach (var g in _services.Network.Store.Groups)
        {
            var gi = new MenuFlyoutItem { Text = g.Name, Icon = new FontIcon { Glyph = "", Foreground = new SolidColorBrush(ColorFromArgb(g.Argb)) } };
            gi.Click += (_, _) => _ = NewTabAsync(null, false, null, g.Id);
            inGroup.Items.Add(gi);
        }
        if (_services.Network.Store.Groups.Count > 0) inGroup.Items.Add(new MenuFlyoutSeparator());
        var newGroup = new MenuFlyoutItem { Text = "New group…" };
        newGroup.Click += async (_, _) =>
        {
            var g = await GroupsDialog.EditAsync(Content.XamlRoot, _services, null);
            if (g != null) await NewTabAsync(null, false, null, g.Id);
        };
        inGroup.Items.Add(newGroup);
        MainMenu.Items.Add(inGroup);

        var tab = CurrentTab;
        if (tab != null && !tab.IsPrivate)
        {
            var move = new MenuFlyoutSubItem { Text = "Move tab to group", Icon = new FontIcon { Glyph = "" } };
            var none = new MenuFlyoutItem { Text = "No group" };
            none.Click += (_, _) => _ = ReopenAsync(tab, tab.CountryId, null);
            move.Items.Add(none);
            foreach (var g in _services.Network.Store.Groups)
            {
                var gi = new MenuFlyoutItem { Text = g.Name };
                gi.Click += (_, _) => _ = ReopenAsync(tab, null, g.Id);
                move.Items.Add(gi);
            }
            MainMenu.Items.Add(move);
        }
        AddFeatureMenuItems();
        MainMenu.Items.Add(new MenuFlyoutSeparator());
        Add("Tab groups…", "", async () => await GroupsDialog.ShowAsync(Content.XamlRoot, _services, RefreshHeaders));
        Add("Country profiles, Tor and DNS…", "", async () => { await NetworkDialog.ShowAsync(Content.XamlRoot, _services); RefreshHeaders(); });
        Add("Settings…", "", async () => await SettingsDialog.ShowAsync(Content.XamlRoot, _services, this));
        Add("About One Browser", "", async () => await AboutDialog.ShowAsync(Content.XamlRoot, _services));

        void Add(string text, string glyph, Action action, VirtualKey key = VirtualKey.None, bool shift = false)
        {
            var item = new MenuFlyoutItem { Text = text, Icon = new FontIcon { Glyph = glyph } };
            if (key != VirtualKey.None)
                item.KeyboardAcceleratorTextOverride = (shift ? "Ctrl+Shift+" : "Ctrl+") + key;
            item.Click += (_, _) => action();
            MainMenu.Items.Add(item);
        }
    }

    private void RefreshHeaders()
    {
        foreach (var (item, tab) in _tabs) UpdateHeader(item, tab);
        UpdateToolbar();
    }

    // Notices

    private bool _askingOtherApp;

    /// <summary>Asks before a private tab, or one with Tor, a proxy or a server, hands a link to another app.</summary>
    private async Task AskOtherAppAsync(BrowserTab tab, string uri)
    {
        if (_askingOtherApp || !Uri.TryCreate(uri, UriKind.Absolute, out var parsed)) return;
        _askingOtherApp = true;
        try
        {
            var profile = tab.Route;
            var tor = profile.Kind == ProfileKind.Tor;
            var what = tab.IsPrivate ? "a private tab" : tor ? "a Tor tab" : "a tab going out through " + profile.Name;
            var dialog = new ContentDialog
            {
                XamlRoot = Content.XamlRoot,
                Title = "Open another app?",
                Content = new TextBlock
                {
                    TextWrapping = TextWrapping.Wrap,
                    Text = $"This page in {what} wants to open a \"{parsed.Scheme}:\" link in another app. That app goes online directly, not through {(tab.IsPrivate ? "this tab's settings" : tor ? "Tor" : profile.Name)}, and can reveal your real address.",
                },
                PrimaryButtonText = "Open app",
                CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Close,
            };
            if (await dialog.ShowAsync() == ContentDialogResult.Primary)
                await Windows.System.Launcher.LaunchUriAsync(parsed);
        }
        catch (Exception e)
        {
            _services.LogError(e);
        }
        finally
        {
            _askingOtherApp = false;
        }
    }

    private void ShowPopupBlocked(BrowserTab tab, string url)
    {
        if (tab != CurrentTab) return;
        _lastBlockedPopup = url;
        _popupTab = tab;
        var open = new Button { Content = "Open it" };
        open.Click += (_, _) =>
        {
            Notice.IsOpen = false;
            if (_lastBlockedPopup != null && _popupTab != null)
                _ = NewTabAsync(_lastBlockedPopup, _popupTab.IsPrivate, _popupTab.CountryId, _popupTab.GroupId, ruleId: _popupTab.RuleId);
        };
        var always = new Button { Content = "Always allow on this site", Margin = new Thickness(8, 0, 0, 0) };
        always.Click += (_, _) =>
        {
            Notice.IsOpen = false;
            if (_popupTab?.PageHost is { } host) _services.Settings.SetPopupsAllowed(true, host);
        };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal };
        buttons.Children.Add(open);
        buttons.Children.Add(always);
        ShowNotice("Pop-up blocked", Site.HostOf(url) ?? url, InfoBarSeverity.Informational, buttons);
    }

    private void ShowEngineProblem()
    {
        var problem = _services.Network.Problem;
        if (problem != null) ShowNotice("Country profiles aren't working", problem, InfoBarSeverity.Error);
        RefreshHeaders();
    }

    public void ShowNotice(string title, string message, InfoBarSeverity severity, UIElement? action = null)
    {
        Notice.Title = title;
        Notice.Message = message;
        Notice.Severity = severity;
        Notice.ActionButton = action as ButtonBase;
        Notice.Content = action is ButtonBase ? null : action;
        Notice.IsOpen = true;
    }

    // Window

    private void SetFullScreen(bool full)
    {
        AppWindow.SetPresenter(full ? AppWindowPresenterKind.FullScreen : AppWindowPresenterKind.Default);
        Tabs.Visibility = full ? Visibility.Collapsed : Visibility.Visible;
        ((FrameworkElement)AddressBox.Parent).Visibility = full ? Visibility.Collapsed : Visibility.Visible;
    }

    private void AddKeyboardShortcuts()
    {
        void Key(VirtualKey key, VirtualKeyModifiers mods, Action action)
        {
            var acc = new KeyboardAccelerator { Key = key, Modifiers = mods };
            acc.Invoked += (_, e) => { e.Handled = true; action(); };
            Root.KeyboardAccelerators.Add(acc);
        }
        const VirtualKeyModifiers ctrl = VirtualKeyModifiers.Control;
        Key(VirtualKey.T, ctrl, () => _ = NewTabAsync(null, _services.Settings.AlwaysPrivate));
        Key(VirtualKey.N, ctrl | VirtualKeyModifiers.Shift, () => _ = NewTabAsync(null, true));
        Key(VirtualKey.W, ctrl, () => { if (Tabs.SelectedItem is TabViewItem i) CloseTab(i); });
        Key(VirtualKey.L, ctrl, () => { AddressBox.Focus(FocusState.Keyboard); AddressBox.SelectAll(); });
        Key(VirtualKey.F5, VirtualKeyModifiers.None, () => CurrentTab?.Core?.Reload());
        Key(VirtualKey.R, ctrl, () => CurrentTab?.Core?.Reload());
        Key(VirtualKey.Left, VirtualKeyModifiers.Menu, () => CurrentTab?.GoBack());
        Key(VirtualKey.Right, VirtualKeyModifiers.Menu, () => CurrentTab?.Core?.GoForward());
        Key(VirtualKey.Tab, ctrl, () => Step(1));
        Key(VirtualKey.Tab, ctrl | VirtualKeyModifiers.Shift, () => Step(-1));

        void Step(int by)
        {
            var n = Tabs.TabItems.Count;
            if (n > 0) Tabs.SelectedIndex = ((Tabs.SelectedIndex + by) % n + n) % n;
        }
    }

    /// <summary>The cookie stores of the open normal (not private) tabs.</summary>
    public List<Microsoft.Web.WebView2.Core.CoreWebView2Profile> NormalProfiles() =>
        _tabs.Values.Where(t => !t.IsPrivate).SelectMany(t => t.Views).Select(v => v.Core.Profile).Distinct().ToList();

    /// <summary>The user names of the open normal tabs (their browsers' data folders).</summary>
    public HashSet<string> NormalTabUsers() =>
        _tabs.Values.Where(t => !t.IsPrivate).SelectMany(t => t.Views).Select(v => v.User).OfType<string>().ToHashSet();

    private bool _shutDown, _shuttingDown;

    /// <summary>
    /// Closing the window or its last tab. Clearing has to happen before the
    /// tabs close, while their browsers can still be reached; what can't be
    /// cleared now goes at the next start (Services.RunPendingClear).
    /// </summary>
    private async Task ShutDownAsync()
    {
        if (_shuttingDown) return;
        _shuttingDown = true;
        try
        {
            _services.Settings.Save();
            SaveSessionNow();
            if (_services.Settings.ClearOnExit)
            {
                await _services.Web.ClearAllAsync(NormalProfiles());
                _services.Library.ClearHistory();
            }
            foreach (var tab in _tabs.Values)
            {
                tab.DeletePrivateData();
                tab.Close();
            }
            await _services.Network.CloseAsync();
        }
        catch (Exception e)
        {
            _services.LogError(e);
        }
        _shutDown = true;
        Close();
    }

    /// <summary>Another launch of One Browser (a link from another app): open it here.</summary>
    public void OpenFromOtherLaunch(string? url)
    {
        if (_shuttingDown) return;
        AppWindow.Show();
        Activate();
        if (url != null || _tabs.Count == 0) _ = NewTabAsync(url, _services.Settings.AlwaysPrivate);
    }

    internal static Windows.UI.Color ColorFromArgb(uint argb) =>
        Windows.UI.Color.FromArgb((byte)(argb >> 24), (byte)(argb >> 16), (byte)(argb >> 8), (byte)argb);
}
