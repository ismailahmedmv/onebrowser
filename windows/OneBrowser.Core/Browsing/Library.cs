using System.Text.Json;
using System.Text.Json.Serialization;
using OneBrowser.Core.Settings;

namespace OneBrowser.Core.Browsing;

public sealed record Bookmark(string Url, string Title, DateTimeOffset Added);

public sealed record Visit(string Url, string Title, DateTimeOffset At);

/// <summary>A normal tab to bring back: after a restart, or when reopening a closed tab.</summary>
/// <param name="RuleId">The profile a site rule had put it on (AppNetwork.RuleAfter).</param>
public sealed record SavedTab(string Url, string Title, string? CountryId, string? GroupId, string? RuleId = null);

/// <summary>
/// Bookmarks, history and the last session's tabs, kept in the app's own
/// data folder on this PC only: nothing is synced or sent anywhere. Private
/// tabs never reach it (the window doesn't hand them over).
///
/// History is a file of one visit per line, so a visit is a small append
/// rather than a rewrite; it is tidied (merged, trimmed to the newest
/// <see cref="MaxVisits"/> and <see cref="KeepDays"/> days) when loaded.
/// </summary>
public sealed class BrowsingLibrary
{
    public const int MaxVisits = 5000;
    public const int KeepDays = 90;
    public const int MaxBookmarks = 2000;
    /// <summary>Visits to the same address this close together are one entry.</summary>
    public static readonly TimeSpan Merge = TimeSpan.FromMinutes(30);

    private readonly object _lock = new();
    private readonly string _bookmarksPath, _historyPath, _sessionPath;
    private readonly List<Bookmark> _bookmarks;
    private readonly List<Visit> _history; // oldest first

    public BrowsingLibrary(string folder)
    {
        Directory.CreateDirectory(folder);
        _bookmarksPath = Path.Combine(folder, "bookmarks.json");
        _historyPath = Path.Combine(folder, "history.jsonl");
        _sessionPath = Path.Combine(folder, "session.json");
        _bookmarks = (Read(_bookmarksPath, LibraryJson.Default.ListBookmark) ?? [])
            .Where(b => b != null && !string.IsNullOrEmpty(b.Url))
            .Select(b => b.Title == null ? b with { Title = Tidy("", b.Url) } : b)
            .ToList();
        _history = LoadHistory(DateTimeOffset.UtcNow);
    }

    public event Action? Changed;

    // Bookmarks

    public IReadOnlyList<Bookmark> Bookmarks { get { lock (_lock) return [.. _bookmarks]; } }

    public bool IsBookmarked(string url) { lock (_lock) return _bookmarks.Any(b => b.Url == url); }

    /// <summary>Adds the page, or removes it if it was already there. True if it's now bookmarked.</summary>
    public bool ToggleBookmark(string url, string title)
    {
        if (!IsWebAddress(url)) return false;
        bool added;
        lock (_lock)
        {
            added = _bookmarks.RemoveAll(b => b.Url == url) == 0;
            if (added)
            {
                _bookmarks.Insert(0, new Bookmark(url, Tidy(title, url), DateTimeOffset.UtcNow));
                if (_bookmarks.Count > MaxBookmarks) _bookmarks.RemoveRange(MaxBookmarks, _bookmarks.Count - MaxBookmarks);
            }
            AtomicFile.Write(_bookmarksPath, JsonSerializer.Serialize(_bookmarks, LibraryJson.Default.ListBookmark));
        }
        Changed?.Invoke();
        return added;
    }

    // History

    /// <summary>Newest first; with a query, only visits whose title or address contain it.</summary>
    public IReadOnlyList<Visit> History(string? query = null, int max = 500)
    {
        lock (_lock)
        {
            IEnumerable<Visit> list = Enumerable.Reverse(_history);
            if (!string.IsNullOrWhiteSpace(query))
            {
                var q = query.Trim();
                list = list.Where(v => v.Title.Contains(q, StringComparison.OrdinalIgnoreCase) || v.Url.Contains(q, StringComparison.OrdinalIgnoreCase));
            }
            return list.Take(max).ToList();
        }
    }

    /// <summary>Records a visit (or a better title for the last one).</summary>
    public void AddVisit(string url, string title, DateTimeOffset? at = null)
    {
        if (!IsWebAddress(url)) return;
        var visit = new Visit(url, Tidy(title, url), at ?? DateTimeOffset.UtcNow);
        lock (_lock)
        {
            if (_history.Count > 0 && _history[^1].Url == url && visit.At - _history[^1].At < Merge)
            {
                if (_history[^1].Title == visit.Title) return;
                _history[^1] = _history[^1] with { Title = visit.Title };
            }
            else
            {
                _history.Add(visit);
            }
            try { File.AppendAllText(_historyPath, JsonSerializer.Serialize(visit, LibraryJson.Default.Visit) + "\n"); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        Changed?.Invoke();
    }

    public void ClearHistory()
    {
        lock (_lock)
        {
            _history.Clear();
            try { File.Delete(_historyPath); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        Changed?.Invoke();
    }

    private List<Visit> LoadHistory(DateTimeOffset now)
    {
        var list = new List<Visit>();
        string[] lines;
        try { lines = File.Exists(_historyPath) ? File.ReadAllLines(_historyPath) : []; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return list; }
        foreach (var line in lines)
        {
            Visit? v;
            try { v = JsonSerializer.Deserialize(line, LibraryJson.Default.Visit); }
            catch (JsonException) { continue; }
            // A damaged line can lack its address or title.
            if (v == null || string.IsNullOrEmpty(v.Url) || now - v.At > TimeSpan.FromDays(KeepDays)) continue;
            if (v.Title == null) v = v with { Title = Tidy("", v.Url) };
            if (list.Count > 0 && list[^1].Url == v.Url && v.At - list[^1].At < Merge) list[^1] = list[^1] with { Title = v.Title };
            else list.Add(v);
        }
        if (list.Count > MaxVisits) list.RemoveRange(0, list.Count - MaxVisits);
        // Rewritten tidy, so the file doesn't grow without end.
        if (list.Count != lines.Length)
        {
            try { AtomicFile.Write(_historyPath, string.Concat(list.Select(v => JsonSerializer.Serialize(v, LibraryJson.Default.Visit) + "\n"))); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        return list;
    }

    // Session

    public void SaveSession(IEnumerable<SavedTab> tabs)
    {
        var list = tabs.Where(t => IsWebAddress(t.Url)).ToList();
        lock (_lock)
        {
            try
            {
                if (list.Count == 0) File.Delete(_sessionPath);
                else AtomicFile.Write(_sessionPath, JsonSerializer.Serialize(list, LibraryJson.Default.ListSavedTab));
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }

    public IReadOnlyList<SavedTab> LoadSession()
    {
        lock (_lock)
            return (Read(_sessionPath, LibraryJson.Default.ListSavedTab) ?? [])
                .Where(t => t != null && IsWebAddress(t.Url ?? ""))
                .Select(t => t.Title == null ? t with { Title = Tidy("", t.Url) } : t)
                .ToList();
    }

    public void ClearSession() => SaveSession([]);

    // Helpers

    public static bool IsWebAddress(string url) =>
        Uri.TryCreate(url, UriKind.Absolute, out var u) && u.Scheme is "http" or "https";

    private static string Tidy(string title, string url) =>
        string.IsNullOrWhiteSpace(title) ? (Site.HostOf(url) ?? url) : title.Trim();

    private static T? Read<T>(string path, System.Text.Json.Serialization.Metadata.JsonTypeInfo<T> type) where T : class
    {
        try { return File.Exists(path) ? JsonSerializer.Deserialize(File.ReadAllText(path), type) : null; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return null; }
    }
}

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase)]
[JsonSerializable(typeof(List<Bookmark>))]
[JsonSerializable(typeof(Visit))]
[JsonSerializable(typeof(List<SavedTab>))]
internal partial class LibraryJson : JsonSerializerContext;

/// <summary>Tabs closed this run, newest first, for Reopen closed tab (Ctrl+Shift+T). Kept in memory only.</summary>
public sealed class ClosedTabs
{
    public const int Max = 25;
    private readonly List<SavedTab> _list = [];

    public IReadOnlyList<SavedTab> Items => _list;

    public void Add(SavedTab tab)
    {
        if (!BrowsingLibrary.IsWebAddress(tab.Url)) return;
        _list.Insert(0, tab);
        if (_list.Count > Max) _list.RemoveAt(_list.Count - 1);
    }

    public SavedTab? TakeLatest()
    {
        if (_list.Count == 0) return null;
        var tab = _list[0];
        _list.RemoveAt(0);
        return tab;
    }

    public bool Remove(SavedTab tab) => _list.Remove(tab);

    public void Clear() => _list.Clear();
}
