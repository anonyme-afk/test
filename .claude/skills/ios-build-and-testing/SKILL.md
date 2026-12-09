---
name: ios-build-and-testing
description: Use when setting up, running or debugging the build of this project, on macOS with Xcode, in CI, or on a Windows or Linux host without Swift. Covers the SwiftPM core, the Xcode app target, simulator testing and the CI matrix.
---

# iOS build and testing

## App, macOS
The SwiftUI sources are in `App/` but there is no app target in
`Package.swift`, because an iOS app target needs Xcode. Setup:
1. `xcode-select --install` for the command line tools, then install Xcode.
2. `sudo xcodebuild -license accept`
3. `xcodebuild -downloadPlatform iOS` for a simulator runtime.
4. In Xcode: File > New > Target > App, iOS, SwiftUI, name `Toish`.
5. Add `App/` files to the target; add `TermuxCore` as a package dependency
   from the local path.
6. Set the deployment target to iOS 17, add a Keychain sharing entitlement,
   set a development team.
7. Build for a simulator, then for a device.
Command-line equivalents:
```bash
xcodebuild -scheme Toish -destination 'platform=iOS Simulator,name=iPhone 16' build
xcodebuild -scheme Toish -destination 'platform=iOS Simulator,name=iPhone 16' test
```
## What cannot be built on Windows or Linux
- The iOS app target: no Xcode.
- The simulator: does not exist off macOS.
- Code signing and device install.
- SwiftTerm's UIKit view (compiles, cannot be run).
On Windows, Swift itself is installable but needs Visual Studio's MSVC toolset
and a matching Windows SDK. That is a several-gigabyte install and it needs an
elevated shell; if it is not worth it, use CI.
## CI
`.github/workflows/ci.yml` runs the core tests on macOS and Ubuntu on every
push. macOS is the runner that can also prove the app compiles once the Xcode
target exists. Prefer `swift test` over a full Xcode build in the fast job:
it is minutes faster and covers the logic that actually breaks.
## Test strategy
- **Unit**: path resolution, tokenizer, parser, filesystem, profile decoding.
  No UI, no device.
- **Integration**: `ShellSession.run` end to end, asserting transcript text and
  exit codes.
- **UI**: only after the app target exists; SwiftUI has few reliable hooks, so
  test the model instead and keep views thin.
- **Device-only**: background/restore, Keychain, anything about positions and
  fonts.
## Common failures
| Symptom | Cause | Fix |
| --- | --- | --- |
| `no such module 'TermuxCore'` | app target missing the package dependency | add local package by path |
| Simulator not listed | no runtime downloaded | `xcodebuild -downloadPlatform iOS` |
| `Signing requires a development team` | unset | select a team, or build for simulator |
| Tests pass locally, fail in CI | locale or path assumptions | use `PathResolver`, never hardcode `/tmp` |
| `swift build` slow on Windows | antivirus scanning the build dir | exclude `.build` |
