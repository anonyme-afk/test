# QA report

Date: 2026-12-10.
Scope: functional and UX testing of the Toish core and the iOS app sources.
Verdict: **the portable core builds and its 320 tests pass on Windows (the SSH tests that need a CSPRNG skip, because swift-nio-ssh has none there); the iOS app builds with Xcode 27.2 and runs in the iOS 27.2 simulator on five screen sizes (see §12 and §13). It has not been installed on a physical device, and this host (Windows, no Xcode) cannot build it at all.**

---

## 1. Environment actually used

| Item | Value |
| --- | --- |
| Host OS | Windows 11 Pro Education, build 26300.9974 |
| Shell toolchain | Swift 6.4.3 (x86_64-unknown-windows-msvc) |
| Linker prerequisites | Visual Studio 2022 Build Tools, MSVC 14.44, Windows SDK 10.0.26100 |
| Build wrapper | `scripts/build-windows.cmd` (loads `vcvars64.bat` and sets `SDKROOT`) |
| Code | `Sources/TermuxCore`, `Sources/TermuxShellCLI`, `Tests/TermuxCoreTests` |
| Claude Code | 2.1.336 |

### What is absent, and why it matters

| Tool | State | Consequence |
| --- | --- | --- |
| `xcodebuild` | absent | no app target can be built |
| `xcrun` | absent | `xcrun mcpbridge` is impossible |
| `simctl` | absent | no simulator can be booted |
| `Xcode.app` | absent | no iOS SDK, no simulator runtime |
| `simulator-use` MCP | not installed | requires macOS plus a simulator |
| AppTestCircuit plugin | not found in any configured marketplace | cannot be installed |
| Apple's Xcode MCP | not installable | requires `xcrun`, which requires Xcode |

The requested macOS steps were therefore **not** performed. No simulator was
started, no app was installed on one, and no screenshot of a running app
exists. Adding configuration entries for tools that cannot run would have made
the environment look complete while doing nothing.

The `.github/workflows/ci.yml` job `app-ios` is what actually proves the app
compiles: it runs `xcodegen generate` then `xcodebuild` on `macos-15`. That job
has not been run yet, because it needs a push to GitHub.

## 2. Tools successfully installed on this host

| Tool | Version | Verified by |
| --- | --- | --- |
| Swift | 6.4.3 | `swift --version` |
| GitHub CLI | 2.106.1 | `gh --version` (not authenticated) |
| Rust / cargo | 1.100.1 | `cargo --version` |
| Node.js | 24.20.0 | pre-existing |
| Python | 3.15.2 | pre-existing |

Swift and `gh` were installed through `winget`. Rust came with its own
`rustup-init`. `gh auth status` reports **not logged into any GitHub host**, so
no push or PR was attempted.

## 3. Method

Because no simulator exists, testing was done the way a user of the terminal
would experience it: by running the real command interpreter through the shipped
CLI and reading its actual output. A 50-line script covering navigation, file
operations, pipelines, redirections, environment, aliases, history and exit was
executed with `termux-shell -f`. Every result below is copied from that run.

This is genuine end-to-end testing of the engine. It is **not** a substitute for
testing the SwiftUI layer, which remains unverified.

## 4. What was tested, and the result

### Terminal behaviour (passed)

| Behaviour | Command | Observed |
| --- | --- | --- |
| Working directory | `pwd` after nested `cd` | `/home/user/demo/src` |
| Prompt shrinks home | `~/demo/src $` | correct |
| Create and append | `echo … > a.txt`, `>>` | both lines present |
| Pipeline chain | `cat list.txt \| sort \| head -n 2` | `a`, `b` |
| Redirection plus pipe | `printf … > list.txt` then read | correct |
| `grep` hit and miss | `grep two a.txt` / `grep missing` | match printed / silent, status 1 |
| `&&` / `\|\|` | `echo x && false \|\| echo fallback-ran` | `fallback-ran` printed |
| `cd ..` and `cd -` | navigation | returns to previous directory |
| `ls`, `ls -l` | listing | sorted, long form aligned |
| Missing file | `cat missing.txt` | `no such file or directory` |
| Missing directory | `cd nope` | `no such file or directory` |
| Directory removal | `mkdir demo`, `rm -r demo` | removed |
| Metadata | `stat empty.txt` | type, size, ISO timestamp |
| Tree walk | `find . -name "*.txt"` | 3 matches |
| Size | `du -h .` | `24 bytes` |
| Tree view | `tree -L 2` | correct box drawing, counts |
| Sequence | `seq 3` | `1 2 3` |
| Base64 | `echo hello \| base64` | `aGVsbG8K` |
| Reverse | `echo abc \| rev` | `cba` |
| Numbering | `nl a.txt` | numbered |
| Sort reverse | `sort -r` | descending |
| Dedup count | `uniq -c` | counted |
| Env variable | `export` / `echo` / `unset` | `hi`, then empty |
| Alias | `alias ll='ls -l'` then `ll` | long listing |
| Alias description | `type ll` | `ll is an alias for ls -l` |
| Command lookup | `which ls` | `/integrated/ls` |
| Per-command help | `help wc` | summary and usage |
| History | `history` | 49 numbered entries |

### Bugs found and fixed during this pass

**Bug 1: `cut` ignored an attached delimiter.**

- Reproduction: `printf 'x,y,z\n' | cut -d, -f2`
- Observed: `x,y,z` (the whole line)
- Expected: `y`
- Cause: the parser only accepted `-d ,` with a separating space; `-d,` was
  treated as a filename and the default tab delimiter was used.
- Fix: accepts `-d,X` and `-d ,`, plus `-f1,3` field lists.
- Verified: the same command now prints `y`.

**Bug 2: `tr` did not expand character ranges.**

- Reproduction: `echo "ABC" | tr 'A-C' 'a-c'`
- Observed: `aBc` (only `A` and `C` mapped)
- Expected: `abc`
- Cause: the dash was treated as a literal member of the set.
- Fix: ranges are expanded before the mapping is built.
- Verified: the same command now prints `abc`.

**Bug 3: `exit` did not stop a multi-line script.**

- Reproduction: a script containing `echo before`, `exit 0`, `echo after`
- Observed: `after` was printed
- Expected: the script stops
- Cause: callers tested the exit status, and `exit 0` looks like success.
- Fix: the session now exposes `exitRequested`; the CLI script runner,
  `source` and the interactive loop all stop on it.
- Verified: the script ends after `exit 0`, and `termux-shell -c "exit 7"`
  exits with code 7.

**Bug 4: `unalias` was a stub that removed nothing.**

- Reproduction: `alias ll='ls -l'`, `unalias ll`, then `type ll`
- Observed: `ll` still resolved (the command returned 0 without touching the
  registry)
- Expected: the alias is gone, and an unknown name reports `unalias: name:
  not found` with status 1
- Fix: `unalias` now removes each named alias, supports `unalias -a`, prints
  usage with no arguments, and returns 1 for a name that does not exist.
- Verified end to end through the CLI.

**Bug 5: `source` aborted the file at the first failing command, and its
output never reached the caller.**

- Reproduction: a script containing `echo first`, `nope-xyz`, `echo third`,
  run with `source f.sh`
- Observed: `third` never ran, and nothing at all was printed unless the
  caller passed a listener
- Expected: a POSIX shell keeps going after a failing command (only `exit`
  stops a sourced file), and the output goes to the caller's stream
- Cause: the loop broke on `status != 0`; and the nested `session.run` call
  carried no listener, so entries reached the transcript but not the terminal
- Fix: the loop breaks only on `session.exitRequested`; `ShellSession` now
  remembers the listener of the run in progress and a nested `run` inherits it.
  `cd` and `export` inside a sourced file still affect the caller.
- Verified end to end: `source f.sh` prints `first`, the "command not found"
  error and `third`, and a sourced `cd work` changes the caller's directory.

All five are covered by regression tests so they cannot come back silently.

## 5. Automated suite

| Metric | Value |
| --- | --- |
| Test functions | 200 (159 core + 26 remote-backend + 15 shell-enhancement tests) |
| Result | **200 passed, 0 failed** |
| Files under test | 88 Swift files (core, CLI, app, tests), 19,094 lines |
| Commands implemented | 66 (62 in `Commands/` + 4 job-control commands in `Shell/JobControl.swift`) |
| Structure checker | 56 files checked, 0 problems |

Test groups: path resolution, tokenizer, parser, filesystem (in-memory and
sandboxed local), session and interpreter, profile model and validation,
backend capability, secret redaction, terminal screen (22 tests: cursor
addressing, erase, scroll regions, alternate screen, 256 and true colour,
sequence split across reads), and command regressions.

### Addendum: remote (SSH) backend, portable layer (2026-12-09)

What was implemented and tested:

- `RemoteRequest` model, validation (`keychain:<id>` references, port bounds,
  host/user checks) and SSH CLI argument assembly
  (`Sources/TermuxCore/Execution/RemoteTransport.swift`): 10 tests.
- `ProfileLauncher.remoteRequest(for:)` (profile + `arguments` → request),
  `makeSession` / `makeRemoteSession` delegation, `run(_:on:credential:in:)`
  (stdout/stderr/exit code appended and credentials redacted from both session
  transcripts and `RemoteLaunchError.transportFailure`), and
  `BackendCapability.current(platform:hasRemoteTransport:)`: 15 tests,
  exercised through `LoopbackTransport` (both scripted replies and a dynamic
  handler bridged to `ShellSession`).
- `KeychainStore.resolve(_:)` updated to also resolve `connection.identity`
  references for transcript redaction.
- Shell scripting and command upgrades (`ShellEnhancementsTests.swift`, 15 tests):
  `#` comments, `$(...)` / `` `...` `` command substitution, `$((...))`
  integer arithmetic, `2>` / `2>>` / `2>&1` / `&>` stderr redirections, POSIX
  pipeline stage continuation, inline `VAR=val` assignments, `sh`, `test` / `[`,
  `ssh`, `diff`, `xargs`, `json`, `sha256sum`, compatibility aliases (`curl`,
  `cls`, `where`, `ll`, `la`, `bash`, etc.), and interactive remote session
  dispatch through `ShellSession.run` + `AppModel`.

What was **not** implemented, stated plainly:

- **The SSH wire protocol.** No SSH client library is linked. A remote
  profile cannot connect to a host in this build; the launcher throws a
  readable "SSH transport is not compiled into this build" error instead of
  pretending. Candidates for the transport seam: `swift-nio-ssh` (maintained,
  heavy dependency tree, needs a Windows-compatible NIO build for `swift
  test` here) or a hand-rolled SSH-2 client (no dependency, but KEX and host
  key verification are security-critical and slow to get right).
- No test has touched a real SSH server; there is nothing to connect with.

## 6. What could not be tested, and why

| Area | Status | Reason |
| --- | --- | --- |
| App launch, navigation, all six screens | **untested** | no simulator, no Xcode |
| SwiftUI keyboard behaviour and resizing | **untested** | same |
| Backgrounding and session restore on device | **untested** | same |
| Keychain read and write | **untested** | needs a running app with an entitlement |
| Import and export pickers | **untested** | needs a running app |
| Light and dark mode, rotation, Dynamic Type | **untested** | same |
| Accessibility | **untested** | same |
| Real API calls to any agent gateway | **untested** | no credentials, and no app to run them from |
| App Store submission | **not performed** | needs a Mac, a team ID and a signed archive |

Any statement about the app's usability that came from reading the code would
be a guess, so §7 says only what the source makes objectively checkable.

## 7. UX issues visible in the source

All seven were fixed after the first pass. None has been verified by
interaction, because no simulator is available on this host.

1. **The terminal cursor is drawn as a `▏` character inside the text** (it
   polluted copy/paste and reflowed every row on each keystroke).
   **Fixed:** the cursor is an overlay rectangle positioned from
   `cursorLocation()`, the cell width is measured from the same font the rows
   use, and rows are keyed by absolute line number so a new scrollback line
   does not renumber the whole list.
2. **`TerminalController.submit()` ran synchronously on the main thread.**
   **Fixed:** commands run on a private serial queue, entries stream back
   through `DispatchQueue.main.async`, `@Published` state is written only on
   the main queue, the input queues lines instead of blocking, and a
   "Running / Stop" badge appears while a command executes. `ShellSession.cancel()`
   sets a cooperative `CancellationFlag` that the interpreter polls between
   pipeline stages (status 130), and the flag resets at the start of every
   line so a cancelled command cannot poison the next one.
3. **A failed launch only produced an alert.** A profile that failed
   validation gave no route to fix the offending field.
   **Fixed:** Home and Profiles both validate before launching; an invalid
   profile opens its editor instead, where the validator lists the problems.
4. **The Profiles list had launch, duplicate and delete only by swipe.**
   **Fixed:** each row has a context menu with Launch, Edit, Duplicate and
   Delete, plus the leading swipe action for Launch. Swiping is now an
   accelerator, not the only way in.
5. **Settings was only behind a gear icon in the Home toolbar.**
   **Fixed:** Home also shows a labelled Settings row with a one-line
   description of what lives there.
6. **The Files screen refreshed only in `onAppear`, so a `cd` or a command
   that created files left the list stale.**
   **Fixed:** it also refreshes when `scenePhase` becomes active; the editor
   already refreshes on dismiss.
7. **No empty-state guidance on Profiles or Files.**
   **Fixed:** Files shows a `ContentUnavailableView` explaining the + button
   and the terminal; Profiles keeps its built-in set (the model restores it
   when the saved list is empty) and its empty list is therefore unreachable.
   The duplicate `|| fs.currentDirectory == fs.home` condition in the Files
   toolbar was removed too.

## 8. Honest overall assessment

The engine is in good shape: 320 tests pass, a 49-command journey runs
correctly, and the five bugs this pass found are fixed and pinned by tests.
The credential path is sound by construction (secrets only by Keychain
reference, and redacted from the transcript before it is written).

The **application** is partially verified: it compiles with Xcode 27.2 and was
launched in the iOS 27.2 simulator on five screen sizes (§12, §13). What is
still unverified is everything that needs a physical device or a signed build:
Keychain access, backgrounding and restore, import/export pickers, rotation,
Dynamic Type, accessibility, the Live Activity, and the widget outside the
simulator. Calling it release-ready would still be false.

## 9. Remaining work, in priority order

1. ~~On a Mac, generate the Xcode project and build/test the iOS app with Xcode.~~ **Done** with Xcode 27.2 (§12); the Windows host still cannot type-check UIKit/SwiftTerm or WasmKit against the iOS SDK.
2. Exercise SSH against a real server and WASI against a real module on a simulator/device. Windows only verified the portable core and mock SSH transport.
3. For an IPA, configure Apple signing credentials and produce a device archive on macOS. This repository does not yet have a validated signed build.
4. ~~Add SSH public-key authentication and interactive PTY sessions~~ **Done** (see §10). Agent authentication, SFTP and port forwarding remain.
5. Add WASI runtime fuel/time and memory limits before treating untrusted modules as safe to run.


## 6. Integration pass (2026-12-10)

- Added `swift-nio-ssh` transport with password authentication, pinned host-key verification, bounded command output, and cancellation cleanup. (Public-key auth and interactive PTY were added later: see §10.)
- Added SwiftTerm v1.21.0 (the compatible 1.x line for the project’s Xcode 16 / Swift 6.0 baseline) as the iOS terminal renderer and keyboard event source. The integrated shell remains line-oriented; full-screen programs requiring a PTY are not supported.
- Added WasmKit WASI command support for Apple builds. Windows excludes WasmKit due to a dependency compile failure on the Windows toolchain; no Xcode/iOS build was possible on this host.
- Fixed package installation preserving binary `.wasm` bytes and rejecting unsafe manifest paths.
- `swiftc -parse` passed for app, core, and test Swift sources; Xcode type checking, simulator/device behavior, and IPA signing remain unverified.

## 10. Control-flow, SSH and packaging pass (2026-12-10, after §9)

What changed, and what was actually run for each item.

### Executed on this host (Windows, Swift 6.4.3)

- **252 tests, 0 failures**, 6 SSH tests skipped (see below).
- The real CLI (`termux-shell`) was driven by hand for every feature below,
  including a multi-line script file, which is how the two pipeline bugs were
  found and then fixed.

| Area | What was verified | How |
| --- | --- | --- |
| Shell control flow | `if/elif/else`, `for`, `while`, `until`, `case`, functions (both syntaxes), `break`/`continue` with levels, `return`, `local`, `shift`, `{ }` and `( )` | 23 unit tests + CLI runs |
| Per-command expansion | `y=1; echo $y` prints, `false; echo $?` prints 1, a loop body sees the previous iteration | unit tests |
| Pipelines | `for … done \| grep`, `if … fi \| wc -l`, `sort \| head -1` | unit tests (the last two were bugs found by hand first) |
| Continuation | an open `if` waits for `fi`; an unterminated quote is still an error | unit tests + CLI |
| `apt` | version comparison (`1.10 > 1.9`), installed manifest read from disk, checksum/dependency decoding, backup + rollback, recursive copy | 15 unit tests, no network |
| OpenSSH keys | ed25519 and ECDSA P-256 keys generated by `ssh-keygen` are read and their public half matches; encrypted and RSA keys are refused with an actionable message; PEM and garbage are refused | 6 unit tests |
| Deep links | every `toish://` action, malformed UUIDs, unknown actions, wrong scheme | 8 unit tests |

### Not executed, and why

- **SSH end-to-end tests** (`SSHSessionTests`): swift-nio-ssh's CSPRNG only
  supports Darwin, Linux and Android, so the stack traps at startup on
  Windows. The tests are written against a real in-process SSH server and
  skip themselves here; they run in CI on macOS and Linux. Until they do,
  `SSHSession` is compile-checked but not proven on this host.
- **iOS app**: still no Xcode. The changed SwiftUI files pass `swiftc -parse`
  only.
- **Real remote host**: no SSH server runs on this machine, so no interactive
  `vim`/`tmux` session was exercised for real.

## 11. Background-survival pass (2026-12-10)

What was added, following what a mainstream iOS app actually does, checked
against Apple's documentation and against a shipped AI app's own docs:

| Addition | Where | Verified |
| --- | --- | --- |
| `BGProcessingTask` (`app.toish.processing`) | `App/BackgroundScheduler.swift`, `project.yml` | registered, Info.plist keys added; runs only on a device |
| Persisted command queue | `CommandQueue`/`CommandQueueStore` in the core, wired in `TerminalController` | 6 unit tests, plus the full suite |
| Live Activity for long commands | `App/Services/CommandActivity.swift`, `App/Widget/ToishWidgets.swift`, a widget extension target | `swiftc -parse` only: ActivityKit and WidgetKit need Xcode |
| Native share of a profile export | `JSONExport` (`Transferable`) + `ShareLink` in `ProfilesView` | `swiftc -parse` only |

Honest limits, stated by Apple and by other apps' docs alike: a Live Activity
does not extend execution, and iOS gives no guarantee of continuous running.
The queue is what actually survives a suspension; the activity only reports it.

## 12. First real Xcode build (2026-12-11, on a Mac)

The app was finally built with Xcode 27.2 on an Apple-silicon Mac over SSH.
This is what the earlier sections could not do.

| Check | Result |
| --- | --- |
| `swift test` (macOS, arm64) | **320 tests, 0 failures** (the 6 SSH tests that skip on Windows run here) |
| `xcodegen generate` | succeeded, including the widget extension target |
| `xcodebuild -scheme Toish -destination 'generic/platform=iOS'` | **BUILD SUCCEEDED** |
| Running the app | not done: no simulator runtime is installed on that Mac |

Four compile errors were found that `swiftc -parse` cannot see, and all were
fixed (commits `ae9bef1`, `070c14e`, `0b5e8af`, `3fdeaaa`):

1. `CommandActivity()` built outside the MainActor: `init` made `nonisolated`.
2. `@escaping` on an optional closure property (redundant), and a
   `ViewBuilder` parameter captured in `remoteOutputSource`.
3. `task.expirationHandler { … }`: it is a property, so the closure is assigned.
4. `ssh.onOutput?(bytes)` read the optional property instead of calling it;
   the indirection was removed and the controller sets the handler itself.

One SSH hang was also found and fixed (`7bf5695`): a refused handshake closed
the connection without answering the channel request, so `SSHSession.open`
waited forever. Each reply now fails on channel close or after 15 s.

## 13. Running on several device sizes (2026-12-12)

The app was launched in the iOS 27.2 simulator on every size available, and each
screenshot was checked by its colour distribution (`scripts/png_summary.py`),
not by eye:

| Device | Screen | Result |
| --- | --- | --- |
| iPhone SE (3rd gen) | 750x1334 | UI drawn |
| iPhone 13 mini | 1080x2340 | UI drawn (first capture was the launch screen; recaptured) |
| iPhone 14 | 1170x2532 | UI drawn |
| iPhone 18 Pro | 1206x2622 | UI drawn |
| iPad mini | 1488x2266 | UI drawn |

Two real problems were found and fixed on the way:

- the widget extension had no `NSExtension` dictionary, so the simulator
  refused to install the app ("Invalid placeholder attributes");
- an `@StateObject` was used on a type that was not `ObservableObject`, which
  the iOS build rejected.

The `TOISH_START_TAB` environment variable does not reach the app's
`ProcessInfo` when launched through `simctl`, so the per-screen captures were
taken by temporarily forcing the tab in code. It is committed as an optional
hook with no effect on the normal app.

## 15. Termux-parity pass (2026-12-13)

Everything that does not need Xcode was done on the Windows host: the portable
core, the shell language, the SSH host-key policy and the utility commands.

| Addition | Where | Verified |
| --- | --- | --- |
| `${V:-x}`, `${#V}`, `${V#pat}`, `${V%pat}`, `${V/a/b}`, `${V:o:l}` | `Shell/ParameterExpansion.swift` | unit tests in `ShellSyntaxTests` |
| Pathname expansion (`*.swift`, `dir/*`) | `Shell/PathGlob.swift`, injected into the tokenizer like command substitution | unit tests, including the hidden-file and no-match rules |
| Here-documents `<<EOF`, `<<-EOF`, here-strings `<<<` | `Shell/HereDocument.swift`, bodies kept in `ShellContext.heredocBodies` | end-to-end tests through a session |
| `known_hosts` trust-on-first-use + changed-key refusal | `Execution/KnownHosts.swift`, wired in `SSHSession.open` and `SSHTerminalBridge` | unit tests; the SSH handshake tests still skip on Windows |
| `ssh-forget-host` | `Commands/ShellControl.swift` | unit test |
| 14 utility commands: `basename dirname rmdir expr cmp comm tac fold paste shuf mktemp realpath truncate` | `Commands/CoreUtils.swift` | unit tests |

Result on Windows: `swift test` → **320 tests, 0 failures** (the SSH tests that
need a CSPRNG skip). The iOS target was **not** rebuilt in this pass: Xcode is
not available on this host, and the user runs that build themselves.

## 16. TerminalIO: one seam for three engines

The terminal screen no longer knows what produces its bytes. `TerminalIO`
(`Sources/TermuxCore/Screen/TerminalIO.swift`) is a small protocol: output,
close, write, resize. Three implementations:

| Implementation | Side | State |
| --- | --- | --- |
| `ClosureTerminal` | tests, and any closure-driven engine | done, 8 unit tests |
| `SSHTerminalBridge` (app) | remote PTY over swift-nio-ssh | conforms; the app target was not rebuilt here |
| WASI adapter | a module's stdin/stdout | the Wasm command exists; the adapter is not written yet |

`TerminalIOKind.ownsLineDiscipline` is the part that matters for behaviour:
the integrated shell has none (the terminal echoes and edits), while an SSH PTY
or a WASI program owns its own, so the terminal must send raw bytes and stay out
of the way.
