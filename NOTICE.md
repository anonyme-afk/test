# Third-party notices

This project is licensed under GPL-3.0 (see `LICENSE`). It reuses or studies
the following works. Each entry states what this repository actually does with
it, because "inspired by" and "links code" are very different obligations.

## Linked dependencies

- **swift-nio-ssh / SwiftNIO** — Apache-2.0; SSH transport and networking.
- **swift-crypto** — Apache-2.0; Ed25519 and ECDSA key material for SSH
  public-key authentication (it was already in the dependency graph through
  swift-nio-ssh; `TermuxCore` now imports it directly).
- **SwiftTerm** — MIT; terminal view and input event handling.
- **WasmKit** — MIT runtime; WASI module execution on Apple builds.
- **swift-system** — Apache-2.0; system interfaces used by WasmKit.
- **swift-argument-parser** — Apache-2.0 with Runtime Library Exception; WasmKit dependency.

The core in `Sources/TermuxCore` is original work. Full license and notice texts for the resolved Swift packages are bundled under `Docs/ThirdPartyLicenses` and are shown in the app’s Licences screen.

### Interface and documentation iconography

- **Apple SF Symbols**: system vector iconography used in `App/Views/` via `Image(systemName:)`.
- **Lucide Icons** (https://lucide.dev, **ISC** licence): vector SVG icons used in `scripts/make_screens.py` for the documentation screen renders in `Docs/screens/`.

## Dependency details

### SwiftTerm (linked; pinned to v1.21.0 for the Xcode 16 / Swift 6.0 baseline)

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

### WasmKit (linked on Apple platforms)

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

The app target bundles `LICENSE`, this notice, and the dependency license texts in `Docs/ThirdPartyLicenses`; the Licences screen displays them. Preserve these files and copyright notices in every app distribution. If any Termux source is ever vendored, preserve its notice and keep the whole app GPLv3.
