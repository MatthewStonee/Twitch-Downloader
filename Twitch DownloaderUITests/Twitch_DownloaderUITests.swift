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
        // UI-test mode also resets the restored tab, so every test starts on VOD.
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
    private func selectTab(_ title: String, in app: XCUIApplication) {
        // SwiftUI's macOS TabView exposes AXRadioButton/AXTabButton, which XCUITest reports as `.tab`.
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        let tab = app.tabs[title].exists ? app.tabs[title] : app.radioButtons[title]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "tab \(title)\n\(app.tabGroups.firstMatch.debugDescription)")
        tab.click()
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    @MainActor
    func testAppLaunches() throws {
        let app = launchApp()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["vod.input"].waitForExistence(timeout: 5), "VOD is the default tab")
        for tab in ["VOD", "Clip", "Chat", "Render"] {
            XCTAssertTrue(app.tabs[tab].exists || app.radioButtons[tab].exists, "tab \(tab)")
        }
        XCTAssertFalse(app.otherElements["binaryBanner"].exists, "stub binaries should be found")
    }

    @MainActor
    func testClipDownloadDisabledUntilInputIsValid() throws {
        let app = launchApp()
        selectTab("Clip", in: app)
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
        selectTab("Clip", in: app)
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

    @MainActor
    func testTabsSwitch() throws {
        let app = launchApp()
        selectTab("Clip", in: app)
        XCTAssertTrue(app.textFields["clip.input"].waitForExistence(timeout: 5))
        selectTab("VOD", in: app)
        XCTAssertTrue(app.textFields["vod.input"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["clip.input"].exists)
    }

    @MainActor
    func testVODTrimValidation() throws {
        let app = launchApp()
        selectTab("VOD", in: app)
        let input = app.textFields["vod.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        let download = app.buttons["vod.download"]
        XCTAssertFalse(download.isEnabled)

        replaceText(in: input, with: "https://www.twitch.tv/videos/436785577")
        XCTAssertTrue(download.isEnabled, "valid VOD")

        element("vod.trim", in: app).click()
        XCTAssertFalse(download.isEnabled, "trim on with no times")

        replaceText(in: app.textFields["vod.trimStart"], with: "2:00")
        replaceText(in: app.textFields["vod.trimEnd"], with: "1:00")
        XCTAssertFalse(download.isEnabled, "end before start")

        replaceText(in: app.textFields["vod.trimEnd"], with: "3:00")
        XCTAssertTrue(download.isEnabled, "valid trim")
    }

    @MainActor
    func testChatDownloadFormatSwitchesExtension() throws {
        let app = launchApp()
        selectTab("Chat", in: app)
        let input = app.textFields["chat.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        let download = app.buttons["chat.download"]
        XCTAssertFalse(download.isEnabled)

        replaceText(in: input, with: "https://clips.twitch.tv/BashfulHelpfulSalamanderPrimeMe")
        XCTAssertTrue(download.isEnabled, "chat accepts clips")
        let output = app.textFields["chat.output"]
        XCTAssertTrue((output.value as? String ?? "").hasSuffix(".json"))

        let format = element("chat.format", in: app)
        format.radioButtons["HTML"].click()
        XCTAssertTrue((output.value as? String ?? "").hasSuffix(".html"), "\(output.value ?? "")")
        XCTAssertTrue(download.isEnabled)
    }

    @MainActor
    func testRenderNeedsInputAndEvenDimensions() throws {
        let app = launchApp()
        selectTab("Render", in: app)
        let input = app.textFields["render.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        let render = app.buttons["render.download"]
        XCTAssertFalse(render.isEnabled, "no input")

        replaceText(in: input, with: "/tmp/chat.json")
        XCTAssertTrue(render.isEnabled, "input set, output auto-filled")
        XCTAssertTrue((app.textFields["render.output"].value as? String ?? "").hasSuffix("chat - Render.mp4"))

        replaceText(in: app.textFields["render.width"], with: "351")
        app.textFields["render.height"].click() // commit the number field
        XCTAssertFalse(render.isEnabled, "odd width")

        replaceText(in: app.textFields["render.width"], with: "720")
        app.textFields["render.height"].click()
        XCTAssertTrue(render.isEnabled)
    }

    @MainActor
    func testSettingsWindowOpensWithCommandComma() throws {
        let app = launchApp()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        app.typeKey(",", modifierFlags: .command)

        XCTAssertTrue(element("settings.cliPath", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(element("settings.ffmpegPath", in: app).exists)
        XCTAssertTrue(element("settings.outputFolder", in: app).exists)
        XCTAssertTrue(element("settings.defaultQuality", in: app).exists)
        XCTAssertTrue(element("settings.collision", in: app).exists)
    }

    @MainActor
    func testCancelFromTheDownloadsMenu() throws {
        let app = launchApp()
        selectTab("Clip", in: app)
        let input = app.textFields["clip.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        replaceText(in: input, with: "BashfulHelpfulSalamanderPrimeMe")
        app.buttons["clip.download"].click()
        XCTAssertTrue(app.buttons["job.cancel"].waitForExistence(timeout: 5))

        app.typeKey(".", modifierFlags: .command) // Downloads › Cancel Current Download
        XCTAssertTrue(app.staticTexts["Cancelled"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["job.showInFinder"].exists)
    }
}
