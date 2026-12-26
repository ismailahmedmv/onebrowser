using OneBrowser.Core.Browsing;

namespace OneBrowser.Core.Tests;

[TestClass]
public sealed class LibraryTests
{
    private static string Folder() => Directory.CreateTempSubdirectory().FullName;

    [TestMethod]
    public void BookmarksToggleAndPersist()
    {
        var folder = Folder();
        var lib = new BrowsingLibrary(folder);
        Assert.IsTrue(lib.ToggleBookmark("https://news.example/a", "A story"));
        Assert.IsFalse(lib.ToggleBookmark("data:text/html,x", "own page"), "only web pages");
        Assert.IsTrue(new BrowsingLibrary(folder).IsBookmarked("https://news.example/a"));
        Assert.IsFalse(lib.ToggleBookmark("https://news.example/a", "A story"), "second press removes it");
        Assert.IsEmpty(new BrowsingLibrary(folder).Bookmarks);
    }

    [TestMethod]
    public void HistoryMergesSearchesAndClears()
    {
        var folder = Folder();
        var lib = new BrowsingLibrary(folder);
        var t = DateTimeOffset.UtcNow.AddHours(-1);
        lib.AddVisit("https://news.example/a", "", t);
        lib.AddVisit("https://news.example/a", "Harbour reopens", t.AddSeconds(5)); // the title arrived
        lib.AddVisit("https://shop.example/", "Shop", t.AddMinutes(1));
        lib.AddVisit("about:blank", "nothing", t.AddMinutes(2));
        var again = new BrowsingLibrary(folder);
        Assert.HasCount(2, again.History());
        Assert.AreEqual("Shop", again.History()[0].Title, "newest first");
        Assert.AreEqual("Harbour reopens", again.History("harbour").Single().Title);
        again.ClearHistory();
        Assert.IsEmpty(new BrowsingLibrary(folder).History());
    }

    [TestMethod]
    public void OldVisitsAreDropped()
    {
        var folder = Folder();
        var lib = new BrowsingLibrary(folder);
        lib.AddVisit("https://old.example/", "Old", DateTimeOffset.UtcNow.AddDays(-(BrowsingLibrary.KeepDays + 1)));
        lib.AddVisit("https://new.example/", "New");
        Assert.AreEqual("New", new BrowsingLibrary(folder).History().Single().Title);
    }

    [TestMethod]
    public void SessionAndClosedTabs()
    {
        var folder = Folder();
        var lib = new BrowsingLibrary(folder);
        lib.SaveSession([new SavedTab("https://a.example/", "A", null, "g1"), new SavedTab("data:x", "start page", null, null)]);
        var saved = new BrowsingLibrary(folder).LoadSession();
        Assert.HasCount(1, saved);
        Assert.AreEqual("g1", saved[0].GroupId);
        lib.ClearSession();
        Assert.IsEmpty(new BrowsingLibrary(folder).LoadSession());

        var closed = new ClosedTabs();
        for (var i = 0; i < ClosedTabs.Max + 3; i++) closed.Add(new SavedTab($"https://site{i}.example/", "", null, null));
        Assert.HasCount(ClosedTabs.Max, closed.Items);
        Assert.AreEqual($"https://site{ClosedTabs.Max + 2}.example/", closed.TakeLatest()!.Url);
    }

    [TestMethod]
    public void DamagedEntriesAreSkipped()
    {
        var folder = Directory.CreateTempSubdirectory().FullName;
        var now = DateTimeOffset.UtcNow.ToString("o");
        File.WriteAllLines(Path.Combine(folder, "history.jsonl"),
        [
            $$"""{"url":null,"title":null,"at":"{{now}}"}""",
            $$"""{"url":"https://example.org/","title":null,"at":"{{now}}"}""",
        ]);
        File.WriteAllText(Path.Combine(folder, "bookmarks.json"), """[{"url":null,"title":"x","added":"2026-12-26T00:00:00Z"}]""");
        File.WriteAllText(Path.Combine(folder, "session.json"), """[{"url":null,"title":null}]""");
        var lib = new BrowsingLibrary(folder);
        var found = lib.History("example");
        Assert.HasCount(1, found);
        Assert.AreEqual("example.org", found[0].Title);
        Assert.IsFalse(lib.IsBookmarked("https://example.org/"));
        Assert.IsEmpty(lib.LoadSession());

        var closed = new ClosedTabs();
        closed.Add(new SavedTab("https://example.org/", "x", null, null));
        closed.Clear();
        Assert.IsNull(closed.TakeLatest());
    }
}
