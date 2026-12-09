---
name: ios-terminal-engineering
description: Use when building or debugging a terminal surface on iOS in Swift. Covers VT escape sequence handling, grid rendering, keyboard accessibility, scrollback, and the choice between a custom renderer and SwiftTerm.
---

# iOS terminal engineering

## Rendering invariants
1. One monospaced font, one size, no kerning. `Font.system(size:design:.monospaced)`
   or a bundled `Menlo`. Measure advance width once per size change and reuse
   it; recomputing per glyph is the usual performance bug.
2. The grid is the model. Render from a fixed `rows x cols` character buffer,
   not from a growing string, or scroll performance degrades linearly.
3. Dirty-region rendering. Repaint only the rows that changed. A full repaint
   on every keystroke is visible on older devices.
4. Never block the main thread for output. Pump bytes into the model on a
   background queue, coalesce to display-rate updates, then paint.
## Escape sequences worth supporting first
| Sequence | Meaning |
| --- | --- |
| `\r`, `\n`, `\b`, `\t` | carriage return, line feed, backspace, tab |
| `ESC [ n A/B/C/D` | cursor up/down/forward/back |
| `ESC [ H` / `ESC [ r;c H` | home / absolute cursor |
| `ESC [ 2 J` | clear screen |
| `ESC [ K` | erase to end of line |
| `ESC [ 3x m` | SGR colours and attributes |
| `ESC [ ? 1049 h/l` | alternate screen |
| `ESC [ 6 n` | cursor position report (needed by many TUIs) |
The last two are what separate "a terminal" from "a text view". If you do not
answer `ESC [ 6 n`, `vim` and `htop` will hang or misdraw.
## Keyboard
- `.textInputAutocapitalization(.never)`, `.autocorrectionDisabled()`. Never
  let iOS autocorrect a command line.
- Provide a key accessory bar with at least `Tab`, `Esc`, `Ctrl`, and arrows.
  Without it, no shell is usable on an iPhone.
- `Ctrl` is a modifier state, not a prefix string: map `Ctrl-C` to `\u{03}` in
  the byte stream, not to the text "^C".
- Physical keyboards work over `.onKeyPress` on iOS 17+. Test both.
## Scrolling and selection
- Scrollback is bounded (this project: 5,000 entries, configurable). Unbounded
  scrollback is a memory leak with good manners.
- Keep the view pinned to the bottom only while the user is already at the
  bottom. Scrolling up must not be yanked back by new output.
- `.textSelection(.enabled)` on transcript text gives copy-paste for free; a
  custom renderer has to implement it.
## Testing
- Parser: golden tests on byte sequences, not screenshots.
- Renderer: snapshot tests at two sizes (iPhone SE, iPad) plus one Dynamic Type
  size. Accessibility text sizes break naive fixed line heights.
- Input: a test that types `ls -l` through the accessory bar, not through the
  system keyboard.
## Pitfalls seen in practice
- Calling `scrollTo` inside `onChange` of a rapidly-appending array causes
  animation storms. Throttle to one animation per display frame.
- Reusing a `DateFormatter` per line renders thousands of times per second.
  Hoist it.
- A `LazyVStack` inside a `ScrollView` with per-line `id` by index re-renders
  everything when an early entry is dropped from a bounded buffer. Key by a
  monotonic counter instead.
