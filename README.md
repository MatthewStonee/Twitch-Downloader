<p align="center">
  <img src="Design/AppIcon/Previews/liquid-glass-default.png" width="128" alt="Twitch Downloader app icon">
</p>

<h1 align="center">Twitch Downloader for macOS</h1>

<p align="center">
  A native SwiftUI app for downloading Twitch VODs, clips and chat, and rendering chat to video.
</p>

---

The official [TwitchDownloader](https://github.com/lay295/TwitchDownloader) GUI is Windows-only.
This app is a Mac front end for the same tool: it runs **TwitchDownloaderCLI** in the background
and gives it a native macOS interface with a download queue, history and progress.

> This is an unofficial personal project. It isn't affiliated with Twitch or with the
> TwitchDownloader project.

<p align="center">
  <img src="Design/Screenshots/app.jpg" width="720" alt="The VOD tab with a trimmed download and its chat set up, and the Activity drawer showing the chat finished and the video downloading at 15%">
</p>

## Features

- **VOD**: pick a quality after **Get Info**, trim a start and end time, or save audio only
  (`.m4a`). You can also save the stream's chat next to the video.
- **Compress**: optionally re-encode a downloaded VOD to HEVC on the Mac's media engine
  (High / Balanced / Small). A 1080p30 VOD usually comes out 30–80% smaller than Twitch's file;
  at 60 fps, busy gameplay saves little or nothing (the original is then kept), and after
  **Get Info** the VOD tab warns you when the quality you picked is 60 fps. The queue and history
  show exactly how much space it saved.
- **Clip**: download a clip in any quality Twitch offers.
- **Chat**: save chat as JSON, HTML or plain text. JSON and HTML can embed emotes and badges.
- **Render**: turn a chat JSON file into a video, choosing its size, font size and background color.
- **Queue**: downloads run one at a time with live progress. You can cancel any job, or copy
  the exact command it ran.
- **History**: finished and failed downloads are remembered. You can reopen them in Finder or
  start one again with **Download Again**.
- **Safe file handling**: each download is written to a temporary `.partial` file and only moved
  into place when it succeeds. Cancelling or quitting stops the CLI and ffmpeg and cleans up after
  them. An existing file is never lost to a failed or cancelled download.

| Shortcut | Action |
|---|---|
| ⌘, | Settings (CLI and ffmpeg paths, default folder and quality, file name conflicts, download threads) |
| ⌘. | Cancel the current download |
| ⇧⌘K | Clear finished downloads |
| ⌘Y | Show history |

## Requirements

- macOS 14 or later (developed and tested on Apple Silicon)
- Xcode 27.2 or later to build
- [TwitchDownloaderCLI](https://github.com/lay295/TwitchDownloader/releases) (tested with v1.56.5)
- [FFmpeg](https://ffmpeg.org/), for example from Homebrew

The app doesn't sign in to Twitch, so it can only download content that's publicly available.

## Setup

1. Clone the repo:

   ```bash
   git clone https://github.com/MatthewStonee/Twitch-Downloader.git
   ```

2. Install FFmpeg:

   ```bash
   brew install ffmpeg
   ```

3. Download the macOS build of TwitchDownloaderCLI from its
   [releases page](https://github.com/lay295/TwitchDownloader/releases) and put the
   `TwitchDownloaderCLI` file in a `bin/` folder at the project root. This folder is gitignored.
   Then make it executable and remove the download quarantine flag:

   ```bash
   chmod +x bin/TwitchDownloaderCLI && xattr -d com.apple.quarantine bin/TwitchDownloaderCLI
   ```

4. Open `Twitch Downloader.xcodeproj` in Xcode and run the **Twitch Downloader** scheme.

If the app can't find a binary, set its path in Settings (⌘,). Without a path, the CLI is looked
for in the project's `bin/` folder (Debug builds only), then `~/bin`, `/opt/homebrew/bin` and
`/usr/local/bin`.

The App Sandbox is turned off, because the sandbox blocks launching external programs and
writing to arbitrary folders.

## Development

Build and run the tests from the command line:

```bash
xcodebuild -project "Twitch Downloader.xcodeproj" -scheme "Twitch Downloader" -destination 'platform=macOS,arch=arm64' test
```

- **Unit tests** use Swift Testing. CLI output parsing is tested against real captured CLI
  output in `Twitch DownloaderTests/Fixtures/`.
- **UI tests** use XCUITest. They run the app with a stub CLI, so they never touch the network.
- **Integration tests** are opt-in. They download from Twitch with the real CLI and ffmpeg:

  ```bash
  TEST_RUNNER_TD_INTEGRATION=1 xcodebuild -project "Twitch Downloader.xcodeproj" -scheme "Twitch Downloader" -destination 'platform=macOS,arch=arm64' test -only-testing:"Twitch DownloaderTests/IntegrationTests" -only-testing:"Twitch DownloaderTests/RealCLIFileSafetyTests"
  ```

[`AGENTS.md`](AGENTS.md) documents the architecture, the CLI behavior the app relies on, and
the design decisions behind them.

## Credits

- [TwitchDownloader](https://github.com/lay295/TwitchDownloader) by lay295 does all the
  downloading and rendering. It's MIT licensed; its notice and third-party licenses are in
  [`COPYRIGHT.txt`](COPYRIGHT.txt) and [`THIRD-PARTY-LICENSES.txt`](THIRD-PARTY-LICENSES.txt).
- [FFmpeg](https://ffmpeg.org/) handles the video processing.

Neither is included in this repository; you download them yourself during setup.
