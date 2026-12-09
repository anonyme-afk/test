---
name: ios-background-execution
description: Use when a feature must keep working while the app is backgrounded, locked or suspended, or when designing session recovery for a long-running task. States the real iOS budget and the snapshot architecture that survives it.
---

# iOS background execution

## Atomic writes are mandatory
iOS suspends at an arbitrary instruction boundary. A half-written JSON file on
relaunch is the normal outcome of a naive `write`. Write to a temporary file
and replace, or use `Data.write(options: .atomic)`, which this project does.
## When a task genuinely must outlive the app
Three honest options, in order of preference:
1. **Remote execution.** SSH to a host the user owns and run the command under
   `tmux` or `screen`. This is the only way to get a persistent process tree,
   and it is what the `remote` backend exists for.
2. **Resumable work.** Split the job into chunks that checkpoint to disk, and
   continue from the last checkpoint on next launch. Works for builds, not for
   interactive agents.
3. **`BGProcessingTask` for opportunistic progress.** Register it, hope the
   system runs it, and design as if it never will.
What you must not do: promise the user that their task "keeps running". Show
the state it is really in: running, suspended, or interrupted at N% with the
checkpoint available.
## Restoring a session correctly
Store: id, title, working directory, environment, history, transcript,
last exit code, status, timestamps. Do not store file contents; they live in
the sandbox and survive independently.
On restore, validate the working directory still exists before `cd`-ing into
it; a user may have deleted it from the Files app while the app was closed.
## Testing
- Background the app with a half-finished write and confirm the previous good
  snapshot still loads.
- Delete the session's working directory while suspended, then resume; expect
  a fallback to home, not a crash.
- Force-quit from the app switcher; expect restore to show the transcript up
  to the last persisted command.
## Anti-patterns
- Audio session kept alive "to stay running": a review rejection waiting to
  happen.
- Polling a network endpoint every 30 s in a background task: battery and
  review risk.
- A singleton holding live sessions with no disk mirror: everything lost on
  jetsam.
