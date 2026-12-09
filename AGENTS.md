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
- No third-party dependencies. No SwiftData/Core Data; settings live in `@AppStorage`, download
  history in a JSON file (see "Download history").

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
| Args | `CLIArgumentBuilder`, `FFmpegArgumentBuilder` | Pure functions: job options → `[String]`. No side effects. |
| Parsing | `LineSplitter`, `ProgressParser`, `InfoParser`, `FFmpegProgressParser` | Pure. Bytes → lines (split on `\r` **and** `\n`); line → progress/status/error. |
| Input | `TwitchID`, `TimeCode`, `Validation`, `HexColor`, `OutputPathResolver` | Pure validation/normalisation. |
| Binaries | `BinaryLocator` | Settings path → project `bin/` (DEBUG, via `#filePath`) → common dirs. Only executable regular files count (`FileManager.isExecutableFile` is also true for folders). Filesystem probe injected for tests. |
| Process | `CommandRunner` protocol, `ProcessCommandRunner`, `FakeCommandRunner` (tests) | Streams output line by line as `AsyncThrowingStream`; cancelling the consuming task terminates the CLI and its child ffmpeg. |
| Queue | `DownloadJob`, `JobQueue` (`@Observable`, MainActor) | In-memory, one job at a time; queued/running/done/failed/cancelled. `onJobFinished` fires once per job that ran. |
| History | `HistoryEntry`, `HistoryFile` (Core), `HistoryStore` (Queue) | Persistent JSON list of completed + failed jobs. |
| UI | Four tool buttons + editor + activity drawer + `Settings` scene | SwiftUI on macOS 14. ⌘, opens Settings and ⌘. cancels. |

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
- Times: `#ms`, `#s`, `#m`, `#h` or `##:##:##`. The app sends whole seconds as `<n>s` and anything
  fractional as integer `<n>ms` (never a decimal point). Trims over 100 h are rejected, and an
  end-only trim counts from 0 (the CLI ignores `--ending 0s`).
- `-q` matching: exact name → keywords (`best`/`source`, `worst`, `audio`) → resolution regex →
  silent fallback to best.

## ffmpeg facts (compress step; Homebrew ffmpeg 9.1, verified 2026-12-07)
- With `-nostdin`, ffmpeg refuses **any** existing output (even `/dev/null`) unless given `-y`. The
  output is a job-owned name, so the app passes `-y`.
- SIGTERM: ffmpeg still finalizes a playable partial file, prints `progress=end`, and exits **255**.
  Only exit 0 means the encode completed; `progress=end` doesn't.
- `-progress pipe:1` prints `key=value` blocks ending in `progress=continue|end`. `out_time_us` can be
  `N/A`, and `out_time_ms` is really microseconds too. The input's length comes from the
  `Duration:` line of the `-loglevel info` dump on stderr; only a line that *starts* with
  `Duration: HH:MM:SS` counts, because the dump also shows the file name and the VOD's title and
  description, which can contain the same text. The last `out_time` can pass `Duration`
  slightly, so the parser clamps.
- `-tag:v hvc1` is required: QuickTime and Quick Look don't play ffmpeg's default `hev1`. Chapters are
  copied by default; the CLI's chapter text track is rebuilt by the mp4 muxer.
- The input dump repeats the VOD's title and description, so error detection skips `key : value`
  metadata lines.

## Decisions
- Tabs (Windows-app order): VOD, Clip, Chat, Render. Settings window (⌘,): CLI path, ffmpeg path,
  default folder, default quality, collision policy, download threads. Downloads menu: Cancel Current Download (⌘.),
  Clear Finished (⇧⌘K). Job rows have a context menu (Show in Finder, Copy Command, Cancel/Remove).
  Finished rows can reveal any file the job retained, including the kept download after an error.
- Quality picker is filled by a "Get Info" button that runs `info`; before that it offers Best/Worst/Audio.
  Clip quality names carry the frame rate when Twitch reports one (`720p30`), else just the
  height (`1080p`, as in the fixture). After Get Info, `QualityChoice.reconciled` matches a
  named quality exactly, then by height (a `720p60` default picks `720p30`); a quality the new
  media doesn't offer falls back to the default, then Best. Audio only on the VOD tab saves `.m4a`.
  The CLI picks video vs audio from the VOD extension (`.m4a` is always audio), so the form requires
  `.m4a` exactly for Audio only and `.mp4` otherwise, and a quality change swaps the extension.
- **Staged outputs** (`JobQueue`, `FileNamer.stagingURL`): the CLI never writes the real file. It
  gets `--output <folder>/<name>.partial-<job id>.<ext>` (same folder and extension, no `"`) and
  `--collision Overwrite` for that job-owned name. Only after a successful run does the file move
  into place, applying the collision policy then: Rename ("Keep both", the default) picks a free
  `name (1).ext`; Overwrite ("Replace it") swaps the original out with one rename. Why: the CLI
  truncates its output file as soon as it starts (so Replace lost the original on any cancel or
  failure), and it pastes paths into an FFmpeg argument string where a `"` (common in titles)
  split the path and wrote to, or overwrote, a different file. A `"` in the destination *folder*
  is still rejected by validation. The CLI's `'<old>' will be renamed to '<new>'` message is still
  followed. "Copy Command" shows the real path and the user's policy, not the staging file.
- An exit code of 0 with a missing or empty file is a failure: chat render exits 0 even when FFmpeg
  failed.
- `--banner=false` is always passed.
- Download threads setting (1–16, default 4 = the CLI default; the Windows GUI allows 1–20): read at
  job start into `JobContext.downloadThreads` and passed as `--threads` to `videodownload` and
  `chatdownload` only (`clipdownload` has no such flag). Not stored in `JobOptions`, so history is
  unchanged and Download Again uses the current setting.
- VOD tab "Include chat" switch (next to Trim; choice, format and embed images remembered via
  `SettingsKey.vodIncludesChat`/`vodChatFormat`/`vodChatEmbedImages`): `VideoForm.validateJobs`
  queues a `chatdownload` **before** the VOD (it's quick, so it survives cancelling a long VOD),
  with the same id and trim, saved as `<video name> - Chat.<ext>` next to the video
  (`FileNamer.companionChatURL`). The CLI has no combined verb, so these are two ordinary,
  independent jobs (separate cancel and history entries; no history format change). Under Keep
  Both, "Add to Queue" numbers the pair together against what's on disk (`Episode (1).mp4` +
  `Episode (1) - Chat.json`), because the chat finishes first and would otherwise take the plain
  name next to an older `Episode.mp4`.
- **Compress** (VOD tab switch on its own row, plus a High / Balanced / Small picker; remembered via
  `SettingsKey.vodCompress`/`vodCompressionQuality`; hidden for Audio only). The CLI can't re-encode,
  so it is a phase of the VOD job, not a separate job (a separate job couldn't know the Keep Both
  name). After the CLI exits 0 with a non-empty staging file, `JobQueue.compress` runs ffmpeg
  (`FFmpegArgumentBuilder.compress`) from `X.partial-<id>.mp4` to `X.compressing-<id>.mp4`
  (`FileNamer.stagingURL(…, tag: "compressing")`). `compress` only decides which file to keep;
  `JobQueue.settle` then moves it into place with the usual policy and only **after** that deletes
  the other copy, so a failed move never costs the fallback. Outcomes:
  - Smaller: the encode is placed, then the download deleted. Only once it's gone does
    `DownloadJob.compressionResult` get both sizes; `HistoryEntry.compression` keeps them, because
    the original can't be measured later. Rows show "Compressed to X from Y (N% smaller)"
    (`CompressionSummaryLabel`), and the activity strip shows "Finished · N% smaller". The percentage
    is whole and rounded down, worked out in integers from the byte counts
    (`CompressionResult.savedPercent`; floating point read an exact 10% as 9%), with "<1%" for a
    tiny saving.
  - Not smaller: the download is kept and the encode deleted (`compressionNote`). See the presets
    below for when this happens.
  - Cancel before or during the encode, or quit during it: the finished download is kept and the job
    is **Done** ("Not compressed: cancelled"). That is the user's choice, so a long download isn't
    lost to the optional step. On quit, see "Quitting" under Process handling.
  - ffmpeg fails: the download is kept, and the job fails with "Downloaded, but compression failed
    (…). Saved the uncompressed file to <path>." and exit code 0.
  - A file step fails (placing, e.g. Replace onto a locked file, or deleting the other copy): the
    job fails with exit code 0, `outputURL` points at the usable file, and the message names the
    exact path of every file left behind ("Saved the compressed file to X, but couldn't remove the
    uncompressed download at Y (…)"). No savings are shown while the download still takes the
    space. If placement fails, both copies stay at their staging names. Several problems (ffmpeg
    failed *and* its partial can't be deleted) are all reported.

  Presets are `-q:v` 60/55/50 for `hevc_videotoolbox` (full tables in `CompressionQuality`'s doc
  comment; VMAF against the download, 3-minute samples, M1 Pro):
  - **1080p30** (VOD 436785577; 2026-12-07, re-checked 2026-12-08): VMAF 93–94 / 91.5 / 87, savings
    30–67% / 43–73% / 61–81%, about 6× realtime (10 min per hour of video).
  - **1080p60** (2026-12-08; Worlds 2024 final `2292032683`, GDQ Flame Fatales 2025 `2569041159`;
    both are highlights, so they don't expire): VMAF 90–92.5 / 87–91 / 81.5–87.5, 3.1× realtime
    (20 min per hour). Calm footage is 40% / 51% / 65% smaller, but busy gameplay comes out 25–39%
    and 5–11% *bigger* at High and Balanced (so the download is kept: "Not smaller") and only
    22–24% smaller at Small. Constant quality spends bits per frame, and Twitch's bitrate barely
    grows from 30 to 60 fps.
  - **720p60** (2026-12-09; the same three scenes, 3.0–3.2 Mbps): VMAF 89–92 / 86–90 / 80–86.5,
    5.2× realtime (12 min per hour). Busy gameplay is again 34% and 11–14% *bigger* at High and
    Balanced; calm footage saves less than at 1080p60 (28% / 39% / 54%), busy Small 13–20%.
  - The targets were VMAF ~95/93/90. Meeting them at 30 fps (q65/60/54) would leave no preset that
    shrinks busy 60 fps footage, so the presets stayed; they're within one just-noticeable
    difference (about 6 VMAF points).
  - VMAF method: `[0:v]setpts=PTS-STARTPTS[d];[1:v]setpts=PTS-STARTPTS[r];[d][r]libvmaf=n_subsample=3`.
    Pair frames by timestamp, not index: Twitch's timestamps skip, and `setpts=N/…` misaligns
    frames (scores drop to ~15 at each skip).

  The caption under the picker (`CompressionQuality.caption(for:)`) fits the stream about to be
  downloaded, `QualityChoice.streamName(in:)` of the Get Info list. Best is the first video quality
  (the source) and Worst the last, as the CLI picks them (verified 2026-12-09: `best` 1080p60,
  `worst` 160p30). Before Get Info nothing is certain, not even a named default (the CLI falls back
  from a missing name to the same height), so the caption gives both frame rates. At 30 fps it
  gives the 30 fps figures. Above 30 fps at High or Balanced (`warns(for:)`) it's a warning with an
  orange triangle (`vod.compressionWarning`): busy gameplay usually comes out bigger, so the
  download is kept after the whole encode; it suggests Small or turning Compress off. Small at
  60 fps gives its 60 fps figures without the warning.

  Copy Command stays the CLI command; the ffmpeg command is in the log.
- Chat download format picker swaps the output extension (even on a custom path). Chat render bridges
  `ColorPicker` ↔ `#RRGGBB`/`#AARRGGBB`; width/height must be even (H.264/yuv420p).
- Out of scope: Twitch login/OAuth, auto-updates, bundling binaries.

## Testing
- Swift Testing for unit tests; XCUITest for UI smoke tests (app launched with `-UITestMode`,
  which uses a stub runner/binaries and in-memory settings).
- Progress-parser fixtures in `Twitch DownloaderTests/Fixtures/` are **real** CLI stdout/stderr captured
  byte-for-byte (they contain `\r`). Re-capture with `Scripts/capture-fixtures.sh` after upgrading the CLI,
  then update `Fixture.exitCodes`. `Scripts/sanitize_fixtures.py` scrubs the user's IP (`USER-IP`),
  clip access-token signatures and local paths — never commit unscrubbed output.
- `ffmpeg-compress*` fixtures are ffmpeg's real output for the app's compress arguments on the
  script's 15 s VOD sample (and a missing input, exit 254). `Fixture.events(_:stderrFirst:)` replays
  them in the order ffmpeg prints them.
- Fixture sources: clip `BashfulHelpfulSalamanderPrimeMe` (XBOX "Breathtaking", 23 s, qualities
  1080p/720p/480p/360p with frameRate 0) and VOD `436785577` (XBOX E3 2019 Briefing, 2:04:30).
  `NurturingCalmHamburgerVoHiYo` (the README example) is deleted and makes the CLI crash (exit 134).
- `FakeCommandRunner` (tests) replays scripted `CommandEvent`s; `Fixture.events(name)` turns a capture
  into the exact event stream `ProcessCommandRunner` would produce.
- `ProcessCommandRunnerTests` drive the real `Process` plumbing with `/bin/sh` (no network): line
  splitting, stdin EOF, signal exit codes, child-process cleanup on cancel.
- No test hits the network except the opt-in `IntegrationTests` and `RealCLIFileSafetyTests`
  (both in `IntegrationTests.swift`; `TD_INTEGRATION=1`; `TD_CLI_PATH` optionally overrides the CLI
  location). The second suite checks the file-safety and cleanup guarantees end to end against the
  real CLI, ffmpeg and disk (about 1.5 minutes): `"` in names, Keep Both, Replace, Replace + cancel,
  cancel while downloading and while ffmpeg finalizes, quit, a render whose ffmpeg fails, and
  Compress (HEVC result checked with AVFoundation; cancel or quit mid-compression keeps the H.264
  download).
  Run it after touching `JobQueue`, `ProcessCommandRunner` or `FileNamer.stagingURL`:
  ```bash
  TEST_RUNNER_TD_INTEGRATION=1 xcodebuild -project "Twitch Downloader.xcodeproj" -scheme "Twitch Downloader" -destination 'platform=macOS,arch=arm64' test -only-testing:"Twitch DownloaderTests/RealCLIFileSafetyTests"
  ```
- `JobQueueCompressionTests` covers the compress phase with `FakeCommandRunner` (CLI script, then
  ffmpeg script) and `FakeFileSystem` sizes. `FakeFileSystem.block(_:)` makes every operation on a
  path throw, like a locked file (`unblock` frees it for a retry); the file-failure and quit
  tests (Retry, Stay Open, Quit Anyway) use it. In UI-test mode the stub fakes ffmpeg (it detects
  `-progress`) and writes half the input's size, so the rows read "50% smaller". It holds at 40.37%
  for 4 s, so `testVODCompressShowsHowMuchSmaller` sees the Compressing phase and that the activity
  strip reads "40%" like the row (both use `ProgressPercent.whole`: whole, rounded down, and
  nudged so an exact 0.29 isn't read as 28%). With the launch
  environment `TD_STUB_COMPRESSION=hold` it holds until cancelled, then takes 3 s to stop and
  prints a late `progress=end` block, like ffmpeg after SIGTERM.
  `testCancellingCompressionKeepsTheDownload` checks that "Stopping compression…" holds through
  that block and the download is kept. The stub's VOD offers `1080p60 (Source)` and `720p30`, so
  `testCompressCaptionWarnsAboutSixtyFPS` sees the warning on Best and the 30 fps caption on 720p30.
- UI tests drive the real mouse and keyboard: if another app comes to the front mid-run, clicks
  miss (or land in that app). Run them while the Mac is otherwise idle.
- `JobQueue`/`DownloadJob` are MainActor (app default isolation), so their tests are `@MainActor`.
  `JobQueue.waitUntilIdle()` lets tests await the whole queue; `FakeFileSystem` checks cleanup.
- UI tests: in UI-test mode `ContentView` never reads `@SceneStorage` (every test starts on VOD).
  Don't launch with `-ApplePersistenceIgnoreState YES`: the SwiftUI `Window` scene then never opens.
  Select workspace tools by button identifier, for example `app.buttons["tool.clip"]`.
- UI assertions after typing use `becomes(_:enabled:)` / `becomes(_:endingWith:)` (predicate waits),
  never an instant `isEnabled` read: SwiftUI updates asynchronously and a busy Mac makes instant
  reads flaky.
- If UI tests fail with "Timed out while enabling automation mode", something else (e.g. another
  automation session) is holding the app; free it and rerun.

## Process handling details
- Exit codes are normalised shell-style: a signal death is `128 + signal` (CLI crash = SIGABRT = 134).
- `ProcessCommandRunner` finishes its stream only after both pipes hit EOF and the process exits
  (with a 2 s drain timeout in case a grandchild holds a pipe open).
- Cancel = `CommandRunner.terminate(requestID)`: SIGTERM to the CLI's process group and every
  descendant (`proc_listchildpids`), SIGKILL after 3 s. `Process` makes the CLI a process-group
  leader and ffmpeg inherits the group, so the group signal also reaches a child that outlived
  the CLI. The stream keeps going until the process has exited; only then does the queue clean
  up and start the next job. The CLI exits **143** on SIGTERM, so an exit code of 0 means it
  finished on its own: that job is Done even if a cancel arrived while its output drained.
  Cancelling the consuming `Task` still terminates the tree, as a fallback.
- `DownloadJob` collapses `\r` redraws: consecutive progress lines with the same label replace the
  previous log line, so the log panel shows one line per phase.
- After a cancel (`markStopping`), output still reaches the log but no longer changes what's shown:
  the row and the activity strip (`activityText`) keep "Cancelling…" / "Stopping compression…"
  until the process exits. ffmpeg prints a last progress block and `progress=end` after SIGTERM.
- A killed CLI never cleans up after itself, so the queue does:
  - VOD jobs get `--temp-path $TMPDIR/TwitchDownloaderJobs/<pid>/<job id>` (`JobTempFolders`);
    that folder is deleted when the job ends (any outcome). Other verbs keep the CLI's shared
    cache (emotes/badges are reused).
  - On cancel during the compress step, the finished download is kept instead (see Decisions).
  - On cancel, only the job's staging file is deleted; nothing at the destination is ever touched
    (a file there before the job, or one another app put there meanwhile). Failed jobs keep a
    non-empty partial for inspection as `<name> (incomplete).<ext>` (Keep Both naming, so it
    replaces nothing); an empty one is deleted. A crash or force quit can leave a visible
    `*.partial-*` file in the destination folder.
  - Quitting: macOS does not kill child processes when an app exits. `AppDelegate` asks for
    confirmation while a job runs, then, still inside `applicationShouldTerminate` (so it can show
    an alert), calls `JobQueue.stopForQuit`. That runs `cancelAllForTermination()`, which calls
    `runner.terminateAll(timeout: 3)`: SIGTERM to every tree the runner started (downloads *and*
    Get Info, which shares the runner), wait, SIGKILL survivors, all **synchronously** (a
    scheduled SIGKILL would die with the app). Then it deals with the running job's files (the
    async post-cancel cleanup never runs during termination): while downloading, it deletes the
    segment cache and partial output; while compressing, it places the finished download, then
    deletes the partial encode. Task cancellation isn't used here: it only signals the CLI at
    once if the task is suspended inside the stream's `next()`.
    If placement fails or the download is missing, the queue keeps any remaining encode.
    The alert names the surviving paths, including the saved download if only deletion failed.
    **Retry** (default) resumes pending file work. A Keep Both placement that already succeeded
    keeps its assigned name. **Stay Open** (Esc) and **Quit Anyway** record one failed History entry
    with the path of the file available for recovery. Stay Open lets the queue run again.
    `stoppedByQuit` prevents the returning task from repeating cleanup or recording another entry.
    `isQuitting` prevents new jobs from starting during quit. `applicationWillTerminate` also calls
    `cancelAllForTermination()` to cover UI-test mode. A second call does nothing.
  - At launch, `AppEnvironment.live()` runs `JobTempFolders.sweep()`: it deletes `<pid>` folders
    whose process is gone (the queue is in-memory, so they're from a crash or force quit) and
    keeps those of running instances. The unit-test host is the app itself, so the sweep runs
    during `xcodebuild test` too; per-process folders are what keep it from wiping a live
    download. Folders from the old flat layout go once they're a day old.
- Verified on the real CLI (v1.56.5, 2026-12-01, staged outputs): cancelling during
  `Finalizing Video [4/4]` (ffmpeg running) and during `Downloading [2/4]`, and quitting
  mid-download (in the app, via the Quit confirmation), leave no CLI/ffmpeg processes, no
  staging file and no segment cache; the next launch sweeps the dead instance's `<pid>` folder.
  Also verified: `--collision Overwrite` truncates the existing output file within seconds, while
  still at `Fetching Video Info [1/4]` (the reason for staging), and `chatrender` exits **0** when
  its FFmpeg fails.

## Download history
- Activity starts collapsed. History and ⌘Y open the drawer to History. The expanded drawer has a
  `Queue | History` switch. Queuing switches the mode to Queue and preserves the drawer height state.
- Recorded: **completed and failed** jobs (via `JobQueue.onJobFinished`), including quit recovery
  failures with Stay Open or Quit Anyway. Cancelled jobs and successful quit cleanup are skipped.
- File: `~/Library/Application Support/<bundle id>/history.json`, format
  `{ "version": 1, "entries": [...] }`, ISO-8601 dates, newest first, **capped at 500**, written
  atomically after every change. UI-test mode uses `$TMPDIR/TwitchDownloaderUITests/history.json`,
  reset at each launch. The unit-test host (the live app) only *reads* the real file.
- Several instances can share the file. A save re-reads it and applies only this instance's
  changes since its last read or write (recorded entries, removed IDs; Clear = every ID it
  showed), so one instance never erases another's entries or brings back ones it removed. A file
  that exists but can't be decoded at save time (e.g. rewritten by a newer build) is never
  overwritten: that session's entries stay visible but unsaved, with a notice.
- Entries keep `compression` (`CompressionResult`, optional) when a compressed VOD was kept.
- Entries keep the exact `JobOptions` (Codable, synthesized) for **Download Again**, the real
  output path (incl. ` (1)` renames; a failed job's `(incomplete)` file), the command line, and
  for failures the last 50 log lines (shown in the panel's log when the entry is selected).
- **Format stability**: `JobOptionsCodableTests.decodesVersion1Sample` pins the v1 JSON. Synthesized
  `Decodable` requires every non-optional property, so new option fields must be optional (or get
  custom decoding / a version bump + migration), or old history files stop loading.
- An unreadable or newer-version file is **moved aside** as `history.corrupt-<date>.json` (never
  overwritten); the store starts empty and shows a notice. If it can't be moved, saving is disabled.
- Rows: Show in Finder (disabled + "File missing" badge when the file is gone), Download Again,
  context menu (Copy Command, Copy Path, Remove from History); Delete key removes selected rows;
  "Clear History…" asks first and never deletes downloaded files.

## App structure & manual testing
- `AppEnvironment` (App/) owns the settings store, `BinaryLocator`, `JobQueue` and `InfoFetcher`.
  Launch argument `-UITestMode` swaps in `StubCommandRunner`, always-found binaries, a throwaway
  UserDefaults suite and `InMemoryJobFiles` (used by the XCUITests). The stub "writes" each
  successful download's `--output` into that in-memory file system, because the queue only counts
  a job as done once a non-empty file exists.
- Each tool owns its draft for the lifetime of the window. Only the selected `FeatureForm` mounts
  its controls. Its editor scrolls above a fixed queue action. VOD, Clip and Chat use `InfoLoader`
  for "Get Info". Output paths auto-fill from the default folder until the user edits them.
- Settings keys live in `SettingsKey`; views use `@AppStorage`, the queue reads `AppSettings` at job start.
- Manual run without touching your real Downloads folder: launch the built app with
  `open "<DerivedData>/…/Twitch Downloader.app" --args -outputFolder /some/tmp/dir`
  (UserDefaults argument domain; nothing is persisted).
- A stale sandbox container for `Stone.Twitch-Downloader` may exist from before the sandbox was
  turned off, which makes `defaults write Stone.Twitch-Downloader …` fail; prefer launch arguments.

## Git
- Commit after each milestone with a clear message. `bin/`, DerivedData, xcuserdata, .DS_Store are ignored.
