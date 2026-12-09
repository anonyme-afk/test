---
name: ai-agent-integration
description: Use when configuring Claude Code, Codex, OpenCode, Gemini CLI, Aider or another coding agent from inside a terminal app, especially with custom gateways. Covers the per-agent environment variables, which ones actually honour a base URL, and how to keep keys out of files.
---

# AI agent integration

## Why the profile model carries `extraEnvironment`
Because a release of an agent CLI will rename a variable. The app cannot ship
an update for every such rename. `api.extraEnvironment` and
`profile.environment` are the escape hatch, and both are plain JSON.
## Keys never touch disk
- The profile stores `keychain:<id>` only.
- At launch, resolve the id, inject into the environment dictionary, hand it
  to the backend, and drop the reference.
- Redact: before appending command output to the transcript, replace any known
  secret value with `[redacted]`. Agents echo their config on `--version` and
  `env`; without redaction the key lands in the saved session file.
## Gateway compatibility notes
- **Anthropic Messages API** gateways usually accept `x-api-key` plus
  `anthropic-version`. Some accept `Authorization: Bearer`. If a gateway needs
  a bearer token, `ANTHROPIC_AUTH_TOKEN` is the variable most CLIs read.
- **OpenAI Chat Completions**-compatible gateways need `baseURL` ending in
  `/v1` for most clients; adding it twice produces a 404 that looks like an
  auth failure. Test the exact URL with a plain GET before blaming the key.
- Preflight: a failed `curl $BASE/v1/models` (or the provider's equivalent)
  explains more than a stack trace from the agent. Build that check into the
  profile editor as a "Test connection" action.
## Running an agent on a phone
A local agent needs a shell, network and disk, which the integrated shell does
not provide. So an agent profile is a *remote* profile: SSH to a host, run
`claude` / `codex` / `opencode` there under `tmux`, and let the phone be a
terminal. That is the honest architecture and it is also the one that survives
the app being backgrounded, because the process lives on the host.
## Testing an integration
1. `env | grep -i <provider>` in the session, with secrets redacted, to prove
   the variables arrived.
2. A minimal one-shot prompt (`claude -p "say hi"`) before an interactive run.
3. A wrong-key run, to confirm the error surfaces in the terminal instead of
   hanging.
4. A kill mid-run, then a restore, to confirm the session file is intact.
