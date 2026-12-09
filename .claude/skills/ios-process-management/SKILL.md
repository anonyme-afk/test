---
name: ios-process-management
description: Use when designing execution, spawning, piping or cancellation in an iOS app, or when something that works on macOS fails on device. Explains exactly which process primitives exist on iOS and which fail at runtime.
---

# iOS process management

## Streaming output without a PTY
When there is no child process, "stdout" is a closure:
```swift
public struct ShellIO {
    public var stdout: (String) -> Void
    public var stderr: (String) -> Void
    public var stdin: () -> String?
}
```
Pipelines then chaining is a loop that captures stdout of stage *n* and feeds
it as stdin to stage *n+1*. This is what `ShellInterpreter.runPipeline` does,
and it is why pipelines work with no kernel involved.
## Cancellation
A command that runs on a background `Task` must check cancellation at loop
boundaries. A pure-Swift command that loops forever (`yes`, a `find` on a huge
tree) otherwise cannot be stopped, because there is no signal to send.
```swift
for item in items {
    try Task.checkCancellation()
    ...
}
```
## Memory and CPU limits
iOS jetsam kills apps that exceed a per-app memory ceiling that varies by
device (a few hundred MB on older phones). For shell work that means:
- Bound every buffer: transcript entries, scrollback, file reads.
- Never `Data(contentsOf:)` a file without checking its size first.
- Stream long command output rather than accumulating one string.
## Testing
- Unit test the stream closures directly with no device.
- Test cancellation by starting a long command and cancelling after 10 ms.
- Test that a missing backend produces a typed error, not a crash.
- Only on a device: verify that nothing in the app calls `posix_spawn`.
  A grep in CI is cheaper: fail the build if `posix_spawn` or `fork(` appears
  outside an `#if os(macOS)` block.
