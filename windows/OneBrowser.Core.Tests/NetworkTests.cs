using System.Text.Json.Nodes;
using OneBrowser.Core.Network;
using OneBrowser.Core.Settings;

namespace OneBrowser.Core.Tests;

/// <summary>Reversible stand-in for DPAPI, so tests run on any OS.</summary>
internal sealed class XorSealer : ISealer
{
    public byte[] Seal(byte[] plain) => plain.Select(b => (byte)(b ^ 0x5a)).ToArray();
    public byte[]? Open(byte[] sealedData) => Seal(sealedData);
}

[TestClass]
public sealed class NetworkStoreTests
{
    private static string NewFolder() => Directory.CreateTempSubdirectory().FullName;

    [TestMethod]
    public void ProfilesAreSealedAndSurviveARestart()
    {
        var folder = NewFolder();
        var store = new NetworkStore(folder, new XorSealer());
        var p = CountryProfile.New(ProfileKind.Socks5, "Germany", "de.example", 1080).With(o => o["password"] = "hunter2");
        store.Add([p]);
        var onDisk = File.ReadAllText(Path.Combine(folder, "profiles.sealed"));
        Assert.DoesNotContain("hunter2", onDisk);

        var again = new NetworkStore(folder, new XorSealer());
        Assert.HasCount(1, again.CustomProfiles);
        Assert.AreEqual("de.example", again.CustomProfiles[0].Host);
        Assert.AreEqual(1080, again.CustomProfiles[0].Port);
    }

    [TestMethod]
    public void DeletingAProfileResetsWhatUsedIt()
    {
        var store = new NetworkStore(NewFolder(), new XorSealer());
        var p = CountryProfile.New(ProfileKind.Http, "US", "us.example", 8080);
        store.Add([p]);
        store.Prefs.DefaultProfileId = p.Id;
        store.SetRule("www.Bank.example", p.Id);
        var g = TabGroup.New("Work", profileId: p.Id);
        store.AddGroup(g);
        store.AddGroup(TabGroup.New("Other"));
        IReadOnlyList<string> lost = [];
        var wasDefault = false;
        store.ProfileDeleted += (ids, d) => (lost, wasDefault) = (ids, d);
        store.Delete(p.Id);
        Assert.AreEqual(g.Id, lost.Single());
        Assert.IsTrue(wasDefault);
        Assert.AreEqual(CountryProfile.DirectId, store.Prefs.DefaultProfileId);
        Assert.IsEmpty(store.Prefs.Rules);
        Assert.IsNull(store.Group(g.Id)!.ProfileId);
    }

    [TestMethod]
    public void EngineConfigHasGroupsAsAliasesAndTorPortOnlyWhenOn()
    {
        var store = new NetworkStore(NewFolder(), new XorSealer());
        var p = CountryProfile.New(ProfileKind.Socks5, "NL", "nl.example", 1080);
        store.Add([p]);
        store.AddGroup(new TabGroup("g1", "Shopping", "pink", p.Id));
        store.AddGroup(new TabGroup("g2", "Work"));
        store.SetRule("bank.example", p.Id);

        var config = JsonNode.Parse(store.EngineConfig("0123456789abcdef0123", 9150, [], CountryProfile.DirectId))!.AsObject();
        Assert.AreEqual("0123456789abcdef0123", (string?)config["token"]);
        Assert.AreEqual(0, (int?)config["torSocksPort"]);
        var ids = config["profiles"]!.AsArray().Select(x => (string?)x!["id"]).ToList();
        // Tor is always listed so Tor tabs fail (port 0) instead of going out directly.
        CollectionAssert.AreEqual(new[] { "direct", p.Id, "tor" }, ids);
        Assert.AreEqual(p.Id, (string?)config["aliases"]!["group-g1"]);
        Assert.AreEqual("app", (string?)config["aliases"]!["group-g2"]);
        Assert.AreEqual("bank.example", (string?)config["rules"]![0]!["site"]);
        Assert.AreEqual("system", (string?)config["dns"]!["mode"]);

        store.Prefs.TorEnabled = true;
        config = JsonNode.Parse(store.EngineConfig("0123456789abcdef0123", 9150, [], null))!.AsObject();
        Assert.AreEqual(9150, (int?)config["torSocksPort"]);
        Assert.IsTrue(config["profiles"]!.AsArray().Any(x => (string?)x!["id"] == "tor"));
    }

    [TestMethod]
    public void ASiteRuleMovesTheWholeTab()
    {
        var folder = NewFolder();
        var store = new NetworkStore(folder, new XorSealer());
        var nl = CountryProfile.New(ProfileKind.Socks5, "NL", "nl.example", 1080);
        var uk = CountryProfile.New(ProfileKind.Socks5, "UK", "uk.example", 1080);
        store.Add([nl, uk]);
        store.AddGroup(new TabGroup("g1", "Shopping"));
        var net = new AppNetwork(store, folder);
        string? After(string? host, string? current = null, string? country = null, string? group = null, bool stays = false) =>
            net.RuleAfter(host, current, country, group, stays);

        Assert.IsNull(After("bbc.co.uk"));
        store.SetRule("bbc.co.uk", uk.Id);
        store.SetRule("bank.example", CountryProfile.DirectId);
        Assert.AreEqual(uk.Id, After("WWW.bbc.co.uk."));
        Assert.IsNull(After("notbbc.co.uk"));
        Assert.AreEqual(uk.Id, After("bbc.co.uk", country: nl.Id));
        Assert.IsNull(After("bbc.co.uk", country: uk.Id), "the tab is on it already");
        Assert.IsNull(After("bank.example", country: nl.Id), "the rest of the page keeps its protection");
        // The page leads away: it stays. The person does: it doesn't.
        Assert.AreEqual(uk.Id, After("login.example", uk.Id, stays: true));
        Assert.IsNull(After("login.example", uk.Id));

        Assert.AreEqual(uk.Id, net.UserFor(null, null, uk.Id));
        var ofGroup = net.UserFor(null, "g1", uk.Id);
        Assert.AreNotEqual(uk.Id, ofGroup, "a group keeps its cookies to itself");
        Assert.AreEqual("UK", net.EffectiveProfile(null, "g1", uk.Id).Name);
        var config = JsonNode.Parse(store.EngineConfig("0123456789abcdef0123", 0, [], null))!.AsObject();
        Assert.AreEqual(uk.Id, (string?)config["aliases"]![ofGroup]);

        // Tor that is off still counts, so its site doesn't open another way.
        store.SetRule("bbc.co.uk", CountryProfile.TorId);
        Assert.AreEqual(CountryProfile.TorId, After("bbc.co.uk"));
        Assert.IsNull(After("login.example", uk.Id, stays: true), "its rule is gone");
    }

    [TestMethod]
    public void TurningTorOffKeepsTorTabsOnTor()
    {
        var folder = NewFolder();
        var store = new NetworkStore(folder, new XorSealer());
        store.Prefs.TorEnabled = true;
        store.Prefs.DefaultProfileId = CountryProfile.TorId;
        store.AddGroup(new TabGroup("g1", "Onion", ProfileId: CountryProfile.TorId));
        store.Prefs.TorEnabled = false;
        store.SavePrefs();

        var again = new NetworkStore(folder, new XorSealer());
        Assert.AreEqual(CountryProfile.TorId, again.Prefs.DefaultProfileId, "the default mustn't drop to Direct");
        Assert.AreEqual(CountryProfile.TorId, again.DefaultProfile.Id);
        Assert.IsFalse(again.Profiles.Any(p => p.Id == CountryProfile.TorId), "not offered in menus while off");
        var net = new AppNetwork(again, folder);
        Assert.AreEqual(CountryProfile.TorId, net.UserFor(CountryProfile.TorId, null));
        var config = JsonNode.Parse(again.EngineConfig("0123456789abcdef0123", 9150, [], again.Prefs.DefaultProfileId))!.AsObject();
        Assert.AreEqual(0, (int?)config["torSocksPort"]);
        Assert.AreEqual(CountryProfile.TorId, (string?)config["appProfile"]);
        Assert.AreEqual(CountryProfile.TorId, (string?)config["aliases"]!["group-g1"]);
    }

    [TestMethod]
    public void GroupsCanEachHaveATorCountry()
    {
        var folder = NewFolder();
        var store = new NetworkStore(folder, new XorSealer());
        store.AddGroup(new TabGroup("g1", "Shops", ProfileId: "tor-de"));
        store.AddGroup(new TabGroup("g2", "News", ProfileId: "tor-nl"));
        // With Tor off too: a group mustn't fall back to the default.
        Assert.IsFalse(store.Prefs.TorEnabled);
        Assert.AreEqual("tor-de", store.ProfileFor(store.Group("g1")!).Id);
        Assert.AreEqual("DE", store.ProfileFor(store.Group("g1")!).Country);
        var config = JsonNode.Parse(store.EngineConfig("0123456789abcdef0123", 9150, [], null))!.AsObject();
        Assert.AreEqual("tor-de", (string?)config["aliases"]!["group-g1"]);
        Assert.AreEqual("tor-nl", (string?)config["aliases"]!["group-g2"]);
        Assert.AreEqual(0, (int?)config["torSocksPort"]);
        foreach (var id in new[] { null, "tor", "tor-", "tor-d", "tor-deu", "tor-D1", "direct" })
            Assert.IsNull(CountryProfile.TorCountry(id), id);
        store.Prefs.TorExitCountry = "se";
        var all = JsonNode.Parse(store.EngineConfig("0123456789abcdef0123", 9150, [], null))!["profiles"]!.AsArray();
        Assert.AreEqual("SE", (string?)all.Single(p => (string?)p!["id"] == "tor")!["country"]);
        CollectionAssert.AreEqual(new[] { "direct", "tor-de" }, store.Choices("tor-de").Select(p => p.Id).ToArray());
        store.TurnTorOnFor("tor-de");
        Assert.IsTrue(store.Prefs.TorEnabled);

        var known = TorExitCountry.List(JsonNode.Parse("[{\"code\":\"de\",\"exits\":600},{\"code\":\"fi\",\"exits\":3}]"));
        CollectionAssert.AreEquivalent(new[] { "DE", "FI" }, known.Select(c => c.Code).ToArray());
        Assert.IsTrue(TorExitCountry.List(null).Count > 100);
    }

    private sealed class BrokenSealer : ISealer
    {
        public byte[] Seal(byte[] plain) => plain;
        public byte[]? Open(byte[] sealedData) => null;
    }

    [TestMethod]
    public void UnreadableProfilesFailClosedAndAreKept()
    {
        var folder = NewFolder();
        var store = new NetworkStore(folder, new XorSealer());
        var p = CountryProfile.New(ProfileKind.Socks5, "JP", "jp.example", 1080);
        store.Add([p]);
        store.Prefs.DefaultProfileId = p.Id;
        store.SavePrefs();
        var before = File.ReadAllBytes(Path.Combine(folder, "profiles.sealed"));

        var other = new NetworkStore(folder, new BrokenSealer());
        Assert.IsTrue(other.ProfilesUnreadable);
        Assert.AreEqual(p.Id, other.Prefs.DefaultProfileId, "the default mustn't drop to Direct");
        Assert.ThrowsExactly<IOException>(() => other.Add([CountryProfile.New(ProfileKind.Http, "US", "us.example", 80)]));
        CollectionAssert.AreEqual(before, File.ReadAllBytes(Path.Combine(folder, "profiles.sealed")));
        Assert.IsFalse(new NetworkStore(NewFolder(), new BrokenSealer()).ProfilesUnreadable, "no file is fine");
    }

    [TestMethod]
    public void RemovedBridgeTypesBecomeSnowflake()
    {
        Assert.AreEqual(BridgeMode.Snowflake, BridgeMode.FromKey("obfs4"));
        Assert.AreEqual(BridgeMode.Snowflake, BridgeMode.FromKey("meek-azure"));
        Assert.AreEqual(BridgeMode.None, BridgeMode.FromKey("none"));
        Assert.AreEqual(BridgeMode.None, BridgeMode.FromKey(null));
        Assert.IsFalse(BridgeMode.All.Any(m => m.Key == "obfs4"));
        var prefs = new NetworkPrefs { BridgeModeKey = "obfs4" };
        Assert.AreEqual(BridgeMode.Snowflake, prefs.BridgeMode);
    }

    [TestMethod]
    public void AClosedDnsServiceIsReplaced()
    {
        var folder = NewFolder();
        var store = new NetworkStore(folder, new XorSealer());
        store.Prefs.DnsPresetId = "mullvad";
        store.SavePrefs();
        Assert.AreEqual("quad9", new NetworkStore(folder, new XorSealer()).Prefs.DnsPresetId);
        store.Prefs.DnsPresetId = "mullvad-adblock";
        store.SavePrefs();
        Assert.AreEqual("adguard", new NetworkStore(folder, new XorSealer()).Prefs.DnsPresetId);
    }

    [TestMethod]
    public void PrivateDnsChoices()
    {
        var store = new NetworkStore(NewFolder(), new XorSealer());
        var presets = DnsPreset.ParseList("""
            [{"id":"quad9","name":"Quad9","url":"https://dns.quad9.net/dns-query","bootstrap":["9.9.9.9"]},
             {"id":"nextdns","name":"NextDNS","url":"https://dns.nextdns.io/","needsId":true}]
            """);
        Assert.IsNull(store.Doh(presets));
        store.Prefs.DnsMode = DnsMode.Preset;
        Assert.AreEqual("https://dns.quad9.net/dns-query", store.Doh(presets)!.Value.Url);
        store.Prefs.DnsPresetId = "nextdns";
        Assert.IsNull(store.Doh(presets), "NextDNS without an ID");
        store.Prefs.NextDnsId = "abc123";
        Assert.AreEqual("https://dns.nextdns.io/abc123", store.Doh(presets)!.Value.Url);
        store.Prefs.DnsMode = DnsMode.Custom;
        store.Prefs.DnsCustomUrl = "http://insecure.example";
        Assert.IsNull(store.Doh(presets));
    }

    [TestMethod]
    public void TabsSignInByGroupThenCountryThenApp()
    {
        var folder = NewFolder();
        var store = new NetworkStore(folder, new XorSealer());
        var p = CountryProfile.New(ProfileKind.Socks5, "JP", "jp.example", 1080);
        store.Add([p]);
        store.AddGroup(new TabGroup("g1", "Travel", ProfileId: p.Id));
        var net = new AppNetwork(store, folder);
        Assert.AreEqual("group-g1", net.UserFor(p.Id, "g1"));
        Assert.AreEqual(p.Id, net.UserFor(p.Id, null));
        Assert.AreEqual("deleted", net.UserFor("deleted", null), "the engine refuses it; never the default instead");
        Assert.AreEqual("app", net.UserFor(null, "deleted-group"));
        Assert.AreEqual(p.Id, net.EffectiveProfile(null, "g1").Id);
    }

    [TestMethod]
    public void BridgeListsFromTorBundle()
    {
        var json = """{"snowflake":["snowflake 192.0.2.3:80 FP url=https://x"],"webtunnel":[]}""";
        Assert.HasCount(1, TorController.Pick(json, "snowflake"));
        Assert.IsEmpty(TorController.Pick(json, "webtunnel"));
        Assert.IsEmpty(TorController.Pick("not json", "snowflake"));
    }

    [TestMethod]
    public async Task BrowsersGetALastingPortWhileTheEngineIsDown()
    {
        var folder = NewFolder();
        var net = new AppNetwork(new NetworkStore(folder, new XorSealer()), folder);
        await net.StartAsync(Path.Combine(folder, "missing-helper.exe"), folder, folder);
        Assert.IsNotNull(net.Problem);
        var port = await net.PortForAsync("app");
        Assert.IsGreaterThan(0, port);
        Assert.AreEqual(port, await net.PortForAsync("app"), "the same port each time");
        Assert.AreNotEqual(port, await net.PortForAsync("group-g1"));
        var again = new AppNetwork(new NetworkStore(folder, new XorSealer()), folder);
        await again.StartAsync(Path.Combine(folder, "missing-helper.exe"), folder, folder);
        Assert.AreEqual(port, await again.PortForAsync("app"), "remembered for the next start");
    }

    [TestMethod]
    public void FlagsAndProfileLabels()
    {
        Assert.AreEqual("🇩🇪", CountryProfile.FlagFor("de"));
        Assert.AreEqual("🌐", CountryProfile.FlagFor(null));
        var p = CountryProfile.New(ProfileKind.Ssh, "", "ssh.example", 22);
        Assert.AreEqual("SSH server", p.Name);
        Assert.AreEqual("SSH server · ssh.example:22", p.Subtitle);
    }
}

[TestClass]
public sealed class SettingsTests
{
    [TestMethod]
    public void SettingsRoundTripWithSafeDefaults()
    {
        var path = Path.Combine(Directory.CreateTempSubdirectory().FullName, "settings.json");
        var s = AppSettings.Load(path);
        Assert.IsTrue(s.BlockTrackers && s.BlockPopups && s.HttpsOnly && s.CleanTrackingLinks);
        Assert.AreEqual("duckduckgo", s.SearchEngine.Key);
        Assert.IsTrue(s.AskBeforeOtherApps);
        s.SetShields(false, "www.Example.com");
        s.SetPopupsAllowed(true, "games.example");
        s.AlwaysPrivate = true;
        s.Save();
        var again = AppSettings.Load(path);
        Assert.IsFalse(again.ShieldsUp("example.com"));
        Assert.IsTrue(again.PopupsAllowed("www.games.example"));
        Assert.IsTrue(again.AlwaysPrivate);
    }

    [TestMethod]
    public void BrokenSettingsFileFallsBackToDefaults()
    {
        var path = Path.Combine(Directory.CreateTempSubdirectory().FullName, "settings.json");
        File.WriteAllText(path, "{not json");
        Assert.IsTrue(AppSettings.Load(path).BlockTrackers);
    }
}

/// <summary>
/// Runs the real engine helper when ONECORE_HOST points at it (the build
/// script and CI set it), as the app does.
/// </summary>
[TestClass]
public sealed class EngineHostTests
{
    private static string? HostPath()
    {
        var path = Environment.GetEnvironmentVariable("ONECORE_HOST");
        return path != null && File.Exists(path) ? path : null;
    }

    [TestMethod]
    public async Task HelperStartsTheEngineAndOpensPorts()
    {
        var path = HostPath();
        if (path == null)
        {
            Assert.Inconclusive("Set ONECORE_HOST to the built onecore-host program.");
            return;
        }
        var folder = Directory.CreateTempSubdirectory().FullName;
        await using var host = EngineHost.Start(path);
        Assert.IsFalse(string.IsNullOrEmpty(await host.VersionAsync()));
        var presets = DnsPreset.ParseList(await host.DnsPresetsJsonAsync());
        Assert.IsNotEmpty(presets);

        var store = new NetworkStore(folder, new XorSealer());
        store.AddGroup(new TabGroup("g1", "Work"));
        var config = store.EngineConfig("0123456789abcdef0123456789", 0, presets, CountryProfile.DirectId);
        Assert.IsGreaterThan(0, await host.StartAsync(config));
        var app = await host.ListenAsAsync("app");
        var group = await host.ListenAsAsync("group-g1");
        Assert.AreNotEqual(app, group);
        Assert.AreEqual(app, await host.ListenAsAsync("app"));

        await Assert.ThrowsExactlyAsync<EngineException>(() => host.StartAsync("""{"token":"short"}"""));
        var link = await host.ParseLinkAsync("socks5://user:pass@198.51.100.7:1080#Paris");
        Assert.AreEqual(ProfileKind.Socks5, link.Kind);
        Assert.AreEqual("198.51.100.7", link.Host);
    }

    [TestMethod]
    public async Task LocalPortsAskForTheAppsPassword()
    {
        var path = HostPath();
        if (path == null)
        {
            Assert.Inconclusive("Set ONECORE_HOST to the built onecore-host program.");
            return;
        }
        var folder = Directory.CreateTempSubdirectory().FullName;
        var net = new AppNetwork(new NetworkStore(folder, new XorSealer()), folder);
        await net.StartAsync(path, folder, folder);
        try
        {
            Assert.IsNull(net.Problem);
            var port = await net.PortForAsync("app");
            using (var other = new HttpClient(new HttpClientHandler { Proxy = new System.Net.WebProxy($"http://127.0.0.1:{port}"), UseProxy = true }))
            {
                var refused = await other.GetAsync("http://example.invalid/");
                Assert.AreEqual(System.Net.HttpStatusCode.ProxyAuthenticationRequired, refused.StatusCode, "another program without the password");
                var challenge = string.Join(", ", refused.Headers.ProxyAuthenticate);
                Assert.IsTrue(net.IsFrontChallenge(challenge), challenge);
            }
            Assert.IsFalse(net.IsFrontChallenge("Basic realm=\"One Browser\""), "a website's prompt");
            using var app = new HttpClient(new HttpClientHandler { Proxy = new System.Net.WebProxy($"http://127.0.0.1:{port}") { Credentials = net.FrontCredential }, UseProxy = true });
            var response = await app.GetAsync("http://example.invalid/");
            Assert.AreNotEqual(System.Net.HttpStatusCode.ProxyAuthenticationRequired, response.StatusCode, "the app with the password");
        }
        finally
        {
            await net.CloseAsync();
        }
    }

    [TestMethod]
    public async Task UnreadableProfilesStopTheAppsOwnTraffic()
    {
        var path = HostPath();
        if (path == null)
        {
            Assert.Inconclusive("Set ONECORE_HOST to the built onecore-host program.");
            return;
        }
        var folder = Directory.CreateTempSubdirectory().FullName;
        var good = new NetworkStore(folder, new XorSealer());
        good.Add([CountryProfile.New(ProfileKind.Socks5, "JP", "jp.example", 1080)]);
        var store = new NetworkStore(folder, new BrokenSealer());
        Assert.IsTrue(store.ProfilesUnreadable);
        var net = new AppNetwork(store, folder);
        await net.StartAsync(path, folder, folder);
        try
        {
            StringAssert.Contains(net.Problem, "Pages are stopped");
            var port = await net.PortForAsync("app");
            using var http = new HttpClient(new HttpClientHandler { Proxy = new System.Net.WebProxy($"http://127.0.0.1:{port}"), UseProxy = true });
            var response = await http.GetAsync("http://example.com/");
            Assert.AreEqual(System.Net.HttpStatusCode.ServiceUnavailable, response.StatusCode);
        }
        finally
        {
            await net.CloseAsync();
        }
    }

    private sealed class BrokenSealer : ISealer
    {
        public byte[] Seal(byte[] plain) => plain;
        public byte[]? Open(byte[] sealedData) => null;
    }
}
