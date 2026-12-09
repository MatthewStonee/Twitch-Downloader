<p align="center">
  <img src="Design/AppIcon/Previews/liquid-glass-default.png" width="128" alt="Twitch Downloader app icon">
</p>

<h1 align="center">Twitch Downloader for macOS</h1>

<p align="center">
  A native SwiftUI app for downloading Twitch VODs, clips and chat, rendering chat to video,
  and shrinking downloads with hardware HEVC compression.
</p>

---

The official [TwitchDownloader](https://github.com/lay295/TwitchDownloader) GUI is Windows-only.
This app is a Mac front end for the same tool: it runs **TwitchDownloaderCLI** and FFmpeg in the
background and gives them a native macOS interface with a download queue, history and live progress.

> This is an unofficial personal project. It isn't affiliated with Twitch or with the
> TwitchDownloader project.

<p align="center">
  <img src="Design/Screenshots/vod.png" width="720" alt="The VOD tab set up to download minutes 30 to 35 of a VOD with its chat and Balanced compression. Below it, the Activity drawer lists a VOD compressed to 116.8 MB from 228.7 MB (48% smaller), a finished clip and chat, and another VOD downloading at 22%.">
</p>

## Features

### Download

- **VOD**: paste a link or ID and **Get Info** shows the title, channel, length and every quality
  Twitch offers. Trim to a start and end time, or save audio only (`.m4a`). **Include chat**
  downloads the stream's chat first, trimmed to match, and saves it next to the video with a
  matching name.
- **Clip**: download a clip in any quality Twitch offers.
- **Chat**: save the chat of a VOD or clip as JSON, HTML or plain text, whole or trimmed. JSON and
  HTML can embed emotes and badges, so they work offline.
- **Render**: turn a chat JSON file (`.json` or `.json.gz`) into an MP4, choosing its resolution,
  frame rate, font size and background color (transparency included).

### Compress

Twitch's VODs are large H.264 files. Turn on **Compress** in the VOD tab and, once the download
finishes, the app re-encodes it to HEVC on the Mac's hardware video encoder and keeps whichever
file is smaller.

- Three presets, **High**, **Balanced** and **Small**, calibrated against VMAF (a standard video
  quality score). A 1080p30 VOD usually comes out 30–80% smaller: in the screenshot above, five
  minutes of a 1080p30 stream went from 228.7 MB to 116.8 MB on Balanced.
- It runs at about 6× real time for 1080p30 (10 minutes per hour of video on an M1 Pro), and the
  queue shows the encode's speed and time left.
- 60 fps saves much less: Twitch gives 60 fps streams about the same bitrate as 30 fps ones, and
  busy gameplay can even come out bigger. After **Get Info**, the VOD tab warns you when the
  quality you picked is above 30 fps and suggests Small or no compression. If the encode isn't
  smaller, the original download is kept.
- The queue and history show how much space each VOD saved. Cancelling or quitting during
  compression keeps the finished download.
- Compressed files play in QuickTime and Quick Look.

### Queue and history

- **Queue**: jobs run one at a time with live progress. Each row can reveal its file in Finder,
  copy the exact CLI command it ran, or cancel it, and the log panel shows the job's full output.
- **History**: finished and failed downloads are kept between launches in a searchable list.
  Reveal a file in Finder (missing files are flagged), copy its command or path, or start it again
  with the same options using **Download Again**. Failed jobs keep their last log lines. Clearing
  the history never deletes downloaded files.

### Safe file handling

Each download is written to a temporary `.partial` file and only moved into place when it
succeeds, so an existing file is never lost to a failed or cancelled download. If a file with the
same name exists, the app keeps both (`name (1).mp4`) or replaces it, as you choose in Settings.
Cancelling or quitting stops the CLI and FFmpeg and cleans up after them.

<table>
  <tr>
    <td width="50%" valign="top"><img src="Design/Screenshots/render.png" alt="The Render tab with a chat JSON file chosen, a 350 by 600 resolution at 30 fps, font size 12 and a dark background, and the Activity drawer showing the finished render"></td>
    <td width="50%" valign="top"><img src="Design/Screenshots/history.png" alt="The Clip tab after Get Info, with the History drawer listing a render, a clip, a compressed VOD and a chat download, each with Show in Finder and Download Again buttons"></td>
  </tr>
  <tr>
    <td align="center">Rendering chat to video</td>
    <td align="center">Searchable download history</td>
  </tr>
</table>

### Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌘, | Settings: CLI and FFmpeg paths, default folder and quality, file name conflicts, download threads |
| ⌘. | Cancel the current download |
| ⇧⌘K | Clear finished downloads |
| ⌘Y | Show history |

## Requirements

- macOS 14 or later (developed and tested on Apple Silicon)
- Xcode 27.2 or later to build
- [TwitchDownloaderCLI](https://github.com/lay295/TwitchDownloader/releases) (tested with v1.56.5)
- [FFmpeg](https://ffmpeg.org/), for example from Homebrew. Compression uses its
  `hevc_videotoolbox` encoder, which Homebrew's build includes.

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

If the app can't find a binary, set its path in Settings (⌘,). Without a path, each binary is
looked for in the project's `bin/` folder (Debug builds only), then `~/bin`, `/opt/homebrew/bin`
and `/usr/local/bin`.

The App Sandbox is turned off, because the sandbox blocks launching external programs and
writing to arbitrary folders.

## Development

Build and run the tests from the command line:

```bash
xcodebuild -project "Twitch Downloader.xcodeproj" -scheme "Twitch Downloader" -destination 'platform=macOS,arch=arm64' test
```

- **Unit tests** use Swift Testing. CLI and FFmpeg output parsing is tested against real captured
  output in `Twitch DownloaderTests/Fixtures/`.
- **UI tests** use XCUITest. They run the app with a stub CLI and FFmpeg, so they never touch the
  network.
- **Integration tests** are opt-in. They download from Twitch with the real CLI and FFmpeg, and
  check that compression produces a smaller HEVC file:

  ```bash
  TEST_RUNNER_TD_INTEGRATION=1 xcodebuild -project "Twitch Downloader.xcodeproj" -scheme "Twitch Downloader" -destination 'platform=macOS,arch=arm64' test -only-testing:"Twitch DownloaderTests/IntegrationTests" -only-testing:"Twitch DownloaderTests/RealCLIFileSafetyTests"
  ```

[`AGENTS.md`](AGENTS.md) documents the architecture, the CLI behavior the app relies on, and
the design decisions behind them.

## Credits

- [TwitchDownloader](https://github.com/lay295/TwitchDownloader) by lay295 does all the
  downloading and rendering. It's MIT licensed; its notice and third-party licenses are in
  [`COPYRIGHT.txt`](COPYRIGHT.txt) and [`THIRD-PARTY-LICENSES.txt`](THIRD-PARTY-LICENSES.txt).
- [FFmpeg](https://ffmpeg.org/) handles the video processing and compression.

Neither is included in this repository; you download them yourself during setup.
