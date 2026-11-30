//
//  Twitch_DownloaderApp.swift
//  Twitch Downloader
//
//  Created by Matthew Stone on 11/30/26.
//

import SwiftUI

@main
struct Twitch_DownloaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var environment = AppEnvironment.make()

    var body: some Scene {
        Window("Twitch Downloader", id: "main") {
            ContentView()
                .environment(environment)
                .defaultAppStorage(environment.defaults)
                .onAppear { appDelegate.environment = environment }
        }
        .defaultSize(width: 780, height: 560)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("Downloads") {
                Button("Cancel Current Download") { environment.queue.cancelCurrent() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!environment.queue.isBusy)
                Button("Clear Finished") { environment.queue.clearFinished() }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                    .disabled(!environment.queue.hasFinishedJobs)
                Divider()
                Button("Show History") { environment.showHistory() }
                    .keyboardShortcut("y", modifiers: .command)
            }
        }

        // ⌘, opens this automatically.
        Settings {
            SettingsView()
                .environment(environment)
                .defaultAppStorage(environment.defaults)
        }
    }
}
