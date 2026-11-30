# AGENTS.md — Twitch Downloader (macOS)

Native macOS SwiftUI front end for [TwitchDownloaderCLI](https://github.com/lay295/TwitchDownloader).
The official GUI is Windows-only (WPF); this app runs the CLI as a subprocess instead.
**Do not port the WPF code.** This is the only agent instruction file for the project (no CLAUDE.md).

## Environment
- Apple Silicon, Xcode 27.2, deployment target **macOS 14.0** (set per target; the project-level
  value is still 27.0 but every target overrides it).
- Project file is Xcode 27's text format: `Twitch Downloader.xcodeproj/project.xcproj`.
  Groups are **folder-synced**: any file dropped into `Twitch Downloader/`, `Twitch DownloaderTests/`
  or `Twitch DownloaderUITests/` is picked up automatically. Change build settings through Xcode
  (or the Xcode MCP `UpdateTargetBuildSetting` tool), not by hand.
- **App Sandbox is OFF** (it blocks launching external binaries and writing to arbitrary folders).
  Hardened Runtime stays on. Personal use only; not distributed.
- CLI binary: `bin/TwitchDownloaderCLI` (v1.56.5) at the project root, gitignored, already
  unquarantined. Never move it into a source folder or add it to a target.
- FFmpeg: Homebrew, `/opt/homebrew/bin/ffmpeg`.
- No third-party dependencies. No SwiftData/Core Data in v1; settings live in `@AppStorage`.

## Build & test
```bash
xcodebuild -project "Twitch Downloader.xcodeproj" -scheme "Twitch Downloader" -destination 'platform=macOS,arch=arm64' build
xcodebuild -project "Twitch Downloader.xcodeproj" -scheme "Twitch Downloader" -destination 'platform=macOS,arch=arm64' test
# unit tests only (fast loop)
xcodebuild -project "Twitch Downloader.xcodeproj" -scheme "Twitch Downloader" -destination 'platform=macOS,arch=arm64' test -only-testing:"Twitch DownloaderTests"
# opt-in integration test (hits the network, runs the real CLI)
TEST_RUNNER_TD_INTEGRATION=1 xcodebuild -project "Twitch Downloader.xcodeproj" -scheme "Twitch Downloader" -destination 'platform=macOS,arch=arm64' test -only-testing:"Twitch DownloaderTests/IntegrationTests"
```
Run build + test after every change and fix failures before moving on.
`xcodebuild` forwards `TEST_RUNNER_`-prefixed env vars to the test process with the prefix stripped.

## Architecture
| Layer | Type | Notes |
|---|---|---|
| Args | `CLIArgumentBuilder` | Pure functions: job options → `[String]`. No side effects. |
| Parsing | `LineSplitter`, `ProgressParser`, `InfoParser` | Pure. Bytes → lines (split on `\r` **and** `\n`); line → progress/status/error. |
| Input | `TwitchID`, `TimeCode`, `Validation`, `HexColor`, `OutputPathResolver` | Pure validation/normalisation. |
| Binaries | `BinaryLocator` | Settings path → project `bin/` (DEBUG, via `#filePath`) → common dirs. Filesystem probe injected for tests. |
| Process | `CommandRunner` protocol, `ProcessCommandRunner`, `FakeCommandRunner` (tests) | Streams output line by line as `AsyncThrowingStream`; cancelling the consuming task terminates the CLI and its child ffmpeg. |
| Queue | `DownloadJob`, `JobQueue` (`@Observable`, MainActor) | In-memory, one job at a time; queued/running/done/failed/cancelled. |
| UI | One tab per feature + queue panel + log panel + `Settings` scene | Native `Form`s; ⌘, Settings, ⌘. cancel. |

Concurrency: the app target uses `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`; the test target does not.
Pure/core types are declared `nonisolated` so tests and background code can call them synchronously.

## CLI facts (verified against v1.56.5 — never guess flags; check `bin/TwitchDownloaderCLI <verb> --help`)
- Verbs used: `videodownload`, `clipdownload`, `chatdownload`, `chatrender`, `info` (for quality lists).
- `--help` prints to stderr and exits **1**.
- All progress/log output goes to **stdout**: `[STATUS] - …`, `[INFO] - …`, `[WARNING] - …`, `[ERROR] - …`,
  `<FFMPEG> …`. Percent updates rewrite the same line with `\r` (no `\n` until the phase changes).
- Exit codes: 0 success; 1 handled error (e.g. `[ERROR] - Unable to parse Clip ID/URL.`);
  134 unhandled .NET exception (`Unhandled exception. System.…` on stderr).
- `--collision` defaults to `Prompt`, which reads stdin. The app **always** passes `--collision`
  and gives the process `/dev/null` as stdin so it can never hang.
- Without `--ffmpeg-path` the CLI only checks PATH and the working dir; GUI apps don't have
  `/opt/homebrew/bin` on PATH, so the app **always** passes `--ffmpeg-path`.
- Default-true booleans must be assigned (`--banner=false`); default-false ones are bare (`--embed-images`).
- `chatrender -h` means `--chat-height`, not help. The app uses long-form flags everywhere.
- Times: `#ms`, `#s`, `#m`, `#h` or `##:##:##`. The app normalises trims to `<seconds>s`.
- `-q` matching: exact name → keywords (`best`/`source`, `worst`, `audio`) → resolution regex →
  silent fallback to best.

## Decisions
- Quality picker is filled by a "Get Info" button that runs `info`; before that it offers Best/Worst/Audio.
- Collision policy setting: Rename (default) or Overwrite. The app resolves the final path at job start.
- `--banner=false` is always passed.
- Out of scope for v1: Twitch login/OAuth, download history, auto-updates, bundling binaries.

## Testing
- Swift Testing for unit tests; XCUITest for UI smoke tests (app launched with `-UITestMode`,
  which uses a stub runner/binaries and in-memory settings).
- Progress-parser fixtures in `Twitch DownloaderTests/Fixtures/` are **real** CLI stdout/stderr captured
  byte-for-byte (they contain `\r`). Re-capture with `Scripts/capture-fixtures.sh` after upgrading the CLI,
  then update `Fixture.exitCodes`. `Scripts/sanitize_fixtures.py` scrubs the user's IP (`USER-IP`),
  clip access-token signatures and local paths — never commit unscrubbed output.
- Fixture sources: clip `BashfulHelpfulSalamanderPrimeMe` (XBOX "Breathtaking", 23 s, qualities
  1080p/720p/480p/360p with frameRate 0) and VOD `436785577` (XBOX E3 2019 Briefing, 2:04:30).
  `NurturingCalmHamburgerVoHiYo` (the README example) is deleted and makes the CLI crash (exit 134).
- `FakeCommandRunner` (tests) replays scripted `CommandEvent`s; `Fixture.events(name)` turns a capture
  into the exact event stream `ProcessCommandRunner` would produce.
- `ProcessCommandRunnerTests` drive the real `Process` plumbing with `/bin/sh` (no network): line
  splitting, stdin EOF, signal exit codes, child-process cleanup on cancel.
- No test hits the network except the opt-in `IntegrationTests` (`TD_INTEGRATION=1`; `TD_CLI_PATH`
  optionally overrides the CLI location).
- `JobQueue`/`DownloadJob` are MainActor (app default isolation), so their tests are `@MainActor`.
  `JobQueue.waitUntilIdle()` lets tests await the whole queue.

## Process handling details
- Exit codes are normalised shell-style: a signal death is `128 + signal` (CLI crash = SIGABRT = 134).
- `ProcessCommandRunner` finishes its stream only after both pipes hit EOF and the process exits
  (with a 2 s drain timeout in case a grandchild holds a pipe open).
- Cancel = cancel the consuming `Task`; the runner sends SIGTERM to the CLI and all descendants
  (found with `proc_listchildpids`), then SIGKILL after 3 s.
- `DownloadJob` collapses `\r` redraws: consecutive progress lines with the same label replace the
  previous log line, so the log panel shows one line per phase.
- A killed CLI never cleans up after itself, so the queue does:
  - VOD jobs get `--temp-path $TMPDIR/TwitchDownloaderJobs/<job id>`; that folder is deleted when
    the job ends (any outcome). Other verbs keep the CLI's shared cache (emotes/badges are reused).
  - On cancel, the output file is deleted **only if it didn't exist when the job started**
    (never touches a pre-existing file). Failed jobs keep their output for inspection.
- Verified on the real CLI: cancelling during `Finalizing Video [4/4]` (ffmpeg running) and
  during `Downloading [2/4]` leaves no CLI/ffmpeg processes, no partial file and no segment cache.

## App structure & manual testing
- `AppEnvironment` (App/) owns the settings store, `BinaryLocator`, `JobQueue` and `InfoFetcher`.
  Launch argument `-UITestMode` swaps in `StubCommandRunner`, always-found binaries and a throwaway
  UserDefaults suite (used by the XCUITests).
- Each feature tab uses `FeatureForm` (scrolling grouped `Form` + fixed footer with issues and the
  Download button) and an `InfoLoader` for "Get Info". Output paths auto-fill from the default
  folder until the user edits them.
- Settings keys live in `SettingsKey`; views use `@AppStorage`, the queue reads `AppSettings` at job start.
- Manual run without touching your real Downloads folder: launch the built app with
  `open "<DerivedData>/…/Twitch Downloader.app" --args -outputFolder /some/tmp/dir`
  (UserDefaults argument domain; nothing is persisted).
- A stale sandbox container for `Stone.Twitch-Downloader` may exist from before the sandbox was
  turned off, which makes `defaults write Stone.Twitch-Downloader …` fail; prefer launch arguments.

## Git
- Commit after each milestone with a clear message. `bin/`, DerivedData, xcuserdata, .DS_Store are ignored.
