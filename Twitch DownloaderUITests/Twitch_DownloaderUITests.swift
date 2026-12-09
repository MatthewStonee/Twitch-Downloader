//
//  Twitch_DownloaderUITests.swift
//  Twitch DownloaderUITests
//
//  Smoke tests. The app is launched with `-UITestMode`, which swaps in a stub
//  command runner, stub binaries and in-memory settings so nothing touches the
//  network or the real CLI.
//

import AppKit
import XCTest

final class Twitch_DownloaderUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func launchApp(appearance: String? = nil, environment: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        // UI-test mode also resets the restored tab, so every test starts on VOD.
        app.launchArguments += ["-UITestMode"]
        app.launchEnvironment.merge(environment) { $1 }
        if let appearance {
            app.launchEnvironment["TD_TEST_APPEARANCE"] = appearance == "Dark"
                ? NSAppearance.Name.darkAqua.rawValue : NSAppearance.Name.aqua.rawValue
        }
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
        let tab = app.buttons["tool.\(title.lowercased())"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "tool \(title)")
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
            XCTAssertTrue(app.buttons["tool.\(tab.lowercased())"].exists)
        }
        XCTAssertTrue(app.staticTexts["No downloads yet"].exists)
        XCTAssertFalse(element("panel.mode", in: app).exists)
        app.typeText("436785577")
        XCTAssertTrue(becomes(app.textFields["vod.input"], endingWith: "436785577"))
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
        XCTAssertTrue(app.staticTexts["Finished"].waitForExistence(timeout: 10))
        XCTAssertFalse(element("queue.list", in: app).exists)
        app.buttons["activity.disclosure"].click()
        XCTAssertTrue(app.buttons["job.showInFinder"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["clip.input"].value as? String ?? "", "", "form resets after queueing")
    }

    @MainActor
    func testToolDraftsSurviveSwitching() throws {
        let app = launchApp()
        selectTab("Clip", in: app)
        app.typeText("BashfulHelpfulSalamanderPrimeMe")
        XCTAssertTrue(becomes(app.textFields["clip.input"], endingWith: "BashfulHelpfulSalamanderPrimeMe"), app.debugDescription)
        app.buttons["clip.getInfo"].click()
        XCTAssertTrue(app.staticTexts["UI Test Clip"].waitForExistence(timeout: 5))
        let path = "/tmp/" + String(repeating: "Long folder name/", count: 5) + "custom.mp4"
        replaceText(in: app.textFields["clip.output"], with: path)
        selectTab("VOD", in: app)
        XCTAssertFalse(app.textFields["clip.input"].exists)
        app.typeText("436785577")
        element("vod.trim", in: app).click()
        replaceText(in: app.textFields["vod.trimStart"], with: "0:01")
        selectTab("Clip", in: app)
        XCTAssertTrue(app.staticTexts["UI Test Clip"].exists)
        XCTAssertTrue(becomes(app.textFields["clip.output"], endingWith: path))
        selectTab("VOD", in: app)
        XCTAssertTrue(becomes(app.textFields["vod.trimStart"], endingWith: "0:01"))
    }

    @MainActor
    func testFailedActivityOpensSelectedLog() throws {
        let app = launchApp()
        queueStubClip(in: app)
        replaceText(in: app.textFields["clip.input"], with: "UnavailableTestClip")
        app.buttons["clip.download"].click()
        let viewLog = app.buttons["activity.viewLog"]
        XCTAssertTrue(viewLog.waitForExistence(timeout: 5))
        viewLog.click()
        XCTAssertTrue(element("queue.list", in: app).waitForExistence(timeout: 5))
        let disclosure = app.disclosureTriangles["log.disclosure"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
        XCTAssertEqual(disclosure.label, "Log — UnavailableTestClip")
        XCTAssertTrue(app.buttons["Copy Log"].isHittable)
        let errorLine = app.staticTexts.matching(NSPredicate(format: "value == %@",
                                                            "[ERROR] - This test clip is unavailable."))
        XCTAssertTrue(errorLine.firstMatch.exists)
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
    func testVODWithChatQueuesChatThenVideo() throws {
        let app = launchApp()
        let input = app.textFields["vod.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        replaceText(in: input, with: "436785577")
        app.buttons["vod.getInfo"].click()
        XCTAssertTrue(app.staticTexts["Xbox E3 2019 Briefing"].waitForExistence(timeout: 5))

        let includeChat = element("vod.includeChat", in: app)
        XCTAssertFalse(element("vod.chatFormat", in: app).exists, "chat options hidden until the switch is on")
        includeChat.click()
        let html = element("vod.chatFormat", in: app).radioButtons["HTML"]
        XCTAssertTrue(wait(html, NSPredicate(format: "isHittable == true"), timeout: 5),
                      "chat options appear on screen, not below the fold")
        let caption = element("vod.chatOutput", in: app)
        XCTAssertTrue(wait(caption, NSPredicate(format: "value CONTAINS %@", "Xbox E3 2019 Briefing - Chat.json"), timeout: 5),
                      "\(caption.value ?? "")")
        html.click()
        XCTAssertTrue(wait(caption, NSPredicate(format: "value CONTAINS %@", "- Chat.html"), timeout: 5))

        let download = app.buttons["vod.download"]
        XCTAssertTrue(becomes(download, enabled: true))
        download.click()
        app.buttons["activity.disclosure"].click()

        let chatRow = element("job.Xbox E3 2019 Briefing (chat)", in: app)
        let videoRow = element("job.Xbox E3 2019 Briefing", in: app)
        XCTAssertTrue(chatRow.waitForExistence(timeout: 5))
        XCTAssertTrue(videoRow.waitForExistence(timeout: 5))
        XCTAssertLessThan(chatRow.frame.minY, videoRow.frame.minY, "chat is queued before the video")
        let finished = app.buttons.matching(identifier: "job.showInFinder")
        XCTAssertTrue(wait(finished.element(boundBy: 1), NSPredicate(format: "exists == true"), timeout: 15),
                      "both jobs finished")

        XCTAssertTrue(element("vod.chatFormat", in: app).exists, "the switch stays on for the next VOD")
    }

    /// The stub's fake ffmpeg writes half the download's size, so every place reads "50% smaller".
    @MainActor
    func testVODCompressShowsHowMuchSmaller() throws {
        let app = launchApp()
        let input = app.textFields["vod.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        replaceText(in: input, with: "436785577")
        app.buttons["vod.getInfo"].click()
        XCTAssertTrue(app.staticTexts["Xbox E3 2019 Briefing"].waitForExistence(timeout: 5))

        let compress = element("vod.compress", in: app)
        XCTAssertTrue(compress.waitForExistence(timeout: 5))
        XCTAssertFalse(element("vod.compressionQuality", in: app).exists, "quality appears once the switch is on")
        compress.click()
        let small = element("vod.compressionQuality", in: app).radioButtons["Small"]
        XCTAssertTrue(wait(small, NSPredicate(format: "isHittable == true"), timeout: 5))
        small.click()
        XCTAssertTrue(wait(small, NSPredicate(format: "value == 1"), timeout: 5), "Small is selected")

        // Audio only has no video to compress.
        let quality = app.popUpButtons["vod.quality"]
        quality.click()
        app.menuItems["Audio only"].click()
        XCTAssertTrue(wait(compress, NSPredicate(format: "exists == false"), timeout: 5))
        quality.click()
        app.menuItems["Best"].click()
        XCTAssertTrue(compress.waitForExistence(timeout: 5))
        XCTAssertTrue(element("vod.compressionQuality", in: app).exists, "the switch is still on")

        let download = app.buttons["vod.download"]
        XCTAssertTrue(becomes(download, enabled: true))
        download.click()
        // The stub's ffmpeg holds at 40% for a few seconds: the strip shows the phase, then the result.
        XCTAssertTrue(app.staticTexts["Compressing"].waitForExistence(timeout: 10), "the strip shows the phase")
        // The stub holds at 40.37%: the strip shows the row's whole number, not "40.36948%".
        let percent = element("activity.percent", in: app)
        // (No label in the message: by the time it fails, the job has finished and the element is gone.)
        XCTAssertTrue(wait(percent, NSPredicate(format: "label == %@ OR value == %@", "40%", "40%"), timeout: 5),
                      "the strip shows the row's whole percentage")
        XCTAssertTrue(app.staticTexts["Finished · 50% smaller"].waitForExistence(timeout: 15), "the activity strip")

        let smaller = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "50% smaller", "50% smaller")
        app.buttons["activity.disclosure"].click()
        let row = element("job.Xbox E3 2019 Briefing", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let rowSummary = row.descendants(matching: .any)["compression.summary"].firstMatch
        XCTAssertTrue(wait(rowSummary, smaller, timeout: 5), "the queue row: \(rowSummary.label)")
        XCTAssertTrue(rowSummary.label.contains("from 6.2 GB") || (rowSummary.value as? String ?? "").contains("from 6.2 GB"))

        showPanel("History", in: app)
        let historyRow = element("history.Xbox E3 2019 Briefing", in: app)
        XCTAssertTrue(historyRow.waitForExistence(timeout: 5))
        XCTAssertTrue(wait(historyRow.descendants(matching: .any)["compression.summary"].firstMatch, smaller, timeout: 5),
                      "the history row keeps it")
    }

    /// The caption fits the stream about to be downloaded: both frame rates before Get Info,
    /// a warning for the stub's 1080p60 source at Balanced (busy gameplay comes out bigger),
    /// none at Small, and the 30 fps figures for 720p30.
    @MainActor
    func testCompressCaptionWarnsAboutSixtyFPS() throws {
        let app = launchApp()
        let input = app.textFields["vod.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        replaceText(in: input, with: "436785577")
        let compress = element("vod.compress", in: app)
        XCTAssertTrue(compress.waitForExistence(timeout: 5))
        compress.click()
        let caption = element("vod.compressionCaption", in: app)
        let warning = element("vod.compressionWarning", in: app)
        func says(_ text: String) -> Bool {
            wait(caption, NSPredicate(format: "value CONTAINS %@", text), timeout: 5)
        }
        func snapshot(_ name: String) {
            let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }

        XCTAssertTrue(says("1080p30") && says("1080p60"), "before Get Info, both: \(caption.value ?? "")")
        XCTAssertFalse(warning.exists, "nothing to warn about yet")
        snapshot("1 before Get Info")

        app.buttons["vod.getInfo"].click()
        XCTAssertTrue(app.staticTexts["Xbox E3 2019 Briefing"].waitForExistence(timeout: 5))
        XCTAssertTrue(warning.waitForExistence(timeout: 5), "Best is the 1080p60 source")
        XCTAssertTrue(says("bigger at Balanced"), "\(caption.value ?? "")")
        snapshot("2 1080p60 Balanced")

        element("vod.compressionQuality", in: app).radioButtons["Small"].click()
        XCTAssertTrue(says("Small makes busy gameplay"), "\(caption.value ?? "")")
        XCTAssertTrue(wait(warning, NSPredicate(format: "exists == false"), timeout: 5), "Small still saves space")
        snapshot("3 1080p60 Small")

        element("vod.compressionQuality", in: app).radioButtons["Balanced"].click()
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        let quality = app.popUpButtons["vod.quality"]
        quality.click()
        app.menuItems["720p30"].click()
        XCTAssertTrue(says("43–73%"), "\(caption.value ?? "")")
        let thirty = caption.value as? String ?? ""
        XCTAssertFalse(thirty.contains("1080p60") || thirty.contains("fps"), "only 30 fps figures: \(thirty)")
        XCTAssertTrue(wait(warning, NSPredicate(format: "exists == false"), timeout: 5))
        snapshot("4 720p30 Balanced")
    }

    /// Cancelling the optional step keeps the download. The stub's ffmpeg holds until cancelled,
    /// then takes a few seconds to stop and prints one more progress block meanwhile, which must
    /// not bring "Compressing" back.
    @MainActor
    func testCancellingCompressionKeepsTheDownload() throws {
        let app = launchApp(environment: ["TD_STUB_COMPRESSION": "hold"])
        let input = app.textFields["vod.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        replaceText(in: input, with: "436785577")
        app.buttons["vod.getInfo"].click()
        XCTAssertTrue(app.staticTexts["Xbox E3 2019 Briefing"].waitForExistence(timeout: 5))
        let compress = element("vod.compress", in: app)
        XCTAssertTrue(compress.waitForExistence(timeout: 5))
        compress.click()
        XCTAssertTrue(element("vod.compressionQuality", in: app).waitForExistence(timeout: 5))

        let download = app.buttons["vod.download"]
        XCTAssertTrue(becomes(download, enabled: true))
        download.click()
        let compressing = app.staticTexts["Compressing"]
        XCTAssertTrue(compressing.waitForExistence(timeout: 10), "the strip shows the phase")

        app.typeKey(".", modifierFlags: .command) // Downloads ▸ Cancel Current Download
        let stopping = app.staticTexts["Stopping compression…"]
        XCTAssertTrue(stopping.waitForExistence(timeout: 3), "the strip says it's stopping")
        // ffmpeg's last progress block arrives 0.3 s into the stop; the state must hold.
        _ = XCTWaiter().wait(for: [XCTestExpectation(description: "late output")], timeout: 1)
        XCTAssertTrue(stopping.exists, "still stopping after ffmpeg's late output")
        XCTAssertFalse(compressing.exists, "the late output doesn't bring the phase back")

        XCTAssertTrue(app.staticTexts["Finished"].waitForExistence(timeout: 10), "done: the download is kept")
        app.buttons["activity.disclosure"].click()
        let row = element("job.Xbox E3 2019 Briefing", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let note = row.descendants(matching: .any)["job.compressionNote"].firstMatch
        XCTAssertTrue(wait(note, NSPredicate(format: "label == %@ OR value == %@", "Not compressed: cancelled",
                                             "Not compressed: cancelled"), timeout: 5), "\(note.label)")
        XCTAssertFalse(row.descendants(matching: .any)["compression.summary"].firstMatch.exists, "no savings")
        let saved = NSPredicate(format: "label BEGINSWITH %@ OR value BEGINSWITH %@", "Saved to ", "Saved to ")
        XCTAssertTrue(row.staticTexts.matching(saved).firstMatch.exists, "the row says where the download is")
    }

    @MainActor
    func testFailedCompressionCanRevealTheSavedDownload() throws {
        let app = launchApp(environment: ["TD_STUB_COMPRESSION": "fail"])
        let input = app.textFields["vod.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        replaceText(in: input, with: "436785577")
        let compress = element("vod.compress", in: app)
        XCTAssertTrue(compress.waitForExistence(timeout: 5))
        compress.click()
        let download = app.buttons["vod.download"]
        XCTAssertTrue(becomes(download, enabled: true))
        download.click()

        XCTAssertTrue(app.staticTexts["Failed"].waitForExistence(timeout: 10))
        app.buttons["activity.disclosure"].click()
        let row = element("job.436785577", in: app)
        let showInFinder = row.buttons["job.showInFinder"]
        XCTAssertTrue(becomes(showInFinder, enabled: true), "the failed row can reveal the saved H.264 file")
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

    /// Capture the actual native window and exercise its accessibility tree at both sizes.
    @MainActor
    func testWorkspaceSizesAndAppearances() throws {
        for appearance in ["Light", "Dark"] {
            let app = launchApp(appearance: appearance)
            let window = app.windows["Twitch Downloader"]
            XCTAssertTrue(window.waitForExistence(timeout: 10))
            for size in [CGSize(width: 780, height: 560), CGSize(width: 640, height: 480)] {
                // Window frames include the title bar. Drag past the requested minimum
                // on the second pass and let the app enforce its content minimum.
                let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
                    .withOffset(CGVector(dx: -2, dy: -2))
                let overshoot: CGFloat = size.width == 640 ? 40 : 0
                let delta = CGVector(dx: size.width - window.frame.width - overshoot,
                                     dy: size.height + 28 - window.frame.height - overshoot)
                corner.click(forDuration: 0.15, thenDragTo: corner.withOffset(delta))
                XCTAssertEqual(window.frame.width, size.width, accuracy: 2)
                XCTAssertEqual(window.frame.height, size.height + 28, accuracy: 12)
                for tool in ["VOD", "Clip", "Chat", "Render"] {
                    selectTab(tool, in: app)
                    let id = tool.lowercased()
                    let field = app.textFields["\(id).input"]
                    XCTAssertFalse(field.label.isEmpty, "\(tool) source has a spoken label")
                    if tool == "VOD" && size.width == 780 {
                        field.typeText("twitch.tv/videos/436785577")
                        field.typeKey(.return, modifierFlags: [])
                        XCTAssertTrue(app.staticTexts["Xbox E3 2019 Briefing"].waitForExistence(timeout: 5))
                        replaceText(in: app.textFields["vod.output"], with: "~/Downloads/Xbox E3 2019 Briefing.mp4")
                        field.click()
                    }
                    let action = app.buttons["\(id).download"]
                    XCTAssertTrue(action.isHittable, "\(tool) action at \(size)")
                    let attachment = XCTAttachment(screenshot: window.screenshot())
                    attachment.name = "\(appearance)-\(Int(size.width))-\(tool)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
                app.buttons["activity.history"].click()
                XCTAssertTrue(app.textFields["history.search"].isHittable)
                for tool in ["Render", "Chat", "Clip", "VOD"] {
                    selectTab(tool, in: app)
                    XCTAssertTrue(app.buttons["\(tool.lowercased()).download"].isHittable)
                }
                app.buttons["activity.disclosure"].click()
            }
            app.terminate()
        }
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
        XCTAssertTrue(element("settings.downloadThreads", in: app).exists)
        app.typeKey("w", modifierFlags: .command)
    }

    @MainActor
    func testCancelFromTheDownloadsMenu() throws {
        let app = launchApp()
        selectTab("Clip", in: app)
        let input = app.textFields["clip.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        replaceText(in: input, with: "SlowTestClip")
        app.buttons["clip.download"].click()
        XCTAssertTrue(element("activity.percent", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Downloading"].exists)
        XCTAssertFalse(element("queue.list", in: app).exists)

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
        XCTAssertTrue(app.staticTexts["Finished"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func showPanel(_ title: String, in app: XCUIApplication) {
        if !element("panel.mode", in: app).exists {
            app.buttons["activity.history"].click()
        }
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
