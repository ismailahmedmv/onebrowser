#if targetEnvironment(macCatalyst)
import XCTest

/// The Mac window: tabs in the top row, one toolbar row right under them, then
/// the page. tools/test_mac_ui.sh runs these. The page tests need the network.
final class DesktopLayoutTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-resetForUITests", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(field.waitForExistence(timeout: 20))
    }

    private var field: XCUIElement {
        app.textFields.matching(NSPredicate(format: "placeholderValue CONTAINS 'enter website'")).firstMatch
    }

    private func keepPicture(_ name: String) {
        let picture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    private func open(_ address: String) {
        app.typeKey("l", modifierFlags: .command)
        app.typeText(address + "\n")
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20))
        sleep(4)
    }

    func testNoGapsAroundTheAddressBar() {
        keepPicture("start")
        open("en.wikipedia.org/wiki/Maldives")
        keepPicture("page")
        let window = app.windows.firstMatch.frame
        let back = app.buttons["Back"].frame
        let newTab = app.buttons["New Tab"].firstMatch.frame
        XCTAssertLessThan(newTab.minY - window.minY, 16, "The tabs belong in the window's top row")
        XCTAssertLessThan(back.minY - newTab.maxY, 14, "A gap above the address bar")
        XCTAssertLessThan(app.webViews.firstMatch.frame.minY - back.maxY, 10, "A gap below the address bar")
    }

    func testClickingTabs() {
        open("example.com")
        app.buttons["New Tab"].firstMatch.click()
        XCTAssertTrue(app.buttons["Close Start Page"].waitForExistence(timeout: 5), "New Tab in the top row didn't take the click")
        app.buttons["Example Domain"].firstMatch.click()
        let shown = NSPredicate(format: "value == 'example.com'")
        expectation(for: shown, evaluatedWith: field)
        waitForExpectations(timeout: 5)
        keepPicture("two-tabs")
        app.buttons["Close Start Page"].click()
        XCTAssertTrue(app.buttons["Close Start Page"].waitForNonExistence(timeout: 5))
    }

    func testManyTabsAndPrivate() {
        for _ in 0..<14 { app.typeKey("t", modifierFlags: .command) }
        let tabs = app.buttons.matching(NSPredicate(format: "label == 'Start Page'"))
        XCTAssertGreaterThan(tabs.count, 5, "Command-T didn't open tabs")
        keepPicture("many-tabs")
        app.typeKey("t", modifierFlags: [.command, .option])
        XCTAssertTrue(app.buttons["Close Private Tab"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Close Private Tab"].isHittable, "The selected tab isn't in view")
        keepPicture("private")
        let w = app.windows.firstMatch
        w.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w.frame.width - 22, dy: 56)).click()
        sleep(1)
        let s2 = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); s2.name = "menu-by-place"; s2.lifetime = .keepAlways; add(s2)
        app.typeKey(.escape, modifierFlags: [])
        sleep(1)
        app.buttons["More"].firstMatch.click()
        XCTAssertTrue(app.menuItems["Settings"].firstMatch.waitForExistence(timeout: 5), "The More menu didn't open")
        let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screen.name = "menu"
        screen.lifetime = .keepAlways
        add(screen)
    }

    /// UIKit drops a whole group of menu items if one shortcut in it is taken.
    func testMenuBarHasEveryGroup() {
        for name in ["New Private Window", "New Tab", "Close Tab", "Close Window", "Find on Page…",
                     "Bookmarks, History and Downloads", "Show Reader View", "Zoom In", "Back", "Show Next Tab"] {
            XCTAssertTrue(app.menuBars.menuItems[name].firstMatch.exists, "\(name) isn't in the menu bar")
        }
        open("example.com")
        app.typeKey("l", modifierFlags: .command)
        app.typeKey("f", modifierFlags: .command)
        sleep(2)
        keepPicture("find")
        XCTAssertTrue(app.buttons["Done"].firstMatch.exists, "Command-F didn't open the find bar")
        app.typeKey("t", modifierFlags: .command)
        app.typeKey("t", modifierFlags: .command)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Close Start Page'")).count, 2)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Close Start Page'")).count, 1, "Command-W closes a tab, not the window")
    }
}
#endif
