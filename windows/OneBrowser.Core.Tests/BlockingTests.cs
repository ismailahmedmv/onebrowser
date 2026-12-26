using OneBrowser.Core.Blocking;
using OneBrowser.Core.Browsing;

namespace OneBrowser.Core.Tests;

/// <summary>The same cases as the Android FilterEngineTest, so both apps block alike.</summary>
[TestClass]
public sealed class FilterEngineTests
{
    private static FilterEngine Engine(params string[] lines)
    {
        var e = new FilterEngine();
        e.Load(lines);
        return e;
    }

    private static bool Blocks(FilterEngine e, string url, string page = "news.example", int type = RequestType.Script)
    {
        var host = url.Split("://")[1].Split('/')[0].Split(':')[0];
        var bare = host.StartsWith("www.") ? host[4..] : host;
        var third = !(bare == page || bare.EndsWith("." + page));
        return e.ShouldBlock(url, host, $"https://{page}/", page, type, third);
    }

    [TestMethod]
    public void DomainRulesBlockSubdomains()
    {
        var e = Engine("D\tads.example.net", "T\ttracker.example.org");
        Assert.IsTrue(Blocks(e, "https://ads.example.net/x.js"));
        Assert.IsTrue(Blocks(e, "https://cdn.ads.example.net/x.js"));
        Assert.IsFalse(Blocks(e, "https://example.net/x.js"));
        Assert.IsFalse(Blocks(e, "https://notads.example.net/x.js"));
        Assert.IsTrue(Blocks(e, "https://tracker.example.org/p.gif"));
        Assert.IsFalse(Blocks(e, "https://tracker.example.org/p.gif", page: "tracker.example.org"));
    }

    [TestMethod]
    public void BareDomainLinesCountAsDomains()
    {
        var e = Engine("2o7.net", "ads.yahoo.com");
        Assert.IsTrue(Blocks(e, "https://x.2o7.net/b/ss"));
        Assert.AreEqual(2, e.DomainCount);
    }

    [TestMethod]
    public void PatternRules()
    {
        var e = Engine(
            "B\t2047\t0\t\t\t/banner/ads/",
            "B\t2047\t0\t\t\t||cdn.example.com/ads^",
            "B\t2\t1\t\t\t/pixel.gif|",
            "B\t2047\t0\t\t\t|https://exact.example/a*b.js");
        Assert.IsTrue(Blocks(e, "https://news.example/banner/ads/top.png", type: RequestType.Image));
        Assert.IsTrue(Blocks(e, "https://cdn.example.com/ads?x=1"));
        Assert.IsTrue(Blocks(e, "https://cdn.example.com/ads"));
        Assert.IsFalse(Blocks(e, "https://cdn.example.com/adserver.js"));
        Assert.IsTrue(Blocks(e, "https://t.example/pixel.gif", type: RequestType.Image));
        Assert.IsFalse(Blocks(e, "https://t.example/pixel.gif?x", type: RequestType.Image));
        Assert.IsFalse(Blocks(e, "https://t.example/pixel.gif", type: RequestType.Script));
        Assert.IsFalse(Blocks(e, "https://news.example/pixel.gif", type: RequestType.Image));
        Assert.IsTrue(Blocks(e, "https://exact.example/a-long-b.js"));
        Assert.IsFalse(Blocks(e, "http://exact.example/a-long-b.js"));
    }

    [TestMethod]
    public void ExceptionsAndImportant()
    {
        var e = Engine(
            "D\tads.example.net",
            "A\t2047\t0\tnews.example\t\t||ads.example.net/allowed^",
            "B\t2047\t0\t\t\t/track.js",
            "I\t2047\t0\t\t\t/always-blocked.js",
            "A\t2047\t0\t\t\t/always-blocked.js");
        Assert.IsFalse(Blocks(e, "https://ads.example.net/allowed/x.js"));
        Assert.IsTrue(Blocks(e, "https://ads.example.net/allowed/x.js", page: "other.example"));
        Assert.IsTrue(Blocks(e, "https://x.example/always-blocked.js"));
    }

    [TestMethod]
    public void DomainOption()
    {
        var e = Engine("B\t2047\t0\tsite.example,~shop.site.example\t\t/promo.js");
        Assert.IsTrue(Blocks(e, "https://cdn.example/promo.js", page: "site.example"));
        Assert.IsTrue(Blocks(e, "https://cdn.example/promo.js", page: "www.site.example"));
        Assert.IsFalse(Blocks(e, "https://cdn.example/promo.js", page: "shop.site.example"));
        Assert.IsFalse(Blocks(e, "https://cdn.example/promo.js", page: "other.example"));
    }

    [TestMethod]
    public void PageExceptions()
    {
        var e = Engine(
            "D\tads.example.net",
            "A\t4096\t0\t\t\t||trusted.example^",
            "A\t0\t0\t\tg\t||nogeneric.example^",
            "A\t0\t0\t\te\t||nohiding.example^");
        Assert.IsFalse(Blocks(e, "https://ads.example.net/x.js", page: "trusted.example"));
        Assert.AreEqual(FilterEngine.HideGeneric, e.HidingExceptions("https://nogeneric.example/", "nogeneric.example"));
        Assert.AreEqual(FilterEngine.HideAll, e.HidingExceptions("https://nohiding.example/a", "nohiding.example"));
        Assert.AreEqual(FilterEngine.HideAll, e.HidingExceptions("https://trusted.example/", "trusted.example"));
        Assert.AreEqual(0, e.HidingExceptions("https://news.example/", "news.example"));
    }

    [TestMethod]
    public void Popups()
    {
        var e = Engine("B\t2048\t1\t\t\t||popads.example^", "D\tads.example.net");
        Assert.IsTrue(e.ShouldBlockPopup("https://popads.example/go", "popads.example", "https://news.example/", "news.example", true));
        Assert.IsTrue(e.ShouldBlockPopup("https://ads.example.net/c", "ads.example.net", "https://news.example/", "news.example", true));
        Assert.IsFalse(e.ShouldBlockPopup("https://login.example/oauth", "login.example", "https://news.example/", "news.example", true));
        Assert.IsFalse(Blocks(e, "https://popads.example/go"));
    }

    [TestMethod]
    public void CosmeticStyleSheets()
    {
        var c = new CosmeticFilter();
        c.Load(["G\t.ad-box", "G\t#banner-ad", "S\tsite.example\t.sidebar-promo", "X\tkeep.example\t.ad-box"]);
        var news = c.StyleSheetFor("news.example");
        Assert.IsTrue(news.Contains(".ad-box") && news.Contains("#banner-ad") && !news.Contains(".sidebar-promo"));
        Assert.Contains(".sidebar-promo", c.StyleSheetFor("www.site.example"));
        Assert.DoesNotContain(".ad-box", c.StyleSheetFor("keep.example"));
        Assert.DoesNotContain(".ad-box", c.StyleSheetFor("site.example", FilterEngine.HideGeneric));
        Assert.AreEqual("", c.StyleSheetFor("site.example", FilterEngine.HideAll));
        var script = CosmeticFilter.InjectionScript("a[href=\"x\"]</style><script>{display:none}");
        Assert.DoesNotContain("</style>", script);
    }

    [TestMethod]
    public void BlockerUsesUpdatedListsFirst()
    {
        var bundled = Directory.CreateTempSubdirectory().FullName;
        var updated = Directory.CreateTempSubdirectory().FullName;
        File.WriteAllLines(Path.Combine(bundled, Blocker.FiltersFile), ["D\told.example"]);
        File.WriteAllLines(Path.Combine(updated, Blocker.FiltersFile), ["D\tnew.example"]);
        var b = new Blocker();
        b.Load(bundled, updated);
        Assert.IsTrue(b.IsListed("x.new.example"));
        Assert.IsFalse(b.IsListed("old.example"));
        b.Load(bundled, Path.Combine(updated, "missing"));
        Assert.IsTrue(b.IsListed("old.example"));
    }

    /// <summary>When the real lists are next to the tests, check a few well-known cases and the speed target.</summary>
    [TestMethod]
    public void RealListsBlockKnownTrackersQuickly()
    {
        var folder = RealListsFolder();
        if (folder == null)
        {
            Assert.Inconclusive("filters.txt isn't in this checkout yet (it comes with the stronger-blocking branch).");
            return;
        }
        var b = new Blocker();
        b.Load(folder);
        Assert.IsTrue(b.ShouldBlock("https://www.google-analytics.com/analytics.js", "www.google-analytics.com", RequestType.Script, "https://news.example/", "news.example"));
        Assert.IsTrue(b.ShouldBlock("https://securepubads.g.doubleclick.net/tag/js/gpt.js", "securepubads.g.doubleclick.net", RequestType.Script, "https://news.example/", "news.example"));
        Assert.IsFalse(b.ShouldBlock("https://cdn.jsdelivr.net/npm/vue@3/dist/vue.global.js", "cdn.jsdelivr.net", RequestType.Script, "https://news.example/", "news.example"));
        var watch = System.Diagnostics.Stopwatch.StartNew();
        const int n = 20000;
        for (var i = 0; i < n; i++)
            b.ShouldBlock($"https://cdn{i % 50}.example.com/assets/app-{i}.js?v={i}", $"cdn{i % 50}.example.com", RequestType.Script, "https://news.example/", "news.example");
        var perRequest = watch.Elapsed.TotalMilliseconds / n;
        Assert.IsLessThan(0.1, perRequest, $"{perRequest:F4} ms per request");
    }

    internal static string? RealListsFolder()
    {
        var fromEnv = Environment.GetEnvironmentVariable("ONEBROWSER_LISTS");
        if (fromEnv != null && File.Exists(Path.Combine(fromEnv, Blocker.FiltersFile))) return fromEnv;
        var dir = AppContext.BaseDirectory;
        while (dir != null)
        {
            var assets = Path.Combine(dir, "android", "app", "src", "main", "assets");
            if (File.Exists(Path.Combine(assets, Blocker.FiltersFile))) return assets;
            dir = Path.GetDirectoryName(dir);
        }
        return null;
    }
}

[TestClass]
public sealed class SiteTests
{
    [TestMethod]
    public void NormalizedLowercasesAndDropsWww()
    {
        Assert.AreEqual("example.com", Site.Normalized("WWW.Example.COM"));
        Assert.AreEqual("wwwexample.com", Site.Normalized("wwwexample.com"));
    }

    [TestMethod]
    public void BaseDomain()
    {
        Assert.AreEqual("example.com", Site.Base("a.b.Example.com"));
        Assert.AreEqual("bbc.co.uk", Site.Base("news.bbc.co.uk"));
        Assert.AreEqual("example.com.au", Site.Base("shop.example.com.au"));
        Assert.AreEqual("localhost", Site.Base("localhost"));
    }

    [TestMethod]
    public void IsLocal()
    {
        foreach (var h in new[] { "localhost", "printer.local", "app.localhost", "127.0.0.1", "10.0.0.5", "192.168.1.1", "172.16.0.1", "172.31.255.255", "[::1]" })
            Assert.IsTrue(Site.IsLocal(h), h);
        foreach (var h in new[] { "example.com", "8.8.8.8", "172.32.0.1", "192.169.0.1", "localhost.example.com" })
            Assert.IsFalse(Site.IsLocal(h), h);
    }

    [TestMethod]
    public void AddressesAndSearches()
    {
        string? Open(string t) => AddressParser.UrlFor(t, SearchEngine.Google);
        Assert.AreEqual("https://example.com/a?b=1", Open("  https://example.com/a?b=1 "));
        Assert.AreEqual("https://example.com", Open("example.com"));
        Assert.AreEqual("https://example.com/path", Open("example.com/path"));
        Assert.AreEqual("https://localhost:8080", Open("localhost:8080"));
        Assert.AreEqual("https://www.google.com/search?q=private%20browser", Open("private browser"));
        Assert.AreEqual("https://www.google.com/search?q=a%26b%3Dc", Open("a&b=c"));
        Assert.IsNull(Open("   "));
        // Two dots in a row is a search, not a broken address.
        Assert.StartsWith("https://www.google.com/search", Open("example..com")!);
    }

    [TestMethod]
    public void DuckDuckGoIsTheDefaultSearch()
    {
        Assert.AreEqual(SearchEngine.DuckDuckGo, SearchEngine.FromKey(null));
        Assert.AreEqual(SearchEngine.DuckDuckGo, SearchEngine.FromKey("removed-engine"));
        Assert.AreEqual(SearchEngine.Google, SearchEngine.FromKey("google"), "a saved choice is kept");
    }

    [TestMethod]
    public void LinkCleaning()
    {
        Assert.AreEqual("https://shop.example/item?id=5", LinkCleaner.Clean("https://shop.example/item?utm_source=x&id=5&fbclid=abc"));
        Assert.AreEqual("https://shop.example/item#top", LinkCleaner.Clean("https://shop.example/item?gclid=1#top"));
        Assert.IsNull(LinkCleaner.Clean("https://shop.example/item?id=5"));
        Assert.IsNull(LinkCleaner.Clean("https://shop.example/item"));
        Assert.AreEqual("https://a.example/?q=1", LinkCleaner.Clean("https://a.example/?q=1&UTM_Medium=2"));
    }
}
