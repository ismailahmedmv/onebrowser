#if targetEnvironment(macCatalyst)
import XCTest
final class DiagTests: XCTestCase {
    let app = XCUIApplication()
    func note(_ n: String, _ s: String) { let a = XCTAttachment(string: s); a.name = "diag-" + n; a.lifetime = .keepAlways; add(a) }
    func pic(_ n: String) { let a = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); a.name = "pic-" + n; a.lifetime = .keepAlways; add(a) }
    func start(_ extra: [String]) {
        continueAfterFailure = true
        app.launchArguments = ["-resetForUITests", "-ApplePersistenceIgnoreState", "YES"] + extra
        app.launch(); _ = app.buttons["More"].waitForExistence(timeout: 20)
    }
    var closes: Int { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Close '")).count }
    var address: String { "\(app.textFields.allElementsBoundByIndex.map { "\($0.value ?? "nil")" })" }
    func tabs(_ name: String, _ extra: [String]) {
        start(extra)
        app.typeText("example.com\n"); sleep(4)
        var out = "start tabs \(closes) \(address)\n"
        app.buttons["New Tab"].firstMatch.click(); sleep(1)
        out += "after + : tabs \(closes) \(address)\n"
        let one = app.buttons["Example Domain"].firstMatch
        out += "tab1 \(one.frame) hittable \(one.isHittable) window \(app.windows.firstMatch.frame)\n"
        one.click(); sleep(1); out += "after click tab1: \(address)\n"
        one.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.8)).click(); sleep(1); out += "after click tab1 low left: \(address)\n"
        let two = app.buttons["Start Page"].firstMatch
        if two.exists { two.click(); sleep(1); out += "after click tab2: \(address)\n" }
        app.buttons["Close Example Domain"].firstMatch.click(); sleep(1); out += "after closing tab1: tabs \(closes) \(address)\n"
        let w = app.windows.firstMatch
        let from = w.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 760, dy: 18))
        let before = w.frame
        from.click(forDuration: 0.3, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 60))); sleep(1)
        out += "drag strip: \(before) -> \(w.frame)\n"
        note("tabs-" + name, out); pic("tabs-" + name)
    }
    func menus(_ name: String, _ extra: [String]) {
        start(extra)
        var out = ""
        for bar in ["File", "Edit", "View", "History", "Tab", "Window"] {
            let m = app.menuBars.menuBarItems[bar]
            out += "\(bar): " + m.menuItems.allElementsBoundByIndex.map { "\($0.title)\($0.isEnabled ? "" : "(off)")" }.joined(separator: " | ") + "\n"
        }
        app.typeKey("t", modifierFlags: .command); sleep(1); out += "cmd-t tabs \(closes)\n"
        app.typeKey("t", modifierFlags: [.command, .option]); sleep(1); out += "opt-cmd-t tabs \(closes)\n"
        app.typeKey("w", modifierFlags: .command); sleep(1); out += "cmd-w tabs \(closes) windows \(app.windows.count)\n"
        note("menus-" + name, out)
    }
    func testA() { tabs("toolbar-plain", []) }
    func testB() { tabs("toolbar-custom", ["-custom"]) }
    func testC() { tabs("none-plain", ["-notoolbar"]) }
    func testD() { tabs("none-custom", ["-notoolbar", "-custom"]) }
    func testE() { tabs("toolbar-borderless", ["-borderless"]) }
    func testF() { menus("0", []) }
    func testG() { menus("1", ["-menu1"]) }
    func testH() {
        start([])
        for _ in 0..<12 { app.buttons["New Tab"].firstMatch.click() }
        sleep(1); pic("many")
        app.buttons["More"].firstMatch.click(); sleep(1)
        let s = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); s.name = "pic-more-menu"; s.lifetime = .keepAlways; add(s)
    }
}
#endif
