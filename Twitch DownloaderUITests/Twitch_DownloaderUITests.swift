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
    private func replaceText(in field: XCUIElement, with text: String) {
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeKey(.delete, modifierFlags: [])
        if !text.isEmpty { field.typeText(text) }
    }

    @MainActor
    func testAppLaunches() throws {
        let app = launchApp()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["clip.input"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["binaryBanner"].exists, "stub binaries should be found")
    }

    @MainActor
    func testClipDownloadDisabledUntilInputIsValid() throws {
        let app = launchApp()
        let input = app.textFields["clip.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        let download = app.buttons["clip.download"]
        XCTAssertFalse(download.isEnabled, "empty input")

        replaceText(in: input, with: "not a url!!")
        XCTAssertFalse(download.isEnabled, "invalid input")

        replaceText(in: input, with: "https://www.twitch.tv/videos/436785577")
        XCTAssertFalse(download.isEnabled, "VOD link on the clip tab")

        replaceText(in: input, with: "https://clips.twitch.tv/BashfulHelpfulSalamanderPrimeMe")
        XCTAssertTrue(download.isEnabled, "valid clip with auto-filled output path")

        replaceText(in: app.textFields["clip.output"], with: "relative.mp4")
        XCTAssertFalse(download.isEnabled, "relative output path")
    }

    @MainActor
    func testClipGetInfoAndQueueRun() throws {
        let app = launchApp()
        let input = app.textFields["clip.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        replaceText(in: input, with: "BashfulHelpfulSalamanderPrimeMe")

        app.buttons["clip.getInfo"].click()
        XCTAssertTrue(app.staticTexts["UI Test Clip"].waitForExistence(timeout: 5))

        app.buttons["clip.download"].click()
        // The stub runner "downloads" in ~1.5 s; the finished row offers Show in Finder.
        XCTAssertTrue(app.buttons["job.showInFinder"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["clip.input"].value as? String ?? "", "", "form resets after queueing")
    }
}
