using OneBrowser.Core.Settings;

namespace OneBrowser.Core.Tests;

/// <summary>
/// The same cases as the iPhone/Mac (CrashScrubberTests.swift) and Android
/// (CrashScrubberTest.kt) tests, so all apps remove the same things.
/// </summary>
[TestClass]
public sealed class CrashScrubberTests
{
    [TestMethod]
    [DataRow("Failed to load https://bank.example.com/login?u=me", "Failed to load [url]")]
    [DataRow("proxy socks5://user:pw@1.2.3.4:1080 down", "proxy [url] down")]
    [DataRow("connect to 203.0.113.9:443 refused", "connect to [ip] refused")]
    [DataRow("host mail.example.org unreachable", "host [host] unreachable")]
    [DataRow("dial vpn.example.net:8443 failed", "dial [host] failed")]
    [DataRow("contact someone@example.com", "contact [email]")]
    [DataRow("v6 2001:db8::1 and fe80::1", "v6 [ip] and [ip]")]
    [DataRow("/Users/sam/Library/x", "/Users/[user]/Library/x")]
    [DataRow(@"C:\Users\Sam\AppData", @"C:\Users\[user]\AppData")]
    public void RemovesPersonalDetails(string input, string expected) =>
        Assert.AreEqual(expected, CrashScrubber.Scrub(input));

    [TestMethod]
    [DataRow("Fatal error in TabStore.swift:42 at 12:30:45")]
    [DataRow("Index 3 out of range in version 0.2.0")]
    public void KeepsCodeDetails(string text) => Assert.AreEqual(text, CrashScrubber.Scrub(text));
}
