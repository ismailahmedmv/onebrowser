using OneBrowser.Core.Browsing;

namespace OneBrowser.Core.Blocking;

/// <summary>
/// The ad and tracker rules (EasyList and EasyPrivacy, converted by
/// tools/build_blocklists.py). Loaded once on a background thread; until
/// then everything is let through. Matching is safe from any thread.
/// </summary>
public sealed class Blocker
{
    public const string FiltersFile = "filters.txt";
    public const string CosmeticFile = "cosmetic.txt";
    public const string DomainsFile = "blocklist-domains.txt";

    private volatile FilterEngine? _engine;
    private volatile CosmeticFilter? _cosmetic;

    /// <summary>Domains on the list, for Settings. 0 while loading.</summary>
    public int DomainCount => _engine?.DomainCount ?? 0;

    /// <summary>Domains, patterns and hiding rules, for Settings.</summary>
    public int RuleCount => (_engine?.DomainCount ?? 0) + (_engine?.RuleCount ?? 0) + (_cosmetic?.SelectorCount ?? 0);

    public bool IsLoaded => _engine != null;

    /// <summary>
    /// Loads the lists. The newer lists in <paramref name="updatedFolder"/>
    /// (fetched after install) are used when their filter file loads; if it's
    /// missing, empty or unreadable, the bundled set in
    /// <paramref name="bundledFolder"/> is used whole instead.
    /// </summary>
    public void Load(string bundledFolder, string? updatedFolder = null)
    {
        if (updatedFolder != null && TryLoad(updatedFolder, bundledFolder)) return;
        TryLoad(bundledFolder, null);
    }

    private bool TryLoad(string folder, string? cosmeticFallback)
    {
        string? Existing(string dir, string name)
        {
            var path = Path.Combine(dir, name);
            return File.Exists(path) && new FileInfo(path).Length > 0 ? path : null;
        }
        try
        {
            var engine = new FilterEngine();
            var filters = Existing(folder, FiltersFile) ?? Existing(folder, DomainsFile);
            if (filters == null) return false;
            engine.Load(File.ReadLines(filters));
            if (engine.DomainCount + engine.RuleCount == 0) return false;
            var cosmetic = new CosmeticFilter();
            var cosmeticPath = Existing(folder, CosmeticFile) ?? (cosmeticFallback == null ? null : Existing(cosmeticFallback, CosmeticFile));
            if (cosmeticPath != null) cosmetic.Load(File.ReadLines(cosmeticPath));
            LoadFrom(engine, cosmetic);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or FormatException or ArgumentException)
        {
            return false;
        }
    }

    /// <summary>For tests and for lists already in memory.</summary>
    public void LoadFrom(FilterEngine engine, CosmeticFilter cosmetic)
    {
        _cosmetic = cosmetic;
        _engine = engine;
    }

    public bool IsListed(string host) => _engine?.IsListed(host) ?? false;

    /// <summary>Whether to block a request that the page on <paramref name="pageHost"/> makes.</summary>
    public bool ShouldBlock(string url, string host, int type, string? pageUrl, string pageHost)
    {
        var engine = _engine;
        if (engine == null) return false;
        return engine.ShouldBlock(url, host, pageUrl, pageHost, type, Site.Base(host) != Site.Base(pageHost));
    }

    /// <summary>Whether a new window that <paramref name="openerHost"/>'s page opens to <paramref name="url"/> is an ad.</summary>
    public bool ShouldBlockPopup(string url, string host, string? openerUrl, string openerHost)
    {
        var engine = _engine;
        if (engine == null) return false;
        return engine.ShouldBlockPopup(url, host, openerUrl, openerHost, Site.Base(host) != Site.Base(openerHost));
    }

    /// <summary>Style sheet that hides ad boxes on this page, or "" for none.</summary>
    public string StyleSheet(string pageUrl, string pageHost)
    {
        var engine = _engine;
        var cosmetic = _cosmetic;
        if (engine == null || cosmetic == null) return "";
        return cosmetic.StyleSheetFor(pageHost, engine.HidingExceptions(pageUrl, pageHost));
    }
}
