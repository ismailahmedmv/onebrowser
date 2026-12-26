using System.Text;

namespace OneBrowser.Core.Blocking;

/// <summary>
/// Element hiding: the ##selector rules from EasyList, converted by
/// tools/build_blocklists.py into cosmetic.txt. Builds the style sheet that
/// hides ad boxes on a page. A port of CosmeticFilter.kt.
/// </summary>
public sealed class CosmeticFilter
{
    private const int PerRule = 200;
    private readonly List<string> _generic = [];
    private readonly Dictionary<string, List<string>> _specific = new(StringComparer.Ordinal);
    /// <summary>Site to generic selectors that must not apply there.</summary>
    private readonly Dictionary<string, HashSet<string>> _genericExceptions = new(StringComparer.Ordinal);
    private volatile string _genericCss = "";

    public int SelectorCount => _generic.Count + _specific.Values.Sum(l => l.Count);

    public void Load(IEnumerable<string> lines)
    {
        foreach (var raw in lines)
        {
            var line = raw.TrimEnd('\r');
            if (line.Length == 0 || line[0] == '#') continue;
            var parts = line.Split('\t', 3);
            switch (parts[0])
            {
                case "G":
                    if (parts.Length >= 2) _generic.Add(parts[1]);
                    break;
                case "S":
                    if (parts.Length == 3)
                        foreach (var domain in parts[1].Split(','))
                        {
                            if (!_specific.TryGetValue(domain, out var list)) _specific[domain] = list = new List<string>(2);
                            list.Add(parts[2]);
                        }
                    break;
                case "X":
                    if (parts.Length == 3)
                        foreach (var domain in parts[1].Split(','))
                        {
                            if (!_genericExceptions.TryGetValue(domain, out var set)) _genericExceptions[domain] = set = new HashSet<string>(2);
                            set.Add(parts[2]);
                        }
                    break;
            }
        }
        _genericCss = StyleSheet(_generic);
    }

    /// <summary>The style sheet for a page on <paramref name="host"/>.</summary>
    /// <param name="exceptions"><see cref="FilterEngine.HidingExceptions"/> for the page.</param>
    public string StyleSheetFor(string host, int exceptions = 0)
    {
        if (exceptions == FilterEngine.HideAll) return "";
        var sites = FilterEngine.Suffixes(host.ToLowerInvariant()).ToList();
        var output = new StringBuilder();
        if (exceptions != FilterEngine.HideGeneric)
        {
            var skip = sites.Select(s => _genericExceptions.GetValueOrDefault(s)).OfType<HashSet<string>>().ToList();
            if (skip.Count == 0) output.Append(_genericCss);
            else output.Append(StyleSheet(_generic.Where(sel => skip.All(set => !set.Contains(sel))).ToList()));
        }
        var own = sites.SelectMany(s => _specific.GetValueOrDefault(s) ?? []).ToList();
        if (own.Count > 0) output.Append(StyleSheet(own));
        return output.ToString();
    }

    /// <summary>
    /// Groups selectors into rules. One selector the browser doesn't
    /// understand voids only its own group, not the whole sheet.
    /// </summary>
    public static string StyleSheet(IReadOnlyList<string> selectors)
    {
        var sb = new StringBuilder();
        for (var start = 0; start < selectors.Count; start += PerRule)
        {
            var end = Math.Min(start + PerRule, selectors.Count);
            for (var i = start; i < end; i++)
            {
                if (i > start) sb.Append(',');
                sb.Append(selectors[i]);
            }
            sb.Append("{display:none!important}\n");
        }
        return sb.ToString();
    }

    /// <summary>
    /// Script that adds the style sheet to the page. The sheet goes in as a
    /// JSON string, so nothing in it can break out of the script.
    /// </summary>
    public static string InjectionScript(string css) =>
        "(function(){if(document.getElementById('ob-hide'))return;" +
        "var s=document.createElement('style');s.id='ob-hide';s.textContent=" + Js.String(css) + ";" +
        "(document.head||document.documentElement).appendChild(s);})();";
}

/// <summary>Writes values into scripts safely.</summary>
public static class Js
{
    /// <summary>A JavaScript string literal that can't end the script or the string early.</summary>
    public static string String(string s)
    {
        var sb = new StringBuilder(s.Length + 2);
        sb.Append('"');
        foreach (var c in s)
        {
            switch (c)
            {
                case '"': sb.Append("\\\""); break;
                case '\\': sb.Append("\\\\"); break;
                case '\n': sb.Append("\\n"); break;
                case '\r': sb.Append("\\r"); break;
                case '<': sb.Append("\\u003c"); break;
                case (char)0x2028: sb.Append("\\u2028"); break;
                case (char)0x2029: sb.Append("\\u2029"); break;
                default:
                    if (c < ' ') sb.Append("\\u").Append(((int)c).ToString("x4"));
                    else sb.Append(c);
                    break;
            }
        }
        sb.Append('"');
        return sb.ToString();
    }
}
