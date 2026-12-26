using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using OneBrowser.Core.Browsing;

namespace OneBrowser;

/// <summary>Settings: search, blocking, privacy. The same choices as on the phones.</summary>
internal static class SettingsDialog
{
    public static async Task ShowAsync(XamlRoot root, Services services, MainWindow window)
    {
        var s = services.Settings;
        var panel = Ui.Stack();

        panel.Children.Add(Ui.Heading("Search"));
        panel.Children.Add(Ui.Combo("Search engine", SearchEngine.All, e => e.DisplayName, s.SearchEngine, e => { s.SearchEngine = e; s.Save(); }));

        panel.Children.Add(Ui.Heading("Blocking"));
        panel.Children.Add(Ui.Toggle("Block ads and trackers", s.BlockTrackers, v => { s.BlockTrackers = v; s.Save(); }));
        panel.Children.Add(Ui.Note(services.Blocker.IsLoaded
            ? $"{services.Blocker.RuleCount:N0} rules from EasyList and EasyPrivacy. {s.TotalBlocked:N0} ads and trackers blocked so far."
            : "The block lists are still loading."));
        panel.Children.Add(Ui.Toggle("Block video ads", s.BlockVideoAds, v => { s.BlockVideoAds = v; s.Save(); }));
        panel.Children.Add(Ui.Note("Removes ads from video players on websites. Takes effect on the next page you open."));
        panel.Children.Add(Ui.Toggle("Block pop-ups", s.BlockPopups, v => { s.BlockPopups = v; s.Save(); }));
        panel.Children.Add(Ui.Toggle("Remove tracking from links (utm_, fbclid and others)", s.CleanTrackingLinks, v => { s.CleanTrackingLinks = v; s.Save(); }));
        panel.Children.Add(Ui.Toggle("HTTPS Only", s.HttpsOnly, v => { s.HttpsOnly = v; s.Save(); }));
        panel.Children.Add(Ui.Toggle("Block cookie pop-ups", s.BlockCookieBanners, v => { s.BlockCookieBanners = v; s.Save(); }));
        panel.Children.Add(Ui.Note("Answers \"Accept cookies\" pop-ups with \"reject\" where it can, and hides the rest. Takes effect on the next page you open."));
        panel.Children.Add(Ui.Toggle("Fingerprint protection", s.FingerprintProtection, v => { s.FingerprintProtection = v; s.Save(); }));
        panel.Children.Add(Ui.Note("Gives sites less to recognise this PC by: pictures and sound that pages read back get tiny changes that differ between sites and sessions. A few sites may look slightly different."));
        panel.Children.Add(Ui.Toggle("Warn about dangerous sites", s.WarnDangerousSites, v => { s.WarnDangerousSites = v; s.Save(); }));
        panel.Children.Add(Ui.Note("Known phishing and malware sites show a warning first. The check happens on this computer against a list that updates daily; no addresses are sent anywhere."));
        panel.Children.Add(Ui.Toggle("Ask before a private tab, or one using Tor or a proxy, opens another app", s.AskBeforeOtherApps, v => { s.AskBeforeOtherApps = v; s.Save(); }));
        panel.Children.Add(Ui.Note("Links such as mailto: or zoommtg: open another app, which goes online directly, not through Tor or your country, and can reveal your real address."));
        panel.Children.Add(Ui.Toggle("Microsoft SmartScreen", s.SmartScreen, v => { s.SmartScreen = v; s.Save(); }));
        panel.Children.Add(Ui.Note("Extra protection from Microsoft against phishing and malware sites and downloads. To do this, SmartScreen sends the addresses of sites you open and files you download to Microsoft. Turn it off to keep them on this computer; One Browser's own warning above still works."));

        panel.Children.Add(Ui.Heading("Sites with Shields off"));
        panel.Children.Add(SiteList(s.ShieldsDownSites, site => s.SetShields(true, site), "No sites. Turn Shields off for a site from the shield button."));
        panel.Children.Add(Ui.Heading("Sites allowed to open pop-ups"));
        panel.Children.Add(SiteList(s.PopupSites, site => s.SetPopupsAllowed(false, site), "No sites."));

        panel.Children.Add(Ui.Heading("Privacy"));
        panel.Children.Add(Ui.Toggle("Always open new tabs as private", s.AlwaysPrivate, v => { s.AlwaysPrivate = v; s.Save(); }));
        panel.Children.Add(Ui.Toggle("Clear history, cookies and site data when One Browser closes", s.ClearOnExit, v => { s.ClearOnExit = v; s.Save(); }));
        var clear = Ui.Button("Clear browsing data now", () => { });
        clear.Click += async (_, _) =>
        {
            clear.IsEnabled = false;
            var complete = await ClearEverythingAsync(services, window);
            clear.Content = complete ? "Cleared" : "Cleared. The rest goes when One Browser next starts";
        };
        panel.Children.Add(clear);
        panel.Children.Add(Ui.Toggle("Lock private tabs", s.LockPrivateTabs, v => { s.LockPrivateTabs = v; s.Save(); }));
        panel.Children.Add(Ui.Note("Private tabs lock after 5 minutes in the background. Unlock with Windows Hello, your PIN or your Windows password."));
        panel.Children.Add(Ui.Toggle("Restore tabs when One Browser starts", s.RestoreTabs, v => { s.RestoreTabs = v; s.Save(); }));
        panel.Children.Add(Ui.Note("Normal tabs only; private tabs are never restored. When this is off, One Browser offers to restore them instead. Nothing is kept when \"clear when One Browser closes\" is on."));
        panel.Children.Add(Ui.Note("Private tabs never keep anything. Each private tab has its own cookies and storage, shared with no other tab."));

        panel.Children.Add(Ui.Heading("Default browser"));
        var makeDefault = new Button { Content = "Make One Browser your default browser…" };
        makeDefault.Click += async (_, _) => await DefaultBrowser.OpenWindowsSettingsAsync();
        panel.Children.Add(makeDefault);
        panel.Children.Add(Ui.Note("Opens Windows Settings, where you choose One Browser for web links. Windows doesn't let apps change this themselves."));

        panel.Children.Add(Ui.Heading("Help fix bugs"));
        panel.Children.Add(Ui.Note("One Browser sends no crash reports itself. If it crashes, Windows may tell Microsoft, depending on your diagnostic data setting (Settings > Privacy & security > Diagnostics & feedback), and the developer sees a summary in the Microsoft Store dashboard."));

        await Ui.Dialog(root, "Settings", panel).ShowAsync();
    }

    private static UIElement SiteList(SortedSet<string> sites, Action<string> remove, string empty)
    {
        var list = new StackPanel { Spacing = 4 };
        void Fill()
        {
            list.Children.Clear();
            if (sites.Count == 0) list.Children.Add(Ui.Note(empty));
            foreach (var site in sites.ToList())
            {
                list.Children.Add(Ui.Row(
                    new TextBlock { Text = site, VerticalAlignment = VerticalAlignment.Center, MinWidth = 300 },
                    Ui.Button("Remove", () => { remove(site); Fill(); })));
            }
        }
        Fill();
        return list;
    }

    /// <summary>
    /// Clears the data of every normal browser (each country and group has its
    /// own): through the open tabs for browsers in use, by deleting the data
    /// folder for the rest. A browser that's running with no normal tab open
    /// can't be reached either way, so its folder goes at the next start.
    /// Returns false when something was left for then.
    /// </summary>
    private static async Task<bool> ClearEverythingAsync(Services services, MainWindow window)
    {
        await services.Web.ClearAllAsync(window.NormalProfiles());
        // One Browser's own history and closed-tab list too.
        services.Library.ClearHistory();
        window.ClearClosedTabs();
        var cleared = window.NormalTabUsers();
        var running = services.Web.Users.ToHashSet();
        var complete = true;
        if (!Directory.Exists(Services.WebDataFolder)) return true;
        foreach (var folder in Directory.GetDirectories(Services.WebDataFolder))
        {
            var user = Path.GetFileName(folder);
            if (cleared.Contains(user)) continue;
            if (running.Contains(user) || !Services.TryDeleteFolder(folder))
            {
                Services.ScheduleClear(user);
                complete = false;
            }
        }
        return complete;
    }
}
