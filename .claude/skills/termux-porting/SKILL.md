---
name: termux-porting
description: Use when adapting Termux design or code to iOS, or when deciding what a Termux feature can become on a sandboxed iPhone. Covers the licence split, what fork/exec means here, and the concrete replacement for each Termux subsystem.
---

# Termux porting

## Subsystem by subsystem
| Termux does | iOS replacement in this project | Notes |
| --- | --- | --- |
| `fork`/`exec` shell | `ShellInterpreter` in process | Only always-available option |
| `$PREFIX` + `apt` | built-in command set, later Wasm packages | No executable bits |
| PTY | stream callbacks; real PTY only with a spawned process | Deferred |
| `TerminalView` | transcript view, or SwiftTerm | SwiftTerm is MIT, better |
| Background services | `BGProcessingTask` + snapshot/restore | No daemon on iOS |
| `proot-distro` | remote SSH profile | A real userland needs a host |
| Bootstrap zip | seeded profile JSON | Profiles are the analogue |
## Translating user expectations
When a user asks "can it run `nmap`?", the honest answer is a three-way split:
1. **Built in** if the command is pure text/filesystem work.
2. **Wasm** if the tool has a WASI build.
3. **Remote** for everything else, and say so.
Never answer with "it works" and then show a mock. The credibility of the whole
product rests on the terminal not lying.
## Porting checklist
- [ ] Identify whether the Termux feature is UI (portable), process (not
      portable) or package (needs Wasm or a host).
- [ ] Check the licence of the exact file, not the repository. `terminal-view`
      is the exception inside the GPLv3 repo.
- [ ] Preserve copyright notices and keep a `NOTICE`/Licences screen.
- [ ] Replace absolute Android paths (`/data/data/com.termux/files/usr/...`)
      with `FileManager` URLs; never hardcode `/`.
- [ ] Assume the container root changes between installs and between
      simulator and device.
- [ ] Re-test anything that depended on `SIGCHLD`, `waitpid`, or job control:
      none of it exists.
## Things that look portable and are not
- `posix_spawn` compiles on iOS and fails at runtime with `EPERM`.
- `Process`/`NSTask` is macOS-only; the compiler will stop you, the runtime
  will not.
- `forkpty` headers exist; the call is unavailable.
- Simulator behaviour is not evidence: the simulator shares the macOS sandbox
  and will happily run things a device refuses.
