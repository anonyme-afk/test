# Third-party notices

This project is licensed under GPL-3.0 (see `LICENSE`). It reuses or studies
the following works. Each entry states what this repository actually does with
it, because "inspired by" and "links code" are very different obligations.

## Linked at build time

None yet. The core in `Sources/TermuxCore` is original work.

### Interface and documentation iconography

- **Apple SF Symbols**: system vector iconography used in `App/Views/` via `Image(systemName:)`.
- **Lucide Icons** (https://lucide.dev, **ISC** licence): vector SVG icons used in `scripts/make_screens.py` for the documentation screen renders in `Docs/screens/`.

## Planned dependencies (not yet linked)

### SwiftTerm

- URL: https://github.com/migueldeicaza/SwiftTerm
- Licence: MIT
- Copyright: Miguel de Icaza (2019-2026), the xterm.js authors (2017-2019),
  SourceLair Private Company (2014-2016), Christopher Jeffrey (2012-2013),
  Ryan L McIntyre (2016, Powerline Extra Symbols flame silhouette).
- Condition: retain this notice in all copies or substantial portions.
- Use: terminal rendering.

### ios_system

- URL: https://github.com/holzschu/ios_system
- Licence: BSD-3-Clause, copyright Nicolas Holzschuch and contributors.
  Bundled tools carry their own licences (curl MIT/X, lua MIT, Python
  licence, libssh2 BSD-3, TeX components GPL).
- Use: optional backend for BSD-compatible Unix tools.

### WasmKit

- URL: https://github.com/swiftwasm/WasmKit
- Licence: MIT for the runtime; Apache-2.0 with Runtime Library Exception for
  `GDBRemoteProtocol` and `WasmKitGDBHandler` (copyright 2025 Apple Inc.).
- Use: optional WebAssembly backend.

## Studied as a functional reference, no code linked

### Termux (`termux-app`, `termux-packages`, `proot-distro`)

- URL: https://github.com/termux/termux-app
- Licence: GPLv3 **only**. Exceptions: `terminal-view` and
  `terminal-emulator` are Apache-2.0 (derived from Android Terminal Emulator);
  `termux-shared` has its own additional exceptions in
  `termux-shared/LICENSE.md`.
- Relationship: Termux defines the feature set and the UX this project aims
  for. No Termux source file is copied into this repository. The name "Termux"
  belongs to the Termux project; this application is independent and not
  endorsed by it.

### iSH

- URL: https://github.com/ish-app/ish
- Licence: GPLv3, with newer contributions additionally available under GPLv2
  for linking with Linux and QEMU. `LICENSE.IOS` adds a covenant not to
  enforce the GPL conflict with App Store terms, conditional on normal GPL
  compliance and shipping source plus licence text.
- Relationship: studied for its syscall-translation approach. Not linked, and
  not copied: this project does not emulate a CPU.

### a-Shell

- URL: https://github.com/holzschu/a-shell
- Licence: the application licence is not stated on its README; its bundled
  components are Apache-2.0 (Pico) and BSD-3-Clause (ios_system).
- Relationship: studied as a working example of an App Store shell.

### libghostty

- URL: https://github.com/ghostty-org/ghostty
- Licence: not confirmed for the `libghostty-vt` component at the time of
  writing.
- Relationship: not used. Its documented targets are macOS, Linux, Windows and
  WebAssembly; iOS is not listed.

## Attribution obligations for a release

Before publishing binaries:

1. Include this file and `LICENSE` in the app bundle and in the About screen.
2. For each linked dependency, copy its own licence text verbatim into the
   bundle, not a summary.
3. Keep copyright lines intact in any vendored source.
4. If any Termux source is ever vendored, the whole app must remain GPLv3, and
   the Termux notice must be preserved.
