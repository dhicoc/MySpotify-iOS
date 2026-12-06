import XCTest

final class LoginPresentationTests: XCTestCase {
    @MainActor
    func testOpeningAndClosingLoginKeepsLibraryAvailable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let library = app.tabBars.buttons.element(boundBy: 2)
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()

        let signIn = app.buttons["spotify-sign-in"]
        let loginTitle = app.staticTexts["spotify-login-title"]
        let close = app.buttons["spotify-login-close"]
        for _ in 0..<2 {
            XCTAssertTrue(signIn.waitForExistence(timeout: 5))
            signIn.tap()
            XCTAssertTrue(loginTitle.waitForExistence(timeout: 5))
            XCTAssertTrue(close.isHittable)
            close.tap()
            XCTAssertTrue(signIn.waitForExistence(timeout: 5))
            XCTAssertFalse(loginTitle.exists)
        }
    }
}
