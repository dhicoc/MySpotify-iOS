import XCTest

final class LoginPresentationTests: XCTestCase {
    @MainActor
    func testOpeningAndClosingLoginKeepsLibraryAvailable() async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let library = app.tabBars.buttons.element(boundBy: 2)
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()

        let signIn = app.buttons["spotify-sign-in"]
        let loginTitle = app.staticTexts["spotify-login-title"]
        let close = app.buttons["spotify-login-close"]
        for attempt in 0..<2 {
            XCTAssertTrue(signIn.waitForExistence(timeout: 5))
            signIn.tap()
            XCTAssertTrue(loginTitle.waitForExistence(timeout: 5))
            if attempt == 0 {
                // Exercise the portion of the flow after the presentation appears.
                try await Task.sleep(for: .seconds(6))
                XCTAssertEqual(app.state, .runningForeground)
                XCTAssertTrue(loginTitle.exists)
            }
            XCTAssertTrue(close.isHittable)
            close.tap()
            XCTAssertTrue(signIn.waitForExistence(timeout: 5))
            XCTAssertFalse(loginTitle.exists)
        }
    }
}
