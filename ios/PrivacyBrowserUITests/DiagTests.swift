#if targetEnvironment(macCatalyst)
import XCTest
final class DiagTests: XCTestCase {
    let app = XCUIApplication()
    func note(_ n: String, _ s: String) { let a = XCTAttachment(string: s); a.name = "diag-" + n; a.lifetime = .keepAlways; add(a) }
    func pic(_ n: String) { let a = XCTAttachment(screenshot: app.windows.firstMatch.screenshot()); a.name = "pic-" + n; a.lifetime = .keepAlways; add(a) }
    var fieldValue: String { "\(app.textFields.allElementsBoundByIndex.map { "\($0.placeholderValue ?? "-")=\($0.value ?? "nil") focus=\($0.debugDescription.contains("Keyboard Focused"))" })" }
    override func setUp() {
        continueAfterFailure = true
        app.launchArguments = ["-resetForUITests", "-ApplePersistenceIgnoreState", "YES"]
        app.launch(); _ = app.buttons["More"].waitForExistence(timeout: 20)
    }
    func testMenus() {
        note("menubar", app.menuBars.firstMatch.debugDescription)
        app.typeKey("t", modifierFlags: .command); sleep(1)
        note("after-cmd-t", "tabs \(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Close '")).count) windows \(app.windows.count)")
        app.menuBars.menuBarItems["File"].click(); sleep(1)
        note("file-menu", app.menuBars.menuBarItems["File"].debugDescription)
        app.menuBars.menuItems["New Tab"].firstMatch.click(); sleep(1)
        note("after-menu", "tabs \(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Close '")).count)")
        for _ in 0..<12 { app.buttons["New Tab"].firstMatch.click() }
        sleep(1); pic("many")
        app.typeKey("t", modifierFlags: [.command, .option]); sleep(1); pic("private-key")
        app.buttons["New Tab"].firstMatch.rightClick(); sleep(1); pic("plus-menu")
        note("plus-menu", app.debugDescription)
        app.menuItems["New Private Tab"].firstMatch.click(); sleep(1); pic("private")
        app.buttons["More"].firstMatch.click(); sleep(1); 
        let s = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); s.name = "pic-more-menu"; s.lifetime = .keepAlways; add(s)
    }
    func testTabs() {
        app.typeText("example.com\n"); sleep(5)
        note("t1", fieldValue)
        app.buttons["New Tab"].firstMatch.click(); sleep(1)
        note("t2", fieldValue + "\n" + app.buttons.allElementsBoundByIndex.map { "\($0.label) \($0.frame)" }.joined(separator: "\n"))
        pic("t2")
        app.buttons["Example Domain"].firstMatch.click(); sleep(2)
        note("t3", fieldValue); pic("t3")
        app.typeKey("l", modifierFlags: .command); sleep(1); note("t4", fieldValue); pic("t4")
    }
}
#endif
