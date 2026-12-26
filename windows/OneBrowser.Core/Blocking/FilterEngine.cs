using System.Text;
using System.Text.RegularExpressions;

namespace OneBrowser.Core.Blocking;

/// <summary>Request kinds, as bits. The values match tools/build_blocklists.py and the Android app.</summary>
public static class RequestType
{
    public const int Script = 1 << 0;
    public const int Image = 1 << 1;
    public const int Stylesheet = 1 << 2;
    public const int Font = 1 << 3;
    public const int Media = 1 << 4;
    public const int Subdocument = 1 << 5;
    public const int Xhr = 1 << 6;
    public const int WebSocket = 1 << 7;
    public const int Ping = 1 << 8;
    public const int Object = 1 << 9;
    public const int Other = 1 << 10;
    public const int Popup = 1 << 11;
    public const int Document = 1 << 12;

    /// <summary>What a request could be when nothing says.</summary>
    public const int Unknown = Script | Xhr | Other | Ping | Object;
}

/// <summary>
/// Matches requests against EasyList-style network rules, converted by
/// tools/build_blocklists.py into filters.txt (the same file the Android app
/// uses). A line-for-line port of FilterEngine.kt. Safe to read from many
/// threads once <see cref="Load"/> returns.
/// </summary>
public sealed class FilterEngine
{
    public const int HideGeneric = 1;
    public const int HideAll = 2;
    private const int PageDocument = 3;
    private const int PageElemhide = 1;
    private const int PageGenerichide = 2;
    private static readonly HashSet<string> Common = ["http", "https", "www", "com", "js", "net", "org"];

    private readonly HashSet<string> _anyParty = new(StringComparer.Ordinal);
    private readonly HashSet<string> _thirdParty = new(StringComparer.Ordinal);
    private readonly RuleIndex _blocks = new();
    private readonly RuleIndex _allows = new();
    private readonly RuleIndex _importants = new();
    private readonly List<Rule> _pageAllows = [];

    /// <summary>Domains on the list, for Settings.</summary>
    public int DomainCount => _anyParty.Count + _thirdParty.Count;
    public int RuleCount { get; private set; }

    /// <summary>
    /// Reads filters.txt lines. A bare domain on a line (the older
    /// blocklist-domains.txt) counts as a "D" line.
    /// </summary>
    public void Load(IEnumerable<string> lines)
    {
        foreach (var raw in lines)
        {
            var line = raw.TrimEnd('\r');
            if (line.Length == 0 || line[0] == '#') continue;
            if (!line.Contains('\t'))
            {
                var domain = line.Trim().ToLowerInvariant();
                if (domain.Length > 0 && domain.Contains('.')) _anyParty.Add(domain);
                continue;
            }
            var parts = line.Split('\t');
            switch (parts[0])
            {
                case "D": _anyParty.Add(parts[1]); break;
                case "T": _thirdParty.Add(parts[1]); break;
                case "B" or "A" or "I":
                    if (parts.Length < 6) continue;
                    var rule = Rule.Parse(parts);
                    if (rule == null) continue;
                    RuleCount++;
                    if (rule.PageOptions != 0 || (rule.Allow && (rule.Types & RequestType.Document) != 0)) _pageAllows.Add(rule);
                    else if (rule.Allow) _allows.Add(rule);
                    else if (rule.Important) _importants.Add(rule);
                    else _blocks.Add(rule);
                    break;
            }
        }
    }

    /// <summary>True when the host or one of its parent domains is on the domain list.</summary>
    public bool IsListed(string host)
    {
        foreach (var s in Suffixes(host.ToLowerInvariant()))
            if (_anyParty.Contains(s) || _thirdParty.Contains(s)) return true;
        return false;
    }

    /// <summary>Decides whether to block a request.</summary>
    /// <param name="pageHost">the host of the page (top frame) making the request</param>
    /// <param name="thirdParty">whether the request goes to another site than the page</param>
    public bool ShouldBlock(string url, string host, string? pageUrl, string? pageHost, int type, bool thirdParty)
    {
        var lowerUrl = url.ToLowerInvariant();
        var lowerHost = host.ToLowerInvariant();
        var page = pageHost?.ToLowerInvariant();
        var request = new Request(url, lowerUrl, page, type, thirdParty);
        if (_importants.Matches(request)) return true;
        if (pageUrl != null && PageAllowed(pageUrl, page, PageDocument)) return false;
        var listed = false;
        if (type != RequestType.Document)
        {
            foreach (var d in Suffixes(lowerHost))
            {
                if (_anyParty.Contains(d) || (thirdParty && _thirdParty.Contains(d))) { listed = true; break; }
            }
        }
        if (!listed && !_blocks.Matches(request)) return false;
        return !_allows.Matches(request);
    }

    /// <summary>Whether a window a page opens should be stopped.</summary>
    public bool ShouldBlockPopup(string url, string host, string? openerUrl, string? openerHost, bool thirdParty)
    {
        if (thirdParty && IsListed(host))
        {
            var request = new Request(url, url.ToLowerInvariant(), openerHost?.ToLowerInvariant(), RequestType.Popup, true);
            return !_allows.Matches(request);
        }
        return ShouldBlock(url, host, openerUrl, openerHost, RequestType.Popup, thirdParty);
    }

    /// <summary>0 when element hiding applies, <see cref="HideGeneric"/> or <see cref="HideAll"/> when an exception turns it off.</summary>
    public int HidingExceptions(string pageUrl, string? pageHost)
    {
        var page = pageHost?.ToLowerInvariant();
        if (PageAllowed(pageUrl, page, PageElemhide) || PageAllowed(pageUrl, page, PageDocument)) return HideAll;
        if (PageAllowed(pageUrl, page, PageGenerichide)) return HideGeneric;
        return 0;
    }

    private bool PageAllowed(string pageUrl, string? pageHost, int kind)
    {
        if (_pageAllows.Count == 0) return false;
        var request = new Request(pageUrl, pageUrl.ToLowerInvariant(), pageHost, RequestType.Document, false);
        foreach (var rule in _pageAllows)
        {
            var ruleKind = rule.PageOptions != 0 ? rule.PageOptions : PageDocument;
            if (ruleKind == kind && rule.Matches(request, ignoreType: true)) return true;
        }
        return false;
    }

    internal sealed class Request(string url, string lowerUrl, string? pageHost, int type, bool thirdParty)
    {
        private List<string>? _tokens;
        public string Url { get; } = url;
        public string LowerUrl { get; } = lowerUrl;
        public string? PageHost { get; } = pageHost;
        public int Type { get; } = type;
        public bool ThirdParty { get; } = thirdParty;
        public List<string> Tokens => _tokens ??= Tokenize(LowerUrl);
    }

    internal sealed class Rule
    {
        public bool Allow { get; init; }
        public bool Important { get; init; }
        public int Types { get; init; }
        public int Party { get; init; }
        public string[] Include { get; init; } = [];
        public string[] Exclude { get; init; } = [];
        public bool MatchCase { get; init; }
        public int PageOptions { get; init; }
        public string Pattern { get; init; } = "";
        private Regex? _regex;
        private Regex Regex => _regex ??= ToRegex(Pattern);

        public bool Matches(Request request, bool ignoreType = false)
        {
            if (!ignoreType && (Types & request.Type) == 0) return false;
            if (Party == 1 && !request.ThirdParty) return false;
            if (Party == 2 && request.ThirdParty) return false;
            if (Include.Length > 0 || Exclude.Length > 0)
            {
                var page = request.PageHost;
                if (page == null) return Include.Length == 0;
                foreach (var d in Exclude) if (HostMatches(page, d)) return false;
                if (Include.Length > 0)
                {
                    var any = false;
                    foreach (var d in Include) if (HostMatches(page, d)) { any = true; break; }
                    if (!any) return false;
                }
            }
            if (Pattern.Length == 0) return true;
            return Regex.IsMatch(MatchCase ? request.Url : request.LowerUrl);
        }

        /// <summary>The most specific word in the pattern, for the index; null if none is safe to use.</summary>
        public string? Token()
        {
            string? best = null;
            var p = Pattern.ToLowerInvariant();
            var i = 0;
            while (i < p.Length)
            {
                if (!IsTokenChar(p[i])) { i++; continue; }
                var start = i;
                while (i < p.Length && IsTokenChar(p[i])) i++;
                char? before = start == 0 ? null : p[start - 1];
                char? after = i == p.Length ? null : p[i];
                var anchoredStart = (start == 2 && p.StartsWith("||", StringComparison.Ordinal)) ||
                    (start == 1 && p.StartsWith('|') && !p.StartsWith("||", StringComparison.Ordinal));
                var boundedBefore = anchoredStart || (before != null && before != '*' && before != '|');
                var boundedAfter = after != null && after != '*';
                if (!boundedBefore || !boundedAfter || i - start < 2) continue;
                var word = p[start..i];
                if (Common.Contains(word)) continue;
                if (best == null || word.Length > best.Length) best = word;
            }
            return best;
        }

        public static Rule? Parse(string[] parts)
        {
            if (!int.TryParse(parts[1], out var types)) return null;
            if (!int.TryParse(parts[2], out var party)) return null;
            var include = new List<string>();
            var exclude = new List<string>();
            if (parts[3].Length > 0)
            {
                foreach (var d in parts[3].Split(','))
                {
                    if (d.StartsWith('~')) exclude.Add(d[1..]); else include.Add(d);
                }
            }
            var flags = parts[4];
            var pageOptions = flags.Contains('e') ? PageElemhide : flags.Contains('g') ? PageGenerichide : 0;
            return new Rule
            {
                Allow = parts[0] == "A",
                Important = parts[0] == "I",
                Types = types,
                Party = party,
                Include = [.. include],
                Exclude = [.. exclude],
                MatchCase = flags.Contains('c'),
                PageOptions = pageOptions,
                Pattern = string.Join('\t', parts, 5, parts.Length - 5),
            };
        }
    }

    /// <summary>Rules grouped by a word their address must contain, so few are tried per request.</summary>
    internal sealed class RuleIndex
    {
        private readonly Dictionary<string, List<Rule>> _byToken = new(StringComparer.Ordinal);
        private readonly List<Rule> _untokened = [];

        public void Add(Rule rule)
        {
            var token = rule.Token();
            if (token == null) { _untokened.Add(rule); return; }
            if (!_byToken.TryGetValue(token, out var list)) _byToken[token] = list = new List<Rule>(2);
            list.Add(rule);
        }

        public bool Matches(Request request)
        {
            if (_byToken.Count > 0)
            {
                foreach (var token in request.Tokens)
                {
                    if (!_byToken.TryGetValue(token, out var rules)) continue;
                    foreach (var rule in rules) if (rule.Matches(request)) return true;
                }
            }
            foreach (var rule in _untokened) if (rule.Matches(request)) return true;
            return false;
        }
    }

    internal static bool IsTokenChar(char c) => c is >= 'a' and <= 'z' or >= '0' and <= '9' or '%';

    internal static List<string> Tokenize(string url)
    {
        var output = new List<string>(16);
        var i = 0;
        while (i < url.Length)
        {
            if (!IsTokenChar(url[i])) { i++; continue; }
            var start = i;
            while (i < url.Length && IsTokenChar(url[i])) i++;
            if (i - start >= 2) output.Add(url[start..i]);
        }
        return output;
    }

    /// <summary>example.com matches example.com and its subdomains.</summary>
    internal static bool HostMatches(string host, string domain) =>
        host == domain || (host.Length > domain.Length && host.EndsWith(domain, StringComparison.Ordinal) && host[host.Length - domain.Length - 1] == '.');

    /// <summary>a.b.example.com, b.example.com, example.com (never the bare top-level domain).</summary>
    public static IEnumerable<string> Suffixes(string host)
    {
        var candidate = host;
        while (true)
        {
            yield return candidate;
            var dot = candidate.IndexOf('.');
            if (dot < 0) yield break;
            candidate = candidate[(dot + 1)..];
            if (!candidate.Contains('.')) yield break;
        }
    }

    /// <summary>Converts an Adblock Plus pattern to a regular expression.</summary>
    internal static Regex ToRegex(string pattern)
    {
        var sb = new StringBuilder();
        var p = pattern;
        if (p.StartsWith("||", StringComparison.Ordinal))
        {
            sb.Append("^[a-z][a-z0-9+.-]*://+([^/?#]*\\.)?");
            p = p[2..];
        }
        else if (p.StartsWith('|'))
        {
            sb.Append('^');
            p = p[1..];
        }
        var end = "";
        if (p.EndsWith('|'))
        {
            end = "$";
            p = p[..^1];
        }
        foreach (var c in p)
        {
            switch (c)
            {
                case '*': sb.Append(".*"); break;
                case '^': sb.Append("(?:[^a-zA-Z0-9_.%-]|$)"); break;
                case '\\' or '.' or '+' or '?' or '(' or ')' or '[' or ']' or '{' or '}' or '$' or '|' or '/':
                    sb.Append('\\').Append(c); break;
                default: sb.Append(c); break;
            }
        }
        sb.Append(end);
        // Patterns that ignore case are stored in lower case and run on the lower-case address.
        return new Regex(sb.ToString(), RegexOptions.CultureInvariant);
    }
}
