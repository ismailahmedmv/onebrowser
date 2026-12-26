using System.Text.RegularExpressions;

namespace OneBrowser.Core.Settings;

/// <summary>
/// Removes anything personal from the text of a crash report before it is
/// sent: web addresses, host names, IP addresses, email addresses and account
/// names. The same rules and test cases are in the iPhone/Mac
/// (CrashReporting.swift) and Android (CrashReporting.kt) apps.
/// </summary>
public static class CrashScrubber
{
    // Code files and libraries look like host names ("TabStore.swift");
    // these endings are kept so stack-related text stays readable.
    private static readonly HashSet<string> CodeEndings = new(StringComparer.OrdinalIgnoreCase)
    {
        "swift", "m", "mm", "h", "c", "cc", "cpp", "go", "kt", "java", "cs",
        "js", "json", "plist", "xml", "framework", "dylib", "so", "dll", "exe", "app", "xcframework",
    };

    private static readonly (Regex Regex, string Replacement)[] Rules =
    [
        // Any address with a scheme: web pages, proxies, servers.
        (new Regex(@"[a-zA-Z][a-zA-Z0-9+.-]*://\S+"), "[url]"),
        (new Regex(@"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"), "[email]"),
        (new Regex(@"\b(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?\b"), "[ip]"),
        (new Regex(@"\b(?:[0-9A-Fa-f]{1,4}:){3,7}[0-9A-Fa-f]{1,4}\b"), "[ip]"),
        (new Regex(@"\b[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*::(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4})*)?\b"), "[ip]"),
        // Home folders carry the user's account name.
        (new Regex(@"/Users/[^/\s]+"), "/Users/[user]"),
        (new Regex(@"(?i)[A-Z]:\\Users\\[^\\\s]+"), @"C:\Users\[user]"),
    ];

    private static readonly Regex Host = new(@"\b(?:[A-Za-z0-9-]+\.)+([a-z]{2,})(?::\d+)?\b");

    public static string Scrub(string text)
    {
        var result = text;
        foreach (var (regex, replacement) in Rules)
        {
            result = regex.Replace(result, _ => replacement);
        }
        return Host.Replace(result, m => CodeEndings.Contains(m.Groups[1].Value) ? m.Value : "[host]");
    }
}
