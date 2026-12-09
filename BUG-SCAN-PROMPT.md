# Bug scan: Twitch Downloader (macOS)

You are doing a **read-only bug hunt** on this repository. Another agent will verify and
fix what you report, so your job is to find real defects and explain them precisely. Do
**not** edit, create or delete files, and do not write patches.

Line numbers should refer to commit `e6eaa57` on `main`.

## 1. Read this first

`AGENTS.md` at the repo root is the spec. It records what the code is supposed to do,
including facts about the CLI that were checked against the real binary. Treat it as ground
truth. If you believe one of its CLI facts is wrong, say so as a separate finding and show
your evidence (you may run `bin/TwitchDownloaderCLI <verb> --help`; it prints to stderr
and exits 1. Note that `chatrender -h` means `--chat-height`, not help).

## 2. What the app is

A native SwiftUI macOS 14 app that runs `TwitchDownloaderCLI` (v1.56.5) as a subprocess to
download Twitch VODs, clips and chat, and to render chat to video. One job runs at a time
from an in-memory queue; finished and failed jobs go into a persistent JSON history.
About 3,900 lines of app code, no third-party dependencies.

| Folder (`Twitch Downloader/`) | Contents |
|---|---|
| `Core/` | Pure, `nonisolated` logic: argument building, output parsing, input validation, file naming, history format |
| `Process/` | `ProcessCommandRunner` (real `Process`, pipes, signals), `InfoFetcher` |
| `Queue/` | `JobQueue`, `DownloadJob`, `HistoryStore` (MainActor, `@Observable`) |
| `App/` | `AppEnvironment` (wiring, launch-time cleanup), `AppDelegate` (quit handling) |
| `Settings/`, `Views/` | SwiftUI forms, queue/history panels, settings window |

The app target uses `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, so anything not marked
`nonisolated` is main-actor isolated. Tests live in `Twitch DownloaderTests/` (Swift
Testing) and `Twitch DownloaderUITests/` (XCUITest). Read the tests to learn intended
behavior; `Twitch DownloaderTests/Fixtures/` is captured CLI output (data, not code).

Suggested reading order: `AGENTS.md` → `Process/ProcessCommandRunner.swift` →
`Queue/JobQueue.swift` → `Queue/DownloadJob.swift` → `App/AppDelegate.swift` and
`App/AppEnvironment.swift` → `Queue/HistoryStore.swift` and `Core/HistoryEntry.swift` →
`Core/CLIArgumentBuilder.swift` and `Core/JobOptions.swift` → the parsers and validators
in `Core/` → `Views/`.

## 3. What to look for (highest stakes first)

1. **File safety and data loss.** Any path where the app could delete or overwrite a file
   the user had before a job started, delete anything outside its own temp folder, lose or
   corrupt the history file, or make old history files undecodable.
2. **Process lifecycle.** Hangs, lost final output lines, orphaned CLI or ffmpeg processes
   after cancel or quit, races between the pipe readability handlers, the termination
   handler and stream cancellation, wrong exit-code normalisation, killing the wrong pid.
3. **Queue state machine.** Wrong status transitions; `onJobFinished` firing zero or two
   times; cancel arriving at each possible moment (queued, during setup, mid-run, after the
   process exited); the next job not starting, or two jobs running at once.
4. **Wrong CLI invocation.** Missing or wrong flags, flags sent to a verb that doesn't
   accept them, wrong value formats (times, colors, sizes, qualities), output path vs
   extension mismatches, the shell-quoted "Copy Command" string not matching what runs.
5. **Output parsing.** `\r` vs `\n` splitting, UTF-8 split across read chunks, progress or
   rename lines that the parser misreads (check against the real fixtures), success
   reported for a failed job or the reverse.
6. **Input validation.** Twitch IDs/URLs, time codes, hex colors: valid input rejected, or
   invalid input accepted and passed to the CLI.
7. **Concurrency.** Data races in `@unchecked Sendable` types, main-actor violations, stale
   async results applied after the input changed (`InfoLoader`), task capture problems.
8. **UI state that produces wrong behavior.** A queue button enabled with invalid input,
   an output path or extension not updating, a setting that doesn't apply. Visual polish
   is out of scope.

## 4. Intentional behavior: do NOT report these

All of these are deliberate and documented in `AGENTS.md`:

- App Sandbox is off; Hardened Runtime is on; the app is for personal use only.
- `--collision`, `--ffmpeg-path` and `--banner=false` are always passed, and the CLI's stdin
  is `/dev/null`.
- At launch the app deletes `$TMPDIR/TwitchDownloaderJobs` (including when it runs as the
  unit-test host).
- Only VOD jobs get a per-job `--temp-path`; other verbs share the CLI's cache on purpose.
- Failed jobs keep their partial output. Cancelled jobs delete the output only if it did not
  exist when the job started.
- Cancelled jobs, jobs cancelled while queued and jobs interrupted by quitting are not
  written to history.
- `--threads` goes only to `videodownload` and `chatdownload`, is read at job start and is
  not stored in `JobOptions`. The 1–16 range is a choice (the Windows app allows 1–20).
- "Include chat" queues a separate `chatdownload` job before the VOD job.
- Audio-only VOD downloads are saved as `.m4a`; clip quality defaults match by prefix.
- The CLI's `-q` silently falls back to best quality (CLI behavior, not ours).
- In DEBUG builds the CLI is found through `#filePath`.
- Missing features (Twitch login, auto-update, bundled binaries) are out of scope.

If you think one of these choices causes a concrete bug in some situation, report that
situation, not the choice itself.

## 5. What not to report

Style, naming, comments, refactors, "consider adding a test" without an actual bug,
performance with no user-visible effect, and attacks that need a malicious local user.

## 6. Evidence bar

Report only what you can trace through the code. For each finding, give the exact
trigger (input, state or timing), follow it to the wrong outcome, and quote the lines
that allow it. Mark each finding:

- **Confirmed**: you traced it step by step, or a test or command you ran shows it.
- **Plausible**: the code allows it, but it depends on timing or on CLI/OS behavior you
  couldn't check.

At most 25 findings, most severe first. A few solid findings are worth more than many
weak ones.

## 7. What you may run

You may read anything and run the unit tests:

```
xcodebuild -project "Twitch Downloader.xcodeproj" -scheme "Twitch Downloader" -destination 'platform=macOS,arch=arm64' test -only-testing:"Twitch DownloaderTests"
```

Do not run the UI tests (they take over the screen), the opt-in `IntegrationTests`, or
anything that downloads from Twitch.

## 8. Output format

Start with a summary table:

| # | Severity | Confidence | File:line | One-line summary |
|---|---|---|---|---|

Severity: **critical** (data loss, or orphaned processes), **high** (wrong result, a hang,
or wrong success/failure), **medium** (wrong state the user can recover from),
**low** (edge case).

Then one section per finding:

```
### <#>. <one-line summary>
- Severity / confidence:
- Location: <file:line> (and any other lines involved)
- Trigger: <exact input, state or timing>
- What happens: <step-by-step trace to the wrong outcome>
- Code: <the relevant lines, quoted>
- Expected: <what should happen, citing AGENTS.md if it says so>
- How to reproduce: <a test sketch, e.g. FakeCommandRunner events + FakeFileSystem,
  or a /bin/sh script in the style of ProcessCommandRunnerTests; or manual steps>
- Fix direction (optional): <one or two sentences, no patch>
```

End with **Checked, no bug found**: a short list of the areas from section 3 you examined
and found sound. It shows which parts of the code you covered.
