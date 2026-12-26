namespace OneBrowser.Core.Browsing;

/// <summary>Small helpers for hosts and sites. Same rules as the phone apps.</summary>
public static class Site
{
    private static readonly HashSet<string> SecondLevel = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go"];

    /// <summary>Lowercased host without a leading "www.".</summary>
    public static string Normalized(string host)
    {
        var h = host.ToLowerInvariant();
        return h.StartsWith("www.", StringComparison.Ordinal) ? h[4..] : h;
    }

    /// <summary>A rough registrable domain ("news.bbc.co.uk" becomes "bbc.co.uk").</summary>
    public static string Base(string host)
    {
        var labels = host.ToLowerInvariant().Split('.', StringSplitOptions.RemoveEmptyEntries);
        if (labels.Length <= 2) return string.Join('.', labels);
        var n = labels.Length;
        var take = labels[n - 1].Length == 2 && SecondLevel.Contains(labels[n - 2]) ? 3 : 2;
        return string.Join('.', labels[^take..]);
    }

    public static bool IsLocal(string host)
    {
        var h = host.ToLowerInvariant().Trim('[', ']');
        if (h == "localhost" || h.EndsWith(".local", StringComparison.Ordinal) || h.EndsWith(".localhost", StringComparison.Ordinal)) return true;
        if (h == "::1") return true;
        var parts = h.Split('.');
        if (parts.Length != 4) return false;
        var nums = new int[4];
        for (var i = 0; i < 4; i++) if (!int.TryParse(parts[i], out nums[i])) return false;
        return nums[0] == 10 || nums[0] == 127 ||
            (nums[0] == 192 && nums[1] == 168) ||
            (nums[0] == 172 && nums[1] is >= 16 and <= 31);
    }

    /// <summary>The host of an address, or null.</summary>
    public static string? HostOf(string? url) =>
        url != null && Uri.TryCreate(url, UriKind.Absolute, out var u) && u.Host.Length > 0 ? u.Host : null;

    /// <summary>Whether <paramref name="host"/> is <paramref name="site"/> or one of its subdomains.</summary>
    public static bool Matches(string host, string site)
    {
        var h = Normalized(host);
        var s = Normalized(site);
        return h == s || h.EndsWith("." + s, StringComparison.Ordinal);
    }
}

/// <summary>Turns what the user typed into a web address or a search.</summary>
public static class AddressParser
{
    public static string? UrlFor(string input, SearchEngine engine)
    {
        var text = input.Trim();
        if (text.Length == 0) return null;
        if (Uri.TryCreate(text, UriKind.Absolute, out var uri) &&
            (uri.Scheme == "http" || uri.Scheme == "https") && uri.Host.Length > 0)
            return text;
        if (!text.Contains(' ') && LooksLikeHost(text)) return "https://" + text;
        return engine.SearchUrl(text);
    }

    public static bool LooksLikeHost(string text)
    {
        var host = text.Split('/')[0].Split(':')[0];
        if (host.Equals("localhost", StringComparison.OrdinalIgnoreCase)) return true;
        var labels = host.Split('.');
        if (labels.Length == 4 && labels.All(l => int.TryParse(l, out _))) return true;
        if (labels.Length < 2 || labels.Any(l => l.Length == 0)) return false;
        var tld = labels[^1];
        return tld.Length >= 2 && tld.All(char.IsLetter);
    }
}

/// <summary>Removes tracking parameters such as utm_source and fbclid from links.</summary>
public static class LinkCleaner
{
    private static readonly HashSet<string> Names =
    [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid",
        "twclid", "ttclid", "li_fat_id", "igshid", "mc_cid", "mc_eid", "_hsenc", "_hsmi",
        "mkt_tok", "vero_id", "vero_conv", "oly_anon_id", "oly_enc_id", "wickedid",
        "rb_clickid", "s_cid", "_openstat", "srsltid",
    ];

    public static bool IsTracking(string name)
    {
        var lower = name.ToLowerInvariant();
        return Names.Contains(lower) || lower.StartsWith("utm_", StringComparison.Ordinal);
    }

    /// <summary>The cleaned address, or null when there was nothing to remove.</summary>
    public static string? Clean(string url)
    {
        var q = url.IndexOf('?');
        if (q < 0) return null;
        var hash = url.IndexOf('#', q);
        var query = hash < 0 ? url[(q + 1)..] : url[(q + 1)..hash];
        if (query.Length == 0) return null;
        var parts = query.Split('&');
        var kept = parts.Where(part =>
        {
            var name = part.Split('=', 2)[0];
            try { name = Uri.UnescapeDataString(name.Replace('+', ' ')); } catch (UriFormatException) { }
            return !IsTracking(name);
        }).ToList();
        if (kept.Count == parts.Length) return null;
        var front = url[..q];
        var fragment = hash < 0 ? "" : url[hash..];
        return kept.Count == 0 ? front + fragment : front + "?" + string.Join('&', kept) + fragment;
    }
}

/// <summary>The search engines on offer. DuckDuckGo is the default, as on the phones.</summary>
public sealed record SearchEngine(string Key, string DisplayName, string Base)
{
    public static readonly SearchEngine Google = new("google", "Google", "https://www.google.com/search");
    public static readonly SearchEngine DuckDuckGo = new("duckduckgo", "DuckDuckGo", "https://duckduckgo.com/");
    public static readonly SearchEngine Startpage = new("startpage", "Startpage", "https://www.startpage.com/sp/search");
    public static readonly SearchEngine Brave = new("brave", "Brave Search", "https://search.brave.com/search");
    public static readonly SearchEngine Ecosia = new("ecosia", "Ecosia", "https://www.ecosia.org/search");

    public static IReadOnlyList<SearchEngine> All { get; } = [DuckDuckGo, Startpage, Brave, Ecosia, Google];

    public static SearchEngine FromKey(string? key) => All.FirstOrDefault(e => e.Key == key) ?? DuckDuckGo;

    public string SearchUrl(string query) => Base + "?q=" + Uri.EscapeDataString(query);
}
