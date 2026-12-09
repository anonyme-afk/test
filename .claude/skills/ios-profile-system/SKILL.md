---
name: ios-profile-system
description: Use when designing or extending the profile model, its JSON schema, the editor UI, import/export, or secret handling. Covers forward compatibility, validation rules and the keychain reference scheme.
---

# iOS profile system

## Secrets
- A profile never contains a credential. It contains `keychain:<id>`.
- `ProfileValidator.isLikelySecret` rejects obvious keys (`sk-`, `ghp_`,
  `AIza`, or a 32+ char unbroken token) so a hand-edited file cannot leak one
  into iCloud backup or an export.
- At launch the app reads the keychain item and injects it into the child
  environment. It is never written to the session transcript: redact known
  secret values before appending output.
- Keychain items use `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` so a
  restored backup on another device does not carry the secret.
## Import and export
- Import accepts a single object or an array. `SessionStore.importProfiles`
  tries the array first, then the object.
- On import: new id, `isBuiltin = false`, and rename on name collision rather
  than silently overwriting.
- Export is pretty-printed, sorted keys, without escaped slashes, so a user can
  read and diff it.
- Use `.fileImporter` / `.fileExporter` with `UTType.json` and remember
  `startAccessingSecurityScopedResource` / `stopAccessing...` around the read.
## Validation, and where it runs
Run `ProfileValidator.issues(for:among:)` in three places:
1. The editor, live, to disable Save and show every problem at once.
2. The launcher, so an imported file with a bad field fails with a readable
   error instead of a crash.
3. Tests, over all seeded profiles, as a regression guard.
Rules worth keeping: non-empty name, command required unless remote, working
directory absolute or `~`-prefixed, a host for remote profiles, port in range,
no duplicate names.
## Editor UX
- Two modes over one model: a form and a raw JSON `TextEditor`. "Edit as code"
  is a promise; keep both paths writing the same `Profile`.
- Applying JSON must preserve the id from the open editor, or the save becomes
  a create.
- Show the environment as an editable key/value list plus an explicit hint that
  secrets belong in the Keychain.
## Testing
- Decode a minimal `{"name":"X"}` and assert every default.
- Decode with an unknown key and assert success.
- Encode and decode a fully populated profile and compare field by field.
- Assert every seeded profile passes validation (this catches a sample that
  drifts from the schema).
