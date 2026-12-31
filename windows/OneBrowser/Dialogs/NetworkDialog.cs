using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using OneBrowser.Core.Network;

namespace OneBrowser;

/// <summary>
/// Country profiles (the user's own proxies and servers), private DNS, Tor
/// and per-site rules. Users bring their own servers; One Browser runs none.
/// </summary>
internal static class NetworkDialog
{
    public const string UnreadableMessage =
        "They may belong to another Windows account, or the file is damaged. Pages won't open until this is fixed, so nothing goes out directly by mistake. Sign in to the Windows account that saved them, or delete the folder network in One Browser's data to start again.";

    public static async Task ShowAsync(XamlRoot root, Services services)
    {
        var net = services.Network;
        var store = net.Store;
        var panel = Ui.Stack();

        if (net.Problem != null)
            panel.Children.Add(new InfoBar { IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Error, Title = "Network engine", Message = net.Problem });
        if (store.ProfilesUnreadable)
            panel.Children.Add(new InfoBar { IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Error, Title = "Your country profiles couldn't be opened", Message = UnreadableMessage });

        // Profiles
        panel.Children.Add(Ui.Heading("Country profiles"));
        panel.Children.Add(Ui.Note("Tabs go out through the default profile unless you pick another for a tab or a group. If a server is down, pages fail instead of going out directly."));
        var list = new StackPanel { Spacing = 6 };
        panel.Children.Add(list);

        void Fill()
        {
            list.Children.Clear();
            foreach (var p in store.Profiles)
            {
                var isDefault = store.DefaultProfile.Id == p.Id;
                var label = new TextBlock
                {
                    Text = $"{(p.Kind == ProfileKind.Tor ? "🧅" : p.Flag)}  {p.Name}{(isDefault ? "   (default)" : "")}\n{p.Subtitle}",
                    MinWidth = 300,
                    VerticalAlignment = VerticalAlignment.Center,
                };
                var result = new TextBlock { VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap, MaxWidth = 220, FontSize = 12 };
                var test = Ui.Button("Test", () => { });
                test.Click += async (_, _) =>
                {
                    if (net.Host == null) return;
                    test.IsEnabled = false;
                    result.Text = "Testing…";
                    var r = await net.Host.TestProfileAsync(p.Id);
                    result.Text = r.Ok ? $"Works: {r.Ip} ({r.Country}), {r.LatencyMs} ms" : r.Error ?? "Didn't connect.";
                    if (r.SshHostKey != null) result.Text += $"\nServer key {r.SshHostKey}. Add it to the profile to trust it.";
                    test.IsEnabled = true;
                };
                var row = Ui.Row(label, test);
                if (!isDefault)
                    row.Children.Add(Ui.Button("Make default", () => { store.Prefs.DefaultProfileId = p.Id; store.SavePrefs(); _ = net.ApplyAsync(); Fill(); }));
                if (p.Kind != ProfileKind.Direct && p.Kind != ProfileKind.Tor)
                    row.Children.Add(Ui.Button("Delete", () =>
                    {
                        try { store.Delete(p.Id); }
                        catch (IOException e) { result.Text = e.Message; return; }
                        Fill();
                        // The pages that used it are being taken away; until they're gone the engine keeps the old way.
                        _ = Task.Delay(500).ContinueWith(_ => list.DispatcherQueue.TryEnqueue(() => _ = net.ApplyAsync()));
                    }));
                row.Children.Add(result);
                list.Children.Add(row);
            }
        }
        Fill();

        // Add by link
        panel.Children.Add(Ui.Heading("Add a server"));
        var link = new TextBox { PlaceholderText = "vless://…, socks5://user:pass@host:port, http://…, ssh://…, or host:port:user:pass", MinWidth = 480 };
        var linkNote = Ui.Note("Paste a link from your provider or your own server.");
        panel.Children.Add(link);
        var addLink = Ui.Button("Add", () => { }, accent: true);
        addLink.Click += async (_, _) =>
        {
            if (net.Host == null) return;
            try
            {
                var p = await net.Host.ParseLinkAsync(link.Text.Trim());
                store.Add(new[] { p });
                link.Text = "";
                linkNote.Text = $"Added {p.Name}.";
                await net.ApplyAsync();
                Fill();
            }
            catch (Exception e) when (e is EngineException or IOException)
            {
                linkNote.Text = e.Message;
            }
        };
        panel.Children.Add(Ui.Row(addLink));
        panel.Children.Add(linkNote);

        // Accounts
        panel.Children.Add(Ui.Heading("Import from an account you already have"));
        var providers = new List<(string Key, string Label)>
        {
            ("webshare", "Webshare (API key)"),
            ("nordSocks", "NordVPN SOCKS5 (service credentials)"),
            ("nordHttps", "NordVPN HTTPS proxies (service credentials)"),
            ("pia", "Private Internet Access SOCKS5"),
        };
        var provider = providers[0].Key;
        var user = new TextBox { Header = "User name", MinWidth = 240 };
        var pass = new PasswordBox { Header = "Password or API key", MinWidth = 240 };
        var country = new TextBox { Header = "Country (two letters, NordVPN HTTPS)", MaxLength = 2, Width = 120 };
        var importNote = Ui.Note("Your details go only to that provider, to list its servers.");
        panel.Children.Add(Ui.Combo("Provider", providers, x => x.Label, providers[0], x => provider = x.Key));
        panel.Children.Add(Ui.Row(user, pass, country));
        var import = Ui.Button("Import servers", () => { });
        import.Click += async (_, _) =>
        {
            if (net.Host == null) return;
            import.IsEnabled = false;
            importNote.Text = "Asking the provider…";
            try
            {
                var p = provider switch
                {
                    "webshare" => new JsonObject { ["apiKey"] = pass.Password },
                    "nordHttps" => new JsonObject { ["username"] = user.Text, ["password"] = pass.Password, ["country"] = country.Text, ["limit"] = 3 },
                    _ => new JsonObject { ["username"] = user.Text, ["password"] = pass.Password },
                };
                var found = await net.Host.ImportAccountAsync(provider, p);
                store.Add(found);
                importNote.Text = $"Added {found.Count} servers.";
                pass.Password = "";
                await net.ApplyAsync();
                Fill();
            }
            catch (Exception e) when (e is EngineException or IOException)
            {
                importNote.Text = e.Message;
            }
            import.IsEnabled = true;
        };
        panel.Children.Add(Ui.Row(import));
        panel.Children.Add(importNote);

        // Private DNS
        panel.Children.Add(Ui.Heading("Private DNS"));
        panel.Children.Add(Ui.Note("Encrypted lookups for sites that go out directly. Sites reached through a profile or Tor are looked up at the far end."));
        var dnsChoices = new List<string> { "system" };
        dnsChoices.AddRange(net.DnsPresets.Select(d => d.Id));
        dnsChoices.Add("custom");
        var currentDns = store.Prefs.DnsMode switch
        {
            DnsMode.Preset => store.Prefs.DnsPresetId,
            DnsMode.Custom => "custom",
            _ => "system",
        };
        var nextDns = new TextBox { Header = "NextDNS ID", Text = store.Prefs.NextDnsId, Width = 200 };
        var customDns = new TextBox { Header = "DNS-over-HTTPS address", Text = store.Prefs.DnsCustomUrl, PlaceholderText = "https://…/dns-query", MinWidth = 400 };
        panel.Children.Add(Ui.Combo("DNS", dnsChoices, id => id switch
        {
            "system" => "Your network's DNS",
            "custom" => "Custom DNS-over-HTTPS",
            _ => net.DnsPresets.FirstOrDefault(d => d.Id == id) is { } d ? $"{d.Name} – {d.Detail}" : id,
        }, currentDns, id =>
        {
            store.Prefs.DnsMode = id == "system" ? DnsMode.System : id == "custom" ? DnsMode.Custom : DnsMode.Preset;
            if (store.Prefs.DnsMode == DnsMode.Preset) store.Prefs.DnsPresetId = id;
            store.SavePrefs();
            _ = net.ApplyAsync();
        }));
        nextDns.LostFocus += (_, _) => { store.Prefs.NextDnsId = nextDns.Text.Trim(); store.SavePrefs(); _ = net.ApplyAsync(); };
        customDns.LostFocus += (_, _) => { store.Prefs.DnsCustomUrl = customDns.Text.Trim(); store.SavePrefs(); _ = net.ApplyAsync(); };
        panel.Children.Add(Ui.Row(nextDns, customDns));

        // Tor
        panel.Children.Add(Ui.Heading("Tor"));
        var torStatus = Ui.Note(TorText(net));
        net.Changed += () => torStatus.DispatcherQueue.TryEnqueue(() => torStatus.Text = TorText(net));
        panel.Children.Add(Ui.Toggle("Built-in Tor", store.Prefs.TorEnabled, v => { store.Prefs.TorEnabled = v; store.SavePrefs(); _ = net.ApplyAsync().ContinueWith(_ => torStatus.DispatcherQueue.TryEnqueue(Fill)); }));
        panel.Children.Add(torStatus);
        var exit = new TextBox { Header = "Exit country (two letters, or empty for any)", Text = store.Prefs.TorExitCountry, MaxLength = 2, Width = 280 };
        exit.LostFocus += (_, _) => { store.Prefs.TorExitCountry = exit.Text.Trim().ToLowerInvariant(); store.SavePrefs(); _ = net.ApplyAsync(); };
        panel.Children.Add(exit);
        panel.Children.Add(Ui.Combo("Bridges (when Tor is blocked where you are)", BridgeMode.All, m => m.DisplayName, store.Prefs.BridgeMode, m => { store.Prefs.BridgeMode = m; store.SavePrefs(); _ = net.ApplyAsync(); }));
        var custom = new TextBox { Header = "My own bridges (one per line)", Text = store.Prefs.CustomBridges, AcceptsReturn = true, Height = 90, TextWrapping = TextWrapping.Wrap };
        custom.LostFocus += (_, _) => { store.Prefs.CustomBridges = custom.Text; store.SavePrefs(); _ = net.ApplyAsync(); };
        panel.Children.Add(custom);
        panel.Children.Add(Ui.Row(
            Ui.Button("New Tor identity", () => _ = net.Tor?.NewIdentityAsync()),
            Ui.Button("Get fresh bridges", () => _ = net.Tor?.RefreshBridgesAsync().ContinueWith(_ => net.ApplyAsync()))));

        // Site rules
        panel.Children.Add(Ui.Heading("Sites that always use a profile"));
        panel.Children.Add(Ui.Note("For example, always reach your bank directly, or a streaming site through one country. With a server or Tor, everything the site's pages load goes the same way, and the site opens with that profile's own cookies, so you may have to sign in to it again."));
        var rules = new StackPanel { Spacing = 4 };
        panel.Children.Add(rules);
        void FillRules()
        {
            rules.Children.Clear();
            foreach (var r in store.Prefs.Rules.ToList())
            {
                var p = store.Profile(r.ProfileId);
                rules.Children.Add(Ui.Row(
                    new TextBlock { Text = $"{r.Site}  →  {p?.Name ?? r.ProfileId}", MinWidth = 360, VerticalAlignment = VerticalAlignment.Center },
                    Ui.Button("Remove", () => { store.SetRule(r.Site, null); _ = net.ApplyAsync(); FillRules(); })));
            }
        }
        FillRules();
        var site = new TextBox { PlaceholderText = "example.com", Width = 220 };
        string ruleProfile = CountryProfile.DirectId;
        var profilePick = Ui.Combo("", store.Profiles, p => p.Name, store.Profiles[0], p => ruleProfile = p.Id);
        panel.Children.Add(Ui.Row(site, profilePick, Ui.Button("Add rule", () =>
        {
            store.SetRule(site.Text, ruleProfile);
            site.Text = "";
            _ = net.ApplyAsync();
            FillRules();
        })));

        await Ui.Dialog(root, "Country profiles, Tor and DNS", panel).ShowAsync();
    }

    private static string TorText(AppNetwork net) => net.Tor?.State switch
    {
        TorController.Phase.Ready => "Connected to Tor. Pick Tor as a tab's or group's country to use it.",
        TorController.Phase.Starting => $"Connecting… {net.Tor.Progress}% {net.Tor.Summary}",
        TorController.Phase.Failed => "Tor didn't start: " + net.Tor.Summary,
        _ => "Off. Tor hides your address by sending pages through three volunteer relays; it's slower.",
    };
}
