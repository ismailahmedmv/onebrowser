import XCTest
@testable import PrivacyBrowser

/// The same cases are in the Android (CrashScrubberTest.kt) and Windows
/// (CrashScrubberTests.cs) tests, so all apps remove the same things.
final class CrashScrubberTests: XCTestCase {
    func testRemovesPersonalDetails() {
        let cases: [(String, String)] = [
            ("Failed to load https://bank.example.com/login?u=me", "Failed to load [url]"),
            ("proxy socks5://user:pw@1.2.3.4:1080 down", "proxy [url] down"),
            ("connect to 203.0.113.9:443 refused", "connect to [ip] refused"),
            ("host mail.example.org unreachable", "host [host] unreachable"),
            ("dial vpn.example.net:8443 failed", "dial [host] failed"),
            ("contact someone@example.com", "contact [email]"),
            ("v6 2001:db8::1 and fe80::1", "v6 [ip] and [ip]"),
            ("/Users/sam/Library/x", "/Users/[user]/Library/x"),
            (#"C:\Users\Sam\AppData"#, #"C:\Users\[user]\AppData"#),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(CrashScrubber.scrub(input), expected, input)
        }
    }

    /// Sentry's own details about the device: only what the privacy policy lists.
    func testKeepsOnlyListedContext() {
        let kept = CrashScrubber.kept([
            "app": ["app_version": "1.0", "device_app_hash": "abc", "app_start_time": "2026-01-01", "view_names": ["Tab"]],
            "device": ["model": "iPhone17,1", "free_memory": 5, "boot_time": "2026-01-01", "connection_type": "wifi"],
            "culture": ["locale": "en_GB", "timezone": "Europe/London", "display_name": "English"],
            "trace": ["trace_id": "1"],
            "user info": ["path": "x"],
        ])
        XCTAssertEqual(Set(kept.keys), ["app", "device", "culture"])
        XCTAssertEqual(kept["app"].map { Set($0.keys) }, ["app_version"])
        XCTAssertEqual(kept["device"].map { Set($0.keys) }, ["model", "free_memory"])
        XCTAssertEqual(kept["culture"].map { Set($0.keys) }, ["locale", "timezone"])
        XCTAssertTrue(CrashScrubber.kept(nil).isEmpty)
    }

    /// iOS gives the app's folder a different name on every device.
    func testHidesTheInstallFolder() {
        XCTAssertEqual(
            CrashScrubber.hideFolders("/private/var/containers/Bundle/Application/0F3A9C1E-1111-2222-3333-444455556666/PrivacyBrowser.app/PrivacyBrowser"),
            "/private/var/containers/Bundle/Application/[app]/PrivacyBrowser.app/PrivacyBrowser")
        XCTAssertEqual(CrashScrubber.hideFolders("/usr/lib/swift/libswiftCore.dylib"), "/usr/lib/swift/libswiftCore.dylib")
    }

    func testKeepsCodeDetails() {
        for text in [
            "Fatal error in TabStore.swift:42 at 12:30:45",
            "Index 3 out of range in version 0.2.0",
        ] {
            XCTAssertEqual(CrashScrubber.scrub(text), text)
        }
    }
}
