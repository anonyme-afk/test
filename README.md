# Toish: a native terminal for iOS

A terminal and development environment for iPhone and iPad, written in Swift,
inspired by Termux.

**Toish** is a working title used in the code and the interface. It is not a
trademark claim, and this project is not affiliated with or endorsed by the
Termux project.

Status: **the engine is implemented, tested and passing; the SwiftUI app target
is written and syntactically valid but has not been built with Xcode yet**,
because no macOS machine was available. See [Verification](#verification) for
exactly what was and was not executed.

---

## Why this exists

Termux is a thin Android app around a native Linux userland. It unpacks real
arm64 binaries into `$PREFIX`, then does one thing: `fork` + `exec` a shell and
wire its streams to a PTY that a terminal view renders.

Every step of that is forbidden on iOS:

| Termux does | iOS says |
| --- | --- |
| `fork()` | blocked by the sandbox |
| `execve()` of a file in the data container | blocked, plus code signing refuses unsigned Mach-O |
| executes downloaded binaries | App Store guideline 2.5.2 |
| `apt install` | needs executable bits in a writable directory, which the sandbox does not grant |

So a direct port is impossible, and any product that claims otherwise is either
emulating (slow) or shipping something that will not survive review. What is
portable is the *design*: the session model, the profile system, the terminal
rendering and the shell UX. The process model has to be replaced.

Toish replaces it with an **in-process POSIX-like interpreter** written in
Swift. That is the honest core of this project.

## Screens

Five tabs plus a Settings sheet. These renders are **mockups of the real
layout, colours and copy taken from the SwiftUI sources** (`scripts/make_screens.py`
produces them), not screenshots: this project was built on a Windows host with
no Xcode and no simulator, so no real capture exists yet.

<table>
<tr>
<td align="center"><img src="Docs/screens/home.png" width="200"><br><sub><b>Home</b><br>quick start, engines, sessions</sub></td>
<td align="center"><img src="Docs/screens/terminal.png" width="200"><br><sub><b>Terminal</b><br>grid, live output, key bar</sub></td>
<td align="center"><img src="Docs/screens/profiles.png" width="200"><br><sub><b>Profiles</b><br>one-tap launch, any command</sub></td>
</tr>
<tr>
<td align="center"><img src="Docs/screens/files.png" width="200"><br><sub><b>Files</b><br>browse, preview, edit</sub></td>
<td align="center"><img src="Docs/screens/sessions.png" width="200"><br><sub><b>Sessions</b><br>restored after a relaunch</sub></td>
<td align="center"><sub>The terminal is a real VT grid:<br>cursor, scroll regions,<br>256-colour SGR, alternate<br>screen, and cursor-position<br>reports so a TUI does not hang.</sub></td>
</tr>
</table>

## What actually works

The engine is real, not a mock, and it is tested:

- A POSIX-like shell: `|`, `>`, `>>`, `<`, `2>`, `2>>`, `2>&1`, `&>`, `&&`,
  `||`, `;`, `&`, `#` comments, inline `VAR=val` assignments, `$VAR`, `${VAR}`,
  `$?`, `$((expr))` arithmetic, `$(cmd)` and `` `cmd` `` substitution, `~`,
  single/double quotes, aliases (including `cmd`/`bash` compatibility aliases:
  `dir`, `ll`, `la`, `copy`, `del`, `md`, `move`, `ren`, `cls`, `where`,
  `printenv`, `curl`, `bash`).
- **66 commands**, grouped:
  - files: `ls cat cp mv rm mkdir touch stat find du tree pwd cd sha256sum`
  - text: `echo printf wc head tail grep sed sort uniq cut tr rev tee nl base64 diff xargs json`
  - system: `uname whoami date env export unset history clear help type which
    sleep true false seq yes`
  - control: `sh test [ alias unalias source eval exit set jobs fg bg wait ssh`
  - package: `apt`
  - network: `http ping ipconfig`
- A sandboxed filesystem that refuses to leave its root.
- A session model with history, transcript, working directory, environment and
  **atomic** JSON persistence: a suspension mid-write cannot corrupt the last
  good state.
- A real VT screen: fixed grid, cursor, pending wrap, scroll regions, alternate
  screen, SGR with 16/256/true colour, device status reports so a TUI that asks
  where the cursor is does not hang.
- A universal profile system: any command, any arguments, any environment, any
  working directory, startup and shutdown scripts, terminal settings, API and
  connection settings. JSON in, JSON out. Secrets only by Keychain reference.
- Five tabs (Home, Terminal, Profiles, Files, Sessions) plus a Settings sheet,
  because iOS tops out at five.

## What does not work, and is not claimed

- **No `fork`, no real PTY.** iOS gives no process tree. Job control exists as
  its honest equivalent: `cmd &` registers a cooperative job (`jobs`, `fg`,
  `bg`, `wait`), but a foreground command cannot be frozen mid-run — to stop
  it, Ctrl-Z / Stop cancels it cooperatively at the next pipeline checkpoint.
- **`apt` installs script packages, not binaries.** Packages are JSON
  manifests over HTTPS whose files are shell scripts only; a manifest that
  references a binary is rejected before any download. Downloaded executables
  are forbidden on iOS (App Store 2.5.2), so this is by design, not a
  limitation to be fixed. The index is user-set: `apt set-index <https-url>`.
- **No unlimited background execution.** iOS suspends the app within seconds of
  leaving the foreground. Sessions are *snapshotted and restored*, not run as
  daemons. A timeout that outlives the app is a remote profile's job.
- The `wasm` and `external` backends are **declared and
  capability-gated but not implemented in this build**. The app reports what the
  device can really do and never offers a launch button for an engine it cannot
  run. (Wasm is the legitimate route to "native" third-party code on iOS.)
- **The `remote` (SSH) backend: the portable layer is implemented, the SSH
  wire protocol is not.** A remote profile's request model, validation,
  credential-reference handling (`keychain:<id>`, never a literal secret) and
  result plumbing (stdout/stderr/exit code into the session) are written and
  tested against a scripted transport. What is *not* in this build is a real
  SSH client: no library speaks the SSH protocol on the wire yet, so a remote
  profile cannot actually reach a host. Wiring one is a single
  `RemoteTransport` conformance (`Sources/TermuxCore/Execution/RemoteTransport.swift`);
  the candidates are `swift-nio-ssh` (maintained, big dependency tree) or a
  minimal hand-rolled SSH-2 client (small, but security-critical and slow to
  get right: KEX, host key verification, Ed25519/RSA signatures). Until one is
  linked, the launcher reports honestly that the transport is missing instead
  of failing with a socket timeout.
- A single long command cannot be interrupted mid-way: the interpreter is
  synchronous and checks a cooperative flag between pipeline stages. The UI says
  so, and labels the button accordingly rather than pretending otherwise.

## Architecture

```
┌──────────────────────────── iOS app (SwiftUI) ────────────────────────────────┐
│  Home │ Terminal │ Profiles │ Files │ Sessions        (Settings as a sheet)   │
│                                                                               │
│  AppModel ──owns──► sessions[], profiles[], theme, sandbox root               │
└──────────────┬────────────────────────────────────────────────┬───────────────┘
               │                                                │
       ┌───────▼────────┐                              ┌────────▼─────────┐
       │  TermuxCore    │  portable, no UIKit          │  ProfileLauncher │
       │                │                              │  validates + env │
       │ Tokenizer      │                              └────────┬─────────┘
       │ Parser         │                                       │
       │ Interpreter    │◄───────────── backends ───────────────┘
       │ Session        │      ┌──────────┬──────────┬─────────────┐
       │ FileSystem     │      │ builtin  │  wasm    │  remote     │
       │ 57 commands    │      │ in-proc  │ WasmKit  │  SSH        │
       └───────┬────────┘      └──────────┴──────────┴─────────────┘
               │
       ┌───────▼────────┐
       │  SessionStore  │  atomic JSON: profiles.json, sessions/<uuid>.json
       └────────────────┘
```

Five rules shaped it:

1. **The core never imports UIKit.** That is what makes it testable on Windows
   and Linux CI, and why the same code is meant to run unchanged on iOS and
   macOS.
2. **Profiles are data, not code.** Plain JSON, every field optional with a
   default, unknown keys preserved, secrets referenced by `keychain:` id.
3. **Backends are capability-gated.** `BackendCapability` reports what the device
   can actually do.
4. **Everything persists atomically.** iOS suspends without warning.
5. **The shell is honest about its limits.** `sleep` refuses long waits, `ping`
   says it is a TCP probe, `yes` stops at 1000 lines. A command that cannot do
   the real thing says so instead of faking it.

## Layout

```
Package.swift                 SwiftPM: TermuxCore (library) + termux-shell (CLI)
Sources/TermuxCore/           portable core, no UIKit
  Model/                      Profile, ProfileValidator, SampleProfiles
  Shell/                      tokenizer, parser, interpreter, filesystem, session
  Screen/                     TerminalScreen, the VT state machine
  Commands/                   the 62 builtins (plus 4 job-control commands in Shell/)
  Execution/                  BackendCapability, ProfileLauncher, RemoteTransport, RemoteLauncher
Sources/TermuxShellCLI/       headless driver for tests and CI
Tests/TermuxCoreTests/        198 unit and end-to-end tests
App/                          SwiftUI app (iOS target, built in Xcode)
  Views/                      Home, Terminal, Profiles, Editor, Files, Sessions
Docs/ARCHITECTURE.md          research, feasibility, roadmap
Docs/QA-REPORT.md             what was tested, what was not, and why
.claude/skills/               project-specific engineering notes
.github/workflows/ci.yml      macOS core + Linux core + iOS app + platform guard
```

## Build and test the core

The core has no Apple dependency, so it builds anywhere Swift does:

```bash
swift build
swift test
swift run termux-shell -c "printf 'b\na\n' > f | cat f | sort"
```

Measured on the development host (Windows 11, Swift 6.4.3, MSVC 14.44):
**198 tests, 0 failures**, 56 Swift files, 11,514 lines.

On Windows, Swift needs the MSVC environment and `SDKROOT` set, which is what
`scripts/build-windows.cmd` does; without them `swift build` fails at manifest
load with "unable to load standard library for target
'x86_64-unknown-windows-msvc'".

The same suite runs in CI on macOS and on Ubuntu.

## Build the app

The SwiftUI sources live in `App/`, and `project.yml` declares the Xcode project
and both targets, so the project is **generated** rather than hand-made:

```bash
brew install xcodegen
xcodegen generate
open Toish.xcodeproj
```

Or use the script, which picks a simulator that actually exists on the machine
instead of assuming a device name:

```bash
./scripts/build-ios.sh          # build for a simulator
./scripts/build-ios.sh test     # build and run the tests
./scripts/build-ios.sh device   # archive for signing
```

Set your development team in the target's Signing settings before archiving.
The CI job `app-ios` does the simulator build on every push with
`CODE_SIGNING_ALLOWED=NO`.

`App/PrivacyInfo.xcprivacy` is committed because App Store submission requires a
privacy manifest for the file-timestamp, disk-space and UserDefaults APIs the app
uses.

## Verification

This section exists because a project that cannot be run on the machine that
built it must say so.

**Executed and observed:**

- 198 unit and end-to-end tests, 0 failures (158 core/shell/profile/screen tests + 25 remote-backend tests + 15 shell-enhancement tests).
- A scripted journey through the real CLI covering navigation, file operations,
  pipelines, redirections, environment, aliases, history and `exit`.
- A structure checker over all 56 Swift files: no `fork`, no `posix_spawn`, no
  literal credential, every skill file well formed.

**Not executed, for lack of a Mac:**

- `xcodegen generate` and `xcodebuild`: the SwiftUI layer passes `swiftc -parse`
  (so it is syntactically valid) but has never been type-checked against the iOS
  SDK.
- App launch, navigation, keyboard behaviour, backgrounding and restore, Keychain
  access, import and export pickers, light/dark, rotation, Dynamic Type,
  accessibility.
- Real API calls to any agent gateway.
- App Store submission.

`Docs/QA-REPORT.md` records the full result, including the five bugs this pass
found (`cut` delimiter, `tr` ranges, `exit` propagation, `unalias` no-op, and
`source` aborting and dropping its output) and how each was fixed and pinned by a
test.

## Profiles

Profiles are plain JSON. A minimal one:

```json
{
  "name": "Claude Code",
  "icon": "sparkles",
  "kind": "agent",
  "backend": "remote",
  "command": "claude",
  "workingDirectory": "~/projects",
  "api": {
    "provider": "anthropic",
    "baseURL": "https://your-gateway.example",
    "apiKey": "keychain:claude-personal",
    "model": "claude-opus-5-5"
  }
}
```

Rules the model enforces:

- `apiKey` must be `keychain:<id>`. A literal secret is rejected by
  `ProfileValidator`, so a hand-edited file cannot leak a credential into a
  backup or an export.
- Unknown keys are preserved on round-trip, so a newer version's fields survive a
  save from an older one.
- Every field is optional with a default, so a two-line profile is valid.

Supported agents: Claude Code, Codex, OpenCode, Gemini CLI, Aider, and any custom
gateway that speaks an OpenAI-compatible or Anthropic-compatible API.

The app itself never holds a key: it stores `keychain:<id>` in the profile,
resolves it at launch, and redacts the resolved value out of the session
transcript before that transcript is written to disk.

## Licences

GPL-3.0 for this project. Third-party notices are in the app's Licences view and
in `NOTICE.md`.

| Project | Licence | Used how |
| --- | --- | --- |
| Termux (`termux-app`, `termux-packages`, `proot-distro`) | GPLv3 only, Apache-2.0 for `terminal-view` and `terminal-emulator` | functional reference, **no code linked** |
| SwiftTerm | MIT | planned renderer, not linked |
| iSH | GPLv3 + an additional iOS covenant | reference only, not linked |
| ios_system | BSD-3-Clause | optional backend candidate, not linked |
| WasmKit | MIT | optional backend candidate, not linked |
| WAMR | Apache-2.0 | evaluated, iOS not documented as supported |

Because this project is GPL-3.0 and Termux is GPLv3, the licences are compatible;
no Termux source is included, so no Termux copyright notice is reproduced.

## Roadmap

| Phase | Deliverable | State |
| --- | --- | --- |
| 1 | Research, licence audit, architecture | done |
| 2 | Portable core: tokenizer, parser, interpreter, VFS, 66 commands | done, tested |
| 3 | Profile system: model, validation, import/export, launcher | done, tested |
| 4 | SwiftUI app: five tabs, terminal, file manager, editor | written, never built |
| 5 | SwiftTerm rendering for full-screen programs | next |
| 6 | WasmKit backend | planned |
| 7 | SSH backend: portable layer done (tested); wire protocol needs a transport | in progress |
| 8 | Device testing and App Store compatibility pass | needs hardware |

## Contributing

The core is the part that can be worked on without a Mac, and it is where help
is most useful:

```bash
swift test                       # must stay green
python3 scripts/check_swift_structure.py
```

Two rules keep the project honest:

1. A command that cannot do the real thing must say so in its output, not fake
   success.
2. No test is reported as passing unless it was actually run.

## Name

The reference product is Termux, by the Termux project. This application is an
independent work and is not affiliated with or endorsed by it.
