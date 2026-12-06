import XCTest

final class LoginPresentationTests: XCTestCase {
    @MainActor
    func testExpandingPausedAudioAllowsSwipeAndReturnsToNowPlaying() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("--uitest-player-fixture")
        app.launch()

        let miniPlayer = app.descendants(matching: .any)["mini-player-open"].firstMatch
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 15))
        miniPlayer.tap()

        let expand = app.buttons["now-playing-expand"]
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        for position in [0.5, 0.75] {
            expand.tap()
            let fullscreen = app.scrollViews["fullscreen-player"]
            XCTAssertTrue(fullscreen.waitForExistence(timeout: 5))
            fullscreen.swipeUp()
            fullscreen.swipeDown()
            XCTAssertEqual(app.state, .runningForeground)
            let progress = fullscreen.sliders["player-progress"]
            XCTAssertTrue(progress.exists)
            let previousValue = progress.value as? String
            progress.adjust(toNormalizedSliderPosition: position)
            XCTAssertNotEqual(progress.value as? String, previousValue)
            app.buttons["fullscreen-player-done"].tap()
            XCTAssertTrue(expand.waitForExistence(timeout: 5))
        }
    }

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
