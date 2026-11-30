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

    /// Waits for `isEnabled` to reach `enabled` (SwiftUI updates asynchronously after typing).
    @MainActor
    private func becomes(_ element: XCUIElement, enabled: Bool, timeout: TimeInterval = 5) -> Bool {
        wait(element, NSPredicate(format: "isEnabled == %@", NSNumber(value: enabled)), timeout: timeout)
    }

    /// Waits for a text field's value to end with `suffix`.
    @MainActor
    private func becomes(_ element: XCUIElement, endingWith suffix: String, timeout: TimeInterval = 5) -> Bool {
        wait(element, NSPredicate(format: "value ENDSWITH %@", suffix), timeout: timeout)
    }

    @MainActor
    private func wait(_ element: XCUIElement, _ predicate: NSPredicate, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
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
        XCTAssertTrue(becomes(download, enabled: false), "empty input")

        replaceText(in: input, with: "not a url!!")
        XCTAssertTrue(becomes(download, enabled: false), "invalid input")

        replaceText(in: input, with: "https://www.twitch.tv/videos/436785577")
        XCTAssertTrue(becomes(download, enabled: false), "VOD link on the clip tab")

        replaceText(in: input, with: "https://clips.twitch.tv/BashfulHelpfulSalamanderPrimeMe")
        XCTAssertTrue(becomes(download, enabled: true), "valid clip with auto-filled output path")

        replaceText(in: app.textFields["clip.output"], with: "relative.mp4")
        XCTAssertTrue(becomes(download, enabled: false), "relative output path")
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
        XCTAssertTrue(becomes(download, enabled: false))

        replaceText(in: input, with: "https://www.twitch.tv/videos/436785577")
        XCTAssertTrue(becomes(download, enabled: true), "valid VOD")

        element("vod.trim", in: app).click()
        XCTAssertTrue(becomes(download, enabled: false), "trim on with no times")

        replaceText(in: app.textFields["vod.trimStart"], with: "2:00")
        replaceText(in: app.textFields["vod.trimEnd"], with: "1:00")
        XCTAssertTrue(becomes(download, enabled: false), "end before start")

        replaceText(in: app.textFields["vod.trimEnd"], with: "3:00")
        XCTAssertTrue(becomes(download, enabled: true), "valid trim")
    }

    @MainActor
    func testChatDownloadFormatSwitchesExtension() throws {
        let app = launchApp()
        selectTab("Chat", in: app)
        let input = app.textFields["chat.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        let download = app.buttons["chat.download"]
        XCTAssertTrue(becomes(download, enabled: false))

        replaceText(in: input, with: "https://clips.twitch.tv/BashfulHelpfulSalamanderPrimeMe")
        XCTAssertTrue(becomes(download, enabled: true), "chat accepts clips")
        let output = app.textFields["chat.output"]
        XCTAssertTrue(becomes(output, endingWith: ".json"))

        let format = element("chat.format", in: app)
        format.radioButtons["HTML"].click()
        XCTAssertTrue(becomes(output, endingWith: ".html"), "\(output.value ?? "")")
        XCTAssertTrue(becomes(download, enabled: true))
    }

    @MainActor
    func testRenderNeedsInputAndEvenDimensions() throws {
        let app = launchApp()
        selectTab("Render", in: app)
        let input = app.textFields["render.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        let render = app.buttons["render.download"]
        XCTAssertTrue(becomes(render, enabled: false), "no input")

        replaceText(in: input, with: "/tmp/chat.json")
        XCTAssertTrue(becomes(render, enabled: true), "input set, output auto-filled")
        XCTAssertTrue(becomes(app.textFields["render.output"], endingWith: "chat - Render.mp4"))

        replaceText(in: app.textFields["render.width"], with: "351")
        app.textFields["render.height"].click() // commit the number field
        XCTAssertTrue(becomes(render, enabled: false), "odd width")

        replaceText(in: app.textFields["render.width"], with: "720")
        app.textFields["render.height"].click()
        XCTAssertTrue(becomes(render, enabled: true))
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

    // MARK: History

    @MainActor
    private func queueStubClip(in app: XCUIApplication) {
        selectTab("Clip", in: app)
        let input = app.textFields["clip.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        replaceText(in: input, with: "BashfulHelpfulSalamanderPrimeMe")
        app.buttons["clip.getInfo"].click()
        XCTAssertTrue(app.staticTexts["UI Test Clip"].waitForExistence(timeout: 5))
        XCTAssertTrue(becomes(app.buttons["clip.download"], enabled: true))
        app.buttons["clip.download"].click()
        // The stub "downloads" in ~1.5 s.
        XCTAssertTrue(app.buttons["job.showInFinder"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func showPanel(_ title: String, in app: XCUIApplication) {
        let control = element("panel.mode", in: app)
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        control.radioButtons[title].click()
    }

    @MainActor
    func testFinishedDownloadAppearsInHistoryAndCanRunAgain() throws {
        let app = launchApp()
        showPanel("History", in: app)
        XCTAssertTrue(app.staticTexts["No History"].waitForExistence(timeout: 5), "fresh history per UI-test launch")

        queueStubClip(in: app)
        showPanel("History", in: app)
        let row = element("history.UI Test Clip", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))

        // Download Again re-queues the job and brings the queue back into view.
        row.buttons["history.downloadAgain"].click()
        XCTAssertTrue(element("queue.list", in: app).waitForExistence(timeout: 5))
        let finished = app.buttons.matching(identifier: "job.showInFinder")
        XCTAssertTrue(wait(finished.element(boundBy: 1), NSPredicate(format: "exists == true"), timeout: 10),
                      "second run of the same clip finished")

        showPanel("History", in: app)
        let rows = app.descendants(matching: .any).matching(identifier: "history.UI Test Clip")
        XCTAssertTrue(wait(rows.element(boundBy: 1), NSPredicate(format: "exists == true"), timeout: 5),
                      "both runs are in history")
    }

    @MainActor
    func testClearHistoryAsksThenEmptiesTheList() throws {
        let app = launchApp()
        queueStubClip(in: app)
        showPanel("History", in: app)
        XCTAssertTrue(element("history.UI Test Clip", in: app).waitForExistence(timeout: 5))

        app.buttons["history.clear"].click()
        let confirm = app.buttons["Clear History"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "confirmation dialog")
        confirm.click()

        XCTAssertTrue(app.staticTexts["No History"].waitForExistence(timeout: 5))
        XCTAssertTrue(becomes(app.buttons["history.clear"], enabled: false))
    }

    @MainActor
    func testCommandYShowsHistory() throws {
        let app = launchApp()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(element("history.search", in: app).exists)
        app.typeKey("y", modifierFlags: .command)
        XCTAssertTrue(element("history.search", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No History"].exists)
    }
}
