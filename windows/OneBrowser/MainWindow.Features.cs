using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.Web.WebView2.Core;
using Windows.System;
using OneBrowser.Core.Browsing;

namespace OneBrowser;

/// <summary>
/// Bookmarks, history, closed tabs, tab restore, find on page, reader view
/// and the private-tab lock. Bookmarks, history and the session stay on this
/// PC (BrowsingLibrary); private tabs never reach them.
/// </summary>
public sealed partial class MainWindow
{
    private readonly ClosedTabs _closed = new();

    /// <summary>"Clear browsing data" forgets the closed tabs too.</summary>
    public void ClearClosedTabs() => _closed.Clear();
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? _sessionTimer;

    private void InitFeatures()
    {
        void Key(VirtualKey key, VirtualKeyModifiers mods, Action action)
        {
            var acc = new KeyboardAccelerator { Key = key, Modifiers = mods };
            acc.Invoked += (_, e) => { e.Handled = true; action(); };
            Root.KeyboardAccelerators.Add(acc);
        }
        const VirtualKeyModifiers ctrl = VirtualKeyModifiers.Control;
        const VirtualKeyModifiers ctrlShift = VirtualKeyModifiers.Control | VirtualKeyModifiers.Shift;
        Key(VirtualKey.D, ctrl, ToggleBookmark);
        Key(VirtualKey.O, ctrlShift, () => ShowLibrary(LibraryPage.Bookmarks));
        Key(VirtualKey.H, ctrl, () => ShowLibrary(LibraryPage.History));
        Key(VirtualKey.T, ctrlShift, () => _ = ReopenClosedAsync(null));
        Key(VirtualKey.F, ctrl, ShowFind);
        Key(VirtualKey.F3, VirtualKeyModifiers.None, () => FindStep(forward: true));
        Key(VirtualKey.F9, VirtualKeyModifiers.None, () => _ = ToggleReaderAsync());

        _sessionTimer = DispatcherQueue.CreateTimer();
        _sessionTimer.Interval = TimeSpan.FromSeconds(2);
        _sessionTimer.IsRepeating = false;
        _sessionTimer.Tick += (_, _) => SaveSessionNow();

        Activated += OnWindowActivated;
        _services.Library.Changed += () => DispatcherQueue.TryEnqueue(() =>
        {
            UpdateFeatureButtons(CurrentTab);
            if (_libraryPage != null) FillLibrary();
        });
    }

    private void HookFeatures(BrowserTab tab)
    {
        tab.PageVisited += t =>
        {
            var url = t.Url;
            var title = t.Title;
            if (!t.IsPrivate && !t.IsReader) _services.Library.AddVisit(url, title);
        };
        if (tab.IsPrivate && _locked) tab.SetHidden(true);
    }

    private void UpdateFeatureButtons(BrowserTab? tab)
    {
        var web = tab != null && BrowsingLibrary.IsWebAddress(tab.Url);
        StarButton.IsEnabled = web;
        var starred = web && _services.Library.IsBookmarked(tab!.Url);
        StarIcon.Glyph = starred ? "\uE735" : "\uE734";
        ToolTipService.SetToolTip(StarButton, starred ? "Remove bookmark (Ctrl+D)" : "Bookmark this page (Ctrl+D)");
        ReaderButton.IsEnabled = tab != null && (tab.IsReader || web);
        ReaderIcon.Foreground = tab?.IsReader == true ? (Brush)Application.Current.Resources["LagoonBrush"] : null;
    }

    private void AddFeatureMenuItems()
    {
        MainMenu.Items.Add(new MenuFlyoutSeparator());
        Item("Bookmarks", "\uE728", "Ctrl+Shift+O", () => ShowLibrary(LibraryPage.Bookmarks));
        Item("History", "\uE81C", "Ctrl+H", () => ShowLibrary(LibraryPage.History));
        Item("Reopen closed tab", "\uE7A7", "Ctrl+Shift+T", () => _ = ReopenClosedAsync(null), _closed.Items.Count > 0);
        MainMenu.Items.Add(new MenuFlyoutSeparator());
        Item("Find on page", "\uE721", "Ctrl+F", ShowFind, CurrentTab?.Core != null);
        Item(CurrentTab?.IsReader == true ? "Leave reader view" : "Reader view", "\uE736", "F9", () => _ = ToggleReaderAsync(), ReaderButton.IsEnabled);

        void Item(string text, string glyph, string keys, Action action, bool enabled = true)
        {
            var item = new MenuFlyoutItem { Text = text, Icon = new FontIcon { Glyph = glyph }, KeyboardAcceleratorTextOverride = keys, IsEnabled = enabled };
            item.Click += (_, _) => action();
            MainMenu.Items.Add(item);
        }
    }

    // Bookmarks

    private void OnStarClick(object sender, RoutedEventArgs e) => ToggleBookmark();

    private void ToggleBookmark()
    {
        var tab = CurrentTab;
        if (tab == null || tab.IsReader || IsLockedTab(tab) || !BrowsingLibrary.IsWebAddress(tab.Url)) return;
        _services.Library.ToggleBookmark(tab.Url, tab.Title);
    }

    // Closed tabs and tab restore

    private void RememberClosed(BrowserTab tab)
    {
        // Private tabs are gone for good: their data is deleted with them.
        if (!tab.IsPrivate) _closed.Add(new SavedTab(tab.Url, tab.Title, tab.CountryId, tab.GroupId, tab.RuleId));
        SaveSessionSoon();
    }

    private async Task ReopenClosedAsync(SavedTab? which)
    {
        var tab = which ?? _closed.TakeLatest();
        if (tab == null) return;
        if (which != null) _closed.Remove(which);
        if (!RouteStillExists(tab))
        {
            ShowNotice("Can't reopen this tab", "Its country or tab group was deleted, so it would go out another way.", InfoBarSeverity.Informational);
            return;
        }
        await NewTabAsync(tab.Url, false, tab.CountryId, tab.GroupId, ruleId: tab.RuleId);
        if (_libraryPage == LibraryPage.Closed) FillLibrary();
    }

    /// <summary>A saved or closed tab's country and group still exist, so it goes out the same way.</summary>
    private bool RouteStillExists(SavedTab t)
    {
        var store = _services.Network.Store;
        return (t.CountryId == null || store.Profile(t.CountryId) != null)
            && (t.GroupId == null || store.Group(t.GroupId) != null)
            && (t.RuleId == null || _services.Network.RuleAfter(null, t.RuleId, t.CountryId, t.GroupId, stays: true) != null);
    }

    /// <summary>Saved tabs not opened yet (restoring, or offered in the bar): kept in the session until they are.</summary>
    private readonly List<SavedTab> _pendingRestore = [];
    private DateTimeOffset? _unsavedSince;
    private static readonly TimeSpan SaveAtLeastEvery = TimeSpan.FromSeconds(10);

    private void SaveSessionSoon()
    {
        _unsavedSince ??= DateTimeOffset.UtcNow;
        // Constant changes (a busy page) mustn't put the save off for ever.
        if (DateTimeOffset.UtcNow - _unsavedSince >= SaveAtLeastEvery)
        {
            SaveSessionNow();
            return;
        }
        _sessionTimer?.Stop();
        _sessionTimer?.Start();
    }

    /// <summary>The open normal tabs, for the next start. Nothing is kept when "clear when One Browser closes" is on.</summary>
    private void SaveSessionNow()
    {
        _sessionTimer?.Stop();
        _unsavedSince = null;
        if (_services.Settings.ClearOnExit)
        {
            _services.Library.ClearSession();
            return;
        }
        var tabs = Tabs.TabItems.OfType<TabViewItem>()
            .Select(i => _tabs.TryGetValue(i, out var t) ? t : null)
            .Where(t => t != null && !t.IsPrivate)
            .Select(t => new SavedTab(t!.Url, t.Title, t.CountryId, t.GroupId, t.RuleId))
            .Concat(_pendingRestore)
            .DistinctBy(t => (t.Url, t.CountryId, t.GroupId))
            .ToList();
        _services.Library.SaveSession(tabs);
    }

    /// <summary>
    /// The tabs open when One Browser last closed (or stopped): reopened
    /// straight away if "Restore tabs" is on, else offered in a bar.
    /// </summary>
    private async Task<bool> RestoreSessionAsync(string? url)
    {
        var saved = _services.Settings.ClearOnExit ? [] : _services.Library.LoadSession();
        // A tab whose country or group was deleted would load on another route: left out.
        saved = [.. saved.Where(RouteStillExists)];
        if (saved.Count == 0) return false;
        _pendingRestore.AddRange(saved);
        if (_services.Settings.RestoreTabs)
        {
            // A link from another app opens first, so quitting mid-restore can't lose it.
            if (url != null) await NewTabAsync(url, _services.Settings.AlwaysPrivate);
            await OpenPendingAsync();
            if (url == null && Tabs.TabItems.Count > 0) Tabs.SelectedIndex = 0;
            return Tabs.TabItems.Count > 0;
        }
        await NewTabAsync(url, _services.Settings.AlwaysPrivate);
        var restore = new Button { Content = saved.Count == 1 ? "Restore 1 tab" : $"Restore {saved.Count} tabs" };
        restore.Click += async (_, _) =>
        {
            Notice.IsOpen = false;
            await OpenPendingAsync();
        };
        ShowNotice("Restore your tabs?", $"One Browser closed with {saved.Count} tab{(saved.Count == 1 ? "" : "s")} open. Private tabs are never restored.", InfoBarSeverity.Informational, restore);
        return true;
    }

    /// <summary>Opens the saved tabs one by one; each leaves the pending list only once its tab exists.</summary>
    private async Task OpenPendingAsync()
    {
        while (_pendingRestore.Count > 0 && !_shuttingDown)
        {
            var t = _pendingRestore[0];
            await NewTabAsync(t.Url, false, t.CountryId, t.GroupId, select: false, ruleId: t.RuleId);
            _pendingRestore.Remove(t);
        }
        SaveSessionSoon();
    }

    // Library panel (bookmarks, history, closed tabs)

    private enum LibraryPage { Bookmarks, History, Closed }

    private LibraryPage? _libraryPage;
    private TextBox? _librarySearch;
    private StackPanel? _libraryList;
    private readonly Dictionary<LibraryPage, ToggleButton> _libraryTabs = [];
    private Button? _clearHistory;

    private void ShowLibrary(LibraryPage page)
    {
        if (_libraryPage == page)
        {
            HideLibrary();
            return;
        }
        if (_libraryPage == null) BuildLibrary();
        _libraryPage = page;
        foreach (var (p, b) in _libraryTabs) b.IsChecked = p == page;
        _librarySearch!.PlaceholderText = page switch
        {
            LibraryPage.Bookmarks => "Search bookmarks",
            LibraryPage.History => "Search history",
            _ => "Search closed tabs",
        };
        _librarySearch.Text = "";
        _clearHistory!.Visibility = page == LibraryPage.History ? Visibility.Visible : Visibility.Collapsed;
        FillLibrary();
    }

    private void HideLibrary()
    {
        _libraryPage = null;
        SideHost.Children.Clear();
    }

    private void BuildLibrary()
    {
        var root = new Grid { Width = 380, Padding = new Thickness(12, 8, 12, 12), RowSpacing = 8, BorderThickness = new Thickness(1, 0, 0, 0) };
        root.BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"];
        foreach (var h in new[] { GridLength.Auto, GridLength.Auto, GridLength.Auto, new GridLength(1, GridUnitType.Star), GridLength.Auto })
            root.RowDefinitions.Add(new RowDefinition { Height = h });

        var header = new Grid();
        header.Children.Add(new TextBlock { Text = "Library", Style = (Style)Application.Current.Resources["SubtitleTextBlockStyle"], VerticalAlignment = VerticalAlignment.Center });
        var close = new Button { Content = new FontIcon { Glyph = "\uE711", FontSize = 12 }, HorizontalAlignment = HorizontalAlignment.Right, Style = (Style)Application.Current.Resources["ToolbarButtonStyle"] };
        AutomationProperties(close, "Close Library");
        close.Click += (_, _) => HideLibrary();
        header.Children.Add(close);
        root.Children.Add(header);

        var tabs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        foreach (var (page, label) in new[] { (LibraryPage.Bookmarks, "Bookmarks"), (LibraryPage.History, "History"), (LibraryPage.Closed, "Closed tabs") })
        {
            var b = new ToggleButton { Content = label, CornerRadius = new CornerRadius(14) };
            b.Click += (_, _) => { if (_libraryPage != page) ShowLibrary(page); else b.IsChecked = true; };
            _libraryTabs[page] = b;
            tabs.Children.Add(b);
        }
        Grid.SetRow(tabs, 1);
        root.Children.Add(tabs);

        _librarySearch = new TextBox();
        _librarySearch.TextChanged += (_, _) => FillLibrary();
        Grid.SetRow(_librarySearch, 2);
        root.Children.Add(_librarySearch);

        _libraryList = new StackPanel { Spacing = 2 };
        var scroll = new ScrollViewer { Content = _libraryList };
        Grid.SetRow(scroll, 3);
        root.Children.Add(scroll);

        var footer = new StackPanel { Spacing = 8 };
        footer.Children.Add(new TextBlock
        {
            Text = "Kept on this PC only. Private tabs are never saved here.",
            TextWrapping = TextWrapping.Wrap,
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
        });
        _clearHistory = new Button { Content = "Clear history…" };
        _clearHistory.Click += async (_, _) =>
        {
            var ask = new ContentDialog
            {
                XamlRoot = Content.XamlRoot,
                Title = "Clear history?",
                Content = "Every visited page is removed from History. Bookmarks, cookies and open tabs stay.",
                PrimaryButtonText = "Clear history",
                CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Close,
            };
            if (await ask.ShowAsync() == ContentDialogResult.Primary) _services.Library.ClearHistory();
        };
        footer.Children.Add(_clearHistory);
        Grid.SetRow(footer, 4);
        root.Children.Add(footer);

        SideHost.Children.Clear();
        SideHost.Children.Add(root);
    }

    private static void AutomationProperties(UIElement element, string name) =>
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(element, name);

    private void FillLibrary()
    {
        if (_libraryPage == null || _libraryList == null || _librarySearch == null) return;
        _libraryList.Children.Clear();
        var q = _librarySearch.Text.Trim();
        bool Match(string title, string url) => q.Length == 0 || title.Contains(q, StringComparison.OrdinalIgnoreCase) || url.Contains(q, StringComparison.OrdinalIgnoreCase);
        switch (_libraryPage)
        {
            case LibraryPage.Bookmarks:
                foreach (var b in _services.Library.Bookmarks.Where(b => Match(b.Title, b.Url)))
                    _libraryList.Children.Add(Row(b.Title, b.Url, "", () => CurrentTab?.Navigate(b.Url), () => _services.Library.ToggleBookmark(b.Url, b.Title)));
                break;
            case LibraryPage.History:
                string? day = null;
                foreach (var v in _services.Library.History(q))
                {
                    var local = v.At.ToLocalTime();
                    var label = local.Date == DateTime.Today ? "Today" : local.Date == DateTime.Today.AddDays(-1) ? "Yesterday" : local.ToString("D");
                    if (label != day)
                    {
                        day = label;
                        _libraryList.Children.Add(new TextBlock { Text = label, Margin = new Thickness(4, 10, 0, 2), Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"] });
                    }
                    _libraryList.Children.Add(Row(v.Title, v.Url, local.ToString("t"), () => CurrentTab?.Navigate(v.Url), null));
                }
                break;
            case LibraryPage.Closed:
                foreach (var c in _closed.Items.Where(c => Match(c.Title, c.Url)).ToList())
                    _libraryList.Children.Add(Row(c.Title, c.Url, "", () => _ = ReopenClosedAsync(c), null));
                break;
        }
        if (_libraryList.Children.Count == 0)
            _libraryList.Children.Add(new TextBlock { Text = q.Length > 0 ? "Nothing matches." : "Nothing here yet.", Margin = new Thickness(4, 12, 0, 0) });
    }

    private static UIElement Row(string title, string url, string right, Action open, Action? remove)
    {
        var grid = new Grid { ColumnSpacing = 8 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var text = new StackPanel();
        text.Children.Add(new TextBlock { Text = title, TextTrimming = TextTrimming.CharacterEllipsis });
        text.Children.Add(new TextBlock { Text = Site.HostOf(url) ?? url, TextTrimming = TextTrimming.CharacterEllipsis, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"] });
        var button = new Button
        {
            Content = text,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left,
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(0),
        };
        ToolTipService.SetToolTip(button, url);
        button.Click += (_, _) => open();
        grid.Children.Add(button);
        if (remove != null)
        {
            var del = new Button { Content = new FontIcon { Glyph = "\uE74D", FontSize = 12 }, Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0) };
            AutomationProperties(del, "Remove " + title);
            del.Click += (_, _) => remove();
            Grid.SetColumn(del, 1);
            grid.Children.Add(del);
        }
        else if (right.Length > 0)
        {
            var time = new TextBlock { Text = right, VerticalAlignment = VerticalAlignment.Center, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"] };
            Grid.SetColumn(time, 1);
            grid.Children.Add(time);
        }
        return grid;
    }

    // Find on page

    private TextBox? _findBox;
    private TextBlock? _findCount;
    private CheckBox? _findCase;
    private CoreWebView2? _findCore;

    private void ShowFind()
    {
        var core = CurrentTab?.Core;
        if (core == null) return;
        if (_findBox == null) BuildFind();
        FindHost.Visibility = Visibility.Visible;
        _findBox!.Focus(FocusState.Keyboard);
        _findBox.SelectAll();
    }

    private void BuildFind()
    {
        var bar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, HorizontalAlignment = HorizontalAlignment.Right, Padding = new Thickness(6, 0, 10, 6) };
        _findBox = new TextBox { Width = 280, PlaceholderText = "Find on page" };
        AutomationProperties(_findBox, "Find on page");
        _findBox.TextChanged += (_, _) => _ = StartFindAsync();
        _findBox.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter)
            {
                e.Handled = true;
                var shift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
                FindStep(!shift);
            }
            else if (e.Key == VirtualKey.Escape)
            {
                e.Handled = true;
                CloseFind();
                CurrentTab?.View.Focus(FocusState.Programmatic);
            }
        };
        _findCount = new TextBlock { VerticalAlignment = VerticalAlignment.Center, MinWidth = 60, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"] };
        var prev = new Button { Content = new FontIcon { Glyph = "\uE70E", FontSize = 12 }, Style = (Style)Application.Current.Resources["ToolbarButtonStyle"] };
        AutomationProperties(prev, "Previous match (Shift+Enter)");
        prev.Click += (_, _) => FindStep(false);
        var next = new Button { Content = new FontIcon { Glyph = "\uE70D", FontSize = 12 }, Style = (Style)Application.Current.Resources["ToolbarButtonStyle"] };
        AutomationProperties(next, "Next match (Enter)");
        next.Click += (_, _) => FindStep(true);
        _findCase = new CheckBox { Content = "Match case", MinWidth = 0 };
        _findCase.Click += (_, _) => _ = StartFindAsync();
        var close = new Button { Content = new FontIcon { Glyph = "\uE711", FontSize = 12 }, Style = (Style)Application.Current.Resources["ToolbarButtonStyle"] };
        AutomationProperties(close, "Close find (Esc)");
        close.Click += (_, _) => CloseFind();
        foreach (var c in new UIElement[] { _findBox, _findCount, prev, next, _findCase, close }) bar.Children.Add(c);
        FindHost.Children.Add(bar);
        FindHost.Visibility = Visibility.Collapsed;
    }

    private async Task StartFindAsync()
    {
        var core = CurrentTab?.Core;
        if (core == null || _findBox == null || IsLockedTab(CurrentTab)) return;
        if (!ReferenceEquals(core, _findCore))
        {
            DetachFind();
            _findCore = core;
            core.Find.MatchCountChanged += OnFindChanged;
            core.Find.ActiveMatchIndexChanged += OnFindChanged;
        }
        if (_findBox.Text.Length == 0)
        {
            core.Find.Stop();
            _findCount!.Text = "";
            return;
        }
        try
        {
            var options = core.Environment.CreateFindOptions();
            options.FindTerm = _findBox.Text;
            options.IsCaseSensitive = _findCase?.IsChecked == true;
            options.ShouldHighlightAllMatches = true;
            options.SuppressDefaultFindDialog = true;
            await core.Find.StartAsync(options);
        }
        catch (Exception e) when (e is InvalidOperationException or ArgumentException or System.Runtime.InteropServices.COMException)
        {
            _services.LogError(e);
        }
    }

    private void OnFindChanged(CoreWebView2Find sender, object args) => DispatcherQueue.TryEnqueue(() =>
    {
        if (_findCount == null) return;
        var count = sender.MatchCount;
        _findCount.Text = count <= 0 ? "No matches" : $"{Math.Max(sender.ActiveMatchIndex, 1)} of {count}";
    });

    /// <summary>Lets go of the tab the last search was in (it may have closed).</summary>
    private void DetachFind()
    {
        if (_findCore == null) return;
        try
        {
            _findCore.Find.MatchCountChanged -= OnFindChanged;
            _findCore.Find.ActiveMatchIndexChanged -= OnFindChanged;
        }
        catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
        _findCore = null;
    }

    private void FindStep(bool forward)
    {
        if (FindHost.Visibility != Visibility.Visible) { ShowFind(); return; }
        // Another tab now: search there first.
        if (_findCore == null || !ReferenceEquals(_findCore, CurrentTab?.Core)) { _ = StartFindAsync(); return; }
        try { if (forward) _findCore.Find.FindNext(); else _findCore.Find.FindPrevious(); }
        catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
    }

    private void CloseFind()
    {
        if (_findBox == null) return;
        FindHost.Visibility = Visibility.Collapsed;
        try { _findCore?.Find.Stop(); }
        catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
        DetachFind();
        if (_findCount != null) _findCount.Text = "";
    }

    // Reader view

    private void OnReaderClick(object sender, RoutedEventArgs e) => _ = ToggleReaderAsync();

    private async Task ToggleReaderAsync()
    {
        var tab = CurrentTab;
        if (tab == null || IsLockedTab(tab)) return;
        if (tab.IsReader)
        {
            tab.LeaveReader();
            return;
        }
        if (!await tab.ShowReaderAsync())
            ShowNotice("No article here", "Reader view works on pages with an article, such as news stories and blog posts.", InfoBarSeverity.Informational);
    }

    // Private-tab lock

    private const string AddressPlaceholder = "Search or type an address";
    private static readonly TimeSpan LockAfter = TimeSpan.FromMinutes(5);
    private DateTimeOffset? _backgroundSince;
    private bool _locked;
    private Grid? _lockPanel;

    private Microsoft.UI.Dispatching.DispatcherQueueTimer? _lockTimer;

    private bool ShouldLock => !_locked && _services.Settings.LockPrivateTabs && _tabs.Values.Any(t => t.IsPrivate);

    private void OnWindowActivated(object sender, WindowActivatedEventArgs e)
    {
        if (e.WindowActivationState == WindowActivationState.Deactivated)
        {
            _backgroundSince ??= DateTimeOffset.UtcNow;
            // Lock after 5 minutes even if the window stays visible behind another one.
            if (_lockTimer == null)
            {
                _lockTimer = DispatcherQueue.CreateTimer();
                _lockTimer.IsRepeating = false;
                _lockTimer.Tick += (_, _) => { if (_backgroundSince != null && ShouldLock) Lock(); };
            }
            _lockTimer.Interval = LockAfter;
            _lockTimer.Start();
            return;
        }
        _lockTimer?.Stop();
        var since = _backgroundSince;
        _backgroundSince = null;
        // The timer can be late (the PC slept): the time away decides.
        if (since != null && DateTimeOffset.UtcNow - since >= LockAfter && ShouldLock)
            Lock();
    }

    /// <summary>A private tab while locked: its page, title and address are hidden.</summary>
    private bool IsLockedTab(BrowserTab? tab) => _locked && tab?.IsPrivate == true;

    private void Lock()
    {
        _locked = true;
        foreach (var t in _tabs.Values.Where(t => t.IsPrivate)) t.SetHidden(true);
        CloseFind();
        RefreshAfterLockChange();
    }

    private void RefreshAfterLockChange()
    {
        foreach (var (item, t) in _tabs.Where(kv => kv.Value.IsPrivate).ToList()) UpdateHeader(item, t);
        ShowLockIfNeeded(CurrentTab);
        UpdateToolbar();
    }

    private void ShowLockIfNeeded(BrowserTab? tab)
    {
        if (_lockPanel != null) PageHost.Children.Remove(_lockPanel);
        if (!_locked || tab?.IsPrivate != true) return;
        _lockPanel ??= BuildLockPanel();
        PageHost.Children.Add(_lockPanel);
    }

    private Grid BuildLockPanel()
    {
        var panel = new StackPanel { Spacing = 14, MaxWidth = 440, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        panel.Children.Add(new FontIcon { Glyph = "\uE72E", FontSize = 36 });
        panel.Children.Add(new TextBlock { Text = "Private tabs are locked", Style = (Style)Application.Current.Resources["SubtitleTextBlockStyle"], HorizontalAlignment = HorizontalAlignment.Center });
        panel.Children.Add(new TextBlock
        {
            Text = "They locked when One Browser was in the background for 5 minutes. Unlock with Windows Hello, your PIN or your Windows password.",
            TextWrapping = TextWrapping.Wrap,
            TextAlignment = TextAlignment.Center,
        });
        var unlock = new Button { Content = "Unlock", HorizontalAlignment = HorizontalAlignment.Center, Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
        unlock.Click += async (_, _) => await UnlockAsync();
        panel.Children.Add(unlock);
        var closeAll = new Button { Content = "Close all private tabs", HorizontalAlignment = HorizontalAlignment.Center };
        closeAll.Click += async (_, _) =>
        {
            // Closing every tab would quit: keep a new normal tab open instead.
            if (_tabs.Values.All(t => t.IsPrivate)) await NewTabAsync(null, false);
            foreach (var item in _tabs.Where(kv => kv.Value.IsPrivate).Select(kv => kv.Key).ToList()) CloseTab(item);
            _locked = false;
            RefreshAfterLockChange();
        };
        panel.Children.Add(closeAll);
        panel.Children.Add(new TextBlock
        {
            Text = "Pages, titles and addresses of private tabs are hidden while locked. Normal tabs stay open.",
            TextWrapping = TextWrapping.Wrap,
            TextAlignment = TextAlignment.Center,
            Opacity = 0.7,
            FontSize = 12,
        });
        var grid = new Grid { Background = (Brush)Application.Current.Resources["SolidBackgroundFillColorBaseBrush"] };
        grid.Children.Add(panel);
        return grid;
    }

    /// <summary>Windows Hello (or the PIN or password) unlocks; a PC with none set up just unlocks, as on Android.</summary>
    private async Task UnlockAsync()
    {
        try
        {
            var availability = await Windows.Security.Credentials.UI.UserConsentVerifier.CheckAvailabilityAsync();
            switch (availability)
            {
                case Windows.Security.Credentials.UI.UserConsentVerifierAvailability.Available:
                    var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
                    var result = await Windows.Security.Credentials.UI.UserConsentVerifierInterop.RequestVerificationForWindowAsync(hwnd, "Unlock your private tabs in One Browser");
                    if (result != Windows.Security.Credentials.UI.UserConsentVerificationResult.Verified) return;
                    break;
                // No Windows Hello on this PC, or not set up: nothing to check with, as on Android.
                case Windows.Security.Credentials.UI.UserConsentVerifierAvailability.DeviceNotPresent:
                case Windows.Security.Credentials.UI.UserConsentVerifierAvailability.NotConfiguredForUser:
                    break;
                default:
                    // Busy or turned off by policy: stay locked.
                    ShowNotice("Couldn't unlock", availability == Windows.Security.Credentials.UI.UserConsentVerifierAvailability.DisabledByPolicy
                        ? "Windows Hello is turned off on this PC by its administrator. You can still close the private tabs."
                        : "Windows Hello is busy. Try again in a moment.", InfoBarSeverity.Warning);
                    return;
            }
        }
        catch (Exception e)
        {
            // Never unlock on an error: the person can still close the private tabs.
            _services.LogError(e);
            return;
        }
        _locked = false;
        foreach (var t in _tabs.Values.Where(t => t.IsPrivate)) t.SetHidden(false);
        RefreshAfterLockChange();
    }
}
