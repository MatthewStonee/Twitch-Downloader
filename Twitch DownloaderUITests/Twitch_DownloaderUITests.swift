//
//  Twitch_DownloaderUITests.swift
//  Twitch DownloaderUITests
//
//  Smoke tests. The app is launched with `-UITestMode`, which swaps in a stub
//  command runner, stub binaries and in-memory settings so nothing touches the
//  network or the real CLI.
//

import XCTest

final class Twitch_DownloaderUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-UITestMode"]
        app.launch()
        return app
    }

    @MainActor
    func testAppLaunches() throws {
        let app = launchApp()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
    }
}
