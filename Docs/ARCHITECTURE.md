# Architecture and feasibility analysis

Status: core with control flow, SSH exec plus interactive PTY sessions with password and public-key auth, SwiftTerm rendering/input, deep links and App Intents, and Apple-platform WASI integration implemented; iOS build and device validation still require a Mac.
Date: 2026-12-10.

This document answers the seven questions the brief asked for, with the
licence and capability facts checked against the upstream repositories.

---

## 1. How Termux is actually built

Termux is two projects that share a package namespace:

| Repository | Role | Licence |
| --- | --- | --- |
| `termux-app` | UI, terminal emulation, process host, plugins | GPLv3 **only** |
| `termux-packages` | Builds the whole Debian-style userland | GPLv3 |
| `proot-distro` | Installs full Linux distros into a PRoot root | GPLv3 |

Two modules inside `termux-app` are the exception: `terminal-view` and
`terminal-emulator` come from Android Terminal Emulator and are **Apache 2.0**.

The important structural fact is that Termux is a **thin app around a native
Linux userland**. The app itself does not implement `ls`, `grep` or `bash`. It
ships a bootstrap zip of real Android-arm binaries, unpacks them into
`$PREFIX`, and then does exactly one thing: `fork` + `exec` a shell, and wire
its stdin/stdout to a PTY that a `TerminalView` renders.

That is the reason a direct port is impossible. Every one of these steps is
available on Android and forbidden on iOS:

- `fork()`: blocked by the iOS sandbox.
- `execve()` of a file in the data container: blocked, plus code-signing
  enforcement refuses unsigned Mach-O.
- Executing a downloaded binary: against App Store guideline 2.5.2.
- `apt`-style package installation: needs executable bits in a writable
  directory, which the sandbox does not grant.

So the parts of Termux worth porting are the *design*, not the process model:
the profile/session abstraction, the terminal rendering, the file manager, and
the shell UX. The process model has to be replaced.

## 2. iOS execution environments compared

| Option | What runs | Fork/signals | Perf | App Store | Licence | Verdict |
| --- | --- | --- | --- | --- | --- | --- |
| **Bundled static shell** (`dash`, `busybox`) | Real POSIX shell | No `fork`; threads piped manually | Native | Accepted in principle, review risk on "is this an IDE/virtual machine" | GPLv2/3 | Second-phase, high effort |
| **ios_system** | ~100 BSD tools + `popen` emulation | No fork; thread-local stdio | Native | Shipped in a-Shell | BSD-3 | Best "real tools" path |
| **a-Shell** | ios_system + Wasm + Python | Same as above | Native | On the store | BSD-3 core | Reference implementation |
| **WasmKit** (Swift, in-process) | WASI modules | WASI subset, no processes | ~10-30x slower than native, no JIT needed | Interpreters are accepted | MIT | Best portable "run real programs" path |
| **WAMR** | WASI modules | Interpreter mode works | Comparable | Accepted | Apache-2.0 | iOS not in the documented platform list |
| **iSH** | Full Alpine Linux under x86 *emulation* | Emulated syscalls | Very slow | Shipped, with a custom licence covenant | GPLv3 + `LICENSE.IOS` | Too slow, too heavy, and the covenant is project-specific |
| **UTM SE** | Full VM | Real kernel | Slow, needs entitlements | Shipped | GPL | Out of scope |
| **Remote SSH** | Anything on a host you own | Real | Remote | Clean | n/a | **Required companion** |

Two corrections to common assumptions, verified:

- **No JIT on iOS.** WAMR's fast-interpreter and AOT modes are the only usable
  ones; its README does not list iOS as a supported platform at all, so it is
  not a dependency this project should take without a test.
- **`libghostty` does not list iOS.** Its documented targets are macOS, Linux,
  Windows and WebAssembly. Ghostty-on-iOS is not a supported embedding today.

## 3. Reusable vs replaceable

Reusable as-is:

- **SwiftTerm** (MIT): xterm-compatible VT parser, UIKit view, works on iOS.
  It is what a real glyph-grid terminal should be built on.
- **ios_system** (BSD-3): command implementations, if the project later wants
  `grep`, `sed`, `tar` with GNU-compatible behaviour.
- **WasmKit** (MIT): in-process WASI, pure Swift, embeddable, no JIT.

Needs replacement:

| Termux component | Replacement chosen | Why |
| --- | --- | --- |
| `fork`/`exec` shell host | In-process interpreter (`TermuxCore`) | Only option that always works |
| `$PREFIX` + apt | A `sh`-level command set + future Wasm packages | No executable bits |
| Android PTY | Deferred; stream callbacks now | Real PTY needs a spawned process |
| `TerminalView` (Apache-2.0) | SwiftTerm (MIT) | Better maintained, iOS-native |
| Background services | `BGProcessingTask` + snapshot/restore | iOS gives no daemon |
| `proot-distro` | Remote profiles | A real Linux userland needs a host |

## 4. Proposed architecture

```
┌──────────────────────────────── iOS app (SwiftUI) ─────────────────────────────┐
│  Home │ Terminal │ Profiles │ Files │ Sessions │ Settings                      │
│                                                                               │
│  AppModel  ──owns──►  sessions[], profiles[], theme, sandbox root              │
└───────────────┬───────────────────────────────────────────────┬───────────────┘
                │                                               │
        ┌───────▼────────┐                            ┌─────────▼──────────┐
        │  TermuxCore    │  (portable, no UIKit)      │  ProfileLauncher   │
        │                │                            │  validates + env   │
        │ Tokenizer      │                            └─────────┬──────────┘
        │ Parser         │                                      │
        │ Interpreter    │◄────────────── backends ─────────────┘
        │ Session        │        ┌──────────┬──────────┬─────────────┐
        │ FileSystem     │        │ builtin  │  wasm    │  remote     │
        │ 57 commands    │        │ in-proc  │ WasmKit  │ SSH         │
        └───────┬────────┘        └──────────┴──────────┴─────────────┘
                │
        ┌───────▼────────┐
        │  SessionStore  │  atomic JSON: profiles.json, sessions/<uuid>.json
        └────────────────┘
```

Design rules that came out of the research:

1. **The shell core never imports UIKit.** That is what makes it testable on
   Linux CI and on this Windows machine, and it is why the same code runs
   unchanged on iOS and macOS.
2. **Profiles are data, not code.** Plain JSON, every field optional with a
   default, unknown keys preserved, secrets referenced by `keychain:` id.
3. **Backends are capability-gated.** `BackendCapability` reports what the
   device can really do. The app never shows a "launch" button for an engine
   that is not compiled in.
4. **Everything persists atomically.** A suspension mid-write cannot corrupt
   the last good snapshot, which matters because iOS suspends without warning.
5. **The integrated shell is honest about its limits.** `sleep` refuses long
   waits, `ping` says it is a TCP probe, `yes` stops at 1000 lines. A command
   that cannot do the real thing says so instead of faking it.

## 5. Feasibility, stated plainly

| Capability | Feasible on stock iOS? | How much |
| --- | --- | --- |
| Interactive terminal with pipes, redirects, `&&`, `\|\|` | Yes | Implemented |
| 53 file/text/system commands | Yes | Implemented |
| Universal profile system, JSON in/out, secrets in Keychain | Yes | Implemented (Keychain wiring left to the app layer) |
| File manager over the sandbox | Yes | Implemented |
| Session persistence and restore after suspension | Yes | Implemented |
| Real `grep`/`sed`/`tar`/`git` with GNU flags | Partly | ios_system later, or Wasm builds |
| Python, Node, compilers | Partly | Wasm/WASI builds; no dynamic native libs |
| Real PTY, job control, `Ctrl-Z` | No | Needs `forkpty`, which iOS forbids |
| Running arbitrary Linux binaries | No | Needs emulation (iSH) or a remote host |
| `apt` package installation | No | Sandbox forbids executable bits |
| Unlimited background execution | No | `BGProcessingTask` gives minutes, not hours |
| App Store distribution | Yes, with care | Interpreters and bundled tools are accepted; downloaded native code is not |

The single most important sentence in this document: **on an iPhone, a real
POSIX process tree is not available, so "Termux" can only be reproduced as an
in-process shell plus optional remote execution plus optional Wasm.** Any
product that claims otherwise is either emulating (iSH, slow) or shipping a
jailbreak.

## 6. Background execution: what iOS actually allows

- The app is suspended within seconds of leaving the foreground. There is no
  daemon, no `nohup`, no process that survives.
- `BGAppRefreshTask` gets roughly 30 seconds per run, at the system's
  discretion.
- `BGProcessingTask` gets minutes, requires a charging/network/idle excuse,
  and still may never run.
- `beginBackgroundTask` buys about 30 extra seconds to finish what is already
  running.

Therefore the design is **snapshot, not daemon**: every command result is
appended to a persisted transcript as it is produced; on `scenePhase` change
the app writes all sessions; on relaunch it restores them. A command that was
interrupted is marked as such. Long tasks belong to a remote profile, where a
real process tree exists and `tmux`/`screen` can hold the session.

## 7. Roadmap

| Phase | Deliverable | State |
| --- | --- | --- |
| 1 | Research, licence audit, architecture | Done |
| 2 | Portable core: tokenizer, parser, control flow, interpreter, VFS, 72 commands | **Done, tested** |
| 3 | Profile system: model, validation, import/export, launcher | **Done, tested** |
| 4 | SwiftUI app: 6 sections, terminal, file manager, editor | **Done, not yet compiled on a Mac** |
| 5 | SwiftTerm terminal rendering and keyboard input | Implemented; shell is still line-oriented without a PTY |
| 6 | WasmKit WASI backend | Implemented for Apple platforms; needs iOS build/runtime verification |
| 7 | SSH via swift-nio-ssh | Password + pinned host key + exec implemented; key auth and PTY remain |
| 8 | Device testing, App Store compatibility pass | Needs hardware |

Windows verification covers portable core compilation and tests. The iOS app and Apple-only WasmKit dependency still need an Xcode build and device/simulator validation on macOS.

## 8. First prototype experiments

These are the experiments that would move confidence most, in order:

1. Build `TermuxCore` with `swift build` and run 158 unit and end-to-end tests. Proves the
   shell behaves.
2. Open the package in Xcode, add an iOS app target, build for the simulator.
   Proves the SwiftUI layer compiles.
3. Run `termux-shell -c "pipeline | chain"` and compare output with `bash`.
   Proves pipeline semantics.
4. Kill the app mid-command, relaunch, confirm the transcript and cwd survive.
   Proves the snapshot design.
5. Add WasmKit, run a real `hello.wasm`, measure startup. Proves the Wasm path.
6. Connect one SSH profile to a real host and run `tmux`. Proves the remote
   path and the long-running-task story.

## Sources

- Termux app: <https://github.com/termux/termux-app> (GPLv3 only; Apache-2.0
  for `terminal-view` and `terminal-emulator`)
- Termux packages: <https://github.com/termux/termux-packages>
- Termux PRoot: <https://github.com/termux/proot-distro>
- SwiftTerm: <https://github.com/migueldeicaza/SwiftTerm> (MIT)
- iSH: <https://github.com/ish-app/ish> (GPLv3 + `LICENSE.IOS` covenant)
- ios_system: <https://github.com/holzschu/ios_system> (BSD-3-Clause)
- a-Shell: <https://github.com/holzschu/a-shell>
- WasmKit: <https://github.com/swiftwasm/WasmKit> (MIT runtime)
- WAMR: <https://github.com/bytecodealliance/wasm-micro-runtime> (Apache-2.0)
