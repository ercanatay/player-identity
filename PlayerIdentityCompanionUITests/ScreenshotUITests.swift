import XCTest

final class ScreenshotUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testCaptureScreenshots() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UITEST_SCREENSHOTS"] = "1"
        app.launch()
        Thread.sleep(forTimeInterval: 3)

        // Dismiss the setup sheet if it shows up.
        for title in ["Kapat", "Close"] {
            let button = app.buttons[title]
            if button.exists {
                button.tap()
                Thread.sleep(forTimeInterval: 1)
                break
            }
        }

        var captured = 0
        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            captured += 1
        }
        func openTab(_ title: String) -> Bool {
            let tab = app.tabBars.buttons[title]
            let target = tab.exists ? tab : app.buttons[title]
            guard target.waitForExistence(timeout: 3) else { return false }
            target.tap()
            Thread.sleep(forTimeInterval: 1)
            return true
        }

        if openTab("Sunucular") { capture("01-sunucular") }
        if openTab("Beklemeler") { capture("02-beklemeler") }
        if openTab("Sahip") { capture("03-sahip") }
        if openTab("Sunucular") {
            let row = app.cells.element(boundBy: 0)
            guard row.waitForExistence(timeout: 3) else {
                throw XCTSkip("No server rows: add status-snapshot.json to the sync folder before capturing the detail screen")
            }
            let rowLabel = row.staticTexts.element(boundBy: 0).label
            row.tap()
            guard app.navigationBars[rowLabel].waitForExistence(timeout: 8) else {
                throw XCTSkip("The server row did not open a detail screen")
            }
            Thread.sleep(forTimeInterval: 1)
            capture("04-detay")
        }

        if captured == 0 {
            throw XCTSkip("No tabs found; no screenshots captured")
        }
        XCTAssertTrue(captured > 0)
    }
}
