---
name: posix-environment-engineering
description: Use when implementing shell semantics in Swift, or when a command needs to behave like its POSIX namesake. Covers path resolution, quoting, redirection, exit codes and the specific divergences this project accepts.
---

# POSIX environment engineering

## Exit codes
| Code | Meaning |
| --- | --- |
| 0 | success |
| 1 | general failure |
| 2 | shell usage / syntax error |
| 127 | command not found |
| 130 | interrupted by Ctrl-C (only meaningful with a real PTY) |
`grep` returning 1 for "no match" is not an error; `&&` chains depend on it.
## Redirection
- Apply `<`, `>`, `>>` by swapping the `ShellIO` closures for the duration of
  one command, then restoring. Do not special-case inside commands.
- Output redirection must still write when the command fails partway, which is
  why the redirect buffer is flushed in both the success and error paths.
- `2>` is not implemented; if you add it, do it in the same swap layer.
## Pipelines
Each stage is a separate `ShellContext` with a captured stdout that becomes the
next stage's stdin. **The environment object must be shared by reference across
stages**, otherwise `export A=1 | export B=2` loses `B`. This project uses a
`ShellEnvironment` class for exactly that reason; a value-type dictionary
silently broke it once.
## Builtin behaviour worth matching
- `cd -` swaps `PWD` and `OLDPWD` and prints the new directory.
- `export` with no arguments prints the environment.
- `alias` with no arguments lists aliases in sorted order.
- `source` runs in the *caller's* context so `cd` inside it sticks.
- `exit N` stops the rest of the line: `exit 3; echo hi` must not print `hi`.
## Honesty rules for commands that cannot match
If a command cannot do the real thing, it must say so:
- `sleep 60` in a single-threaded shell: refuse, explain, suggest a remote
  profile.
- `ping`: it is TCP/443 reachability, not ICMP. Name it.
- `yes`: bounded. Announce the truncation on stderr.
A terminal that lies about what it did is worse than one that refuses.
## Testing strategy
Golden tests on stdout strings, plus exit-code assertions. For every command:
one success case, one missing-file case, one wrong-argument case. Keep tests in
the portable core, not in the UI, so they run on any host with Swift.
