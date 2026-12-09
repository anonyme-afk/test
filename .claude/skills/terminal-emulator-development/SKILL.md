---
name: terminal-emulator-development
description: Use when implementing or extending VT/xterm escape sequence handling, the screen buffer, or anything a full-screen program needs. Tells you what to implement, in what order, and what breaks if you skip it.
---

# Terminal emulator development

## Minimum viable sequence set
Colours and cursor movement get you `ls --color` and a prompt. Full-screen
programs need more:
| Needed by | Sequence |
| --- | --- |
| Any prompt | `ESC [ ... m` (SGR) |
| `less`, `vim` | `ESC [ ? 1049 h/l` alternate screen |
| `vim`, `htop` | `ESC [ r;c H` absolute cursor |
| `htop` | `ESC [ 6 n` cursor position report, then wait for the reply |
| `top` | `ESC [ J`, `ESC [ K` erase |
| Any progress bar | `\r` alone, without `\n` |
The cursor position report is the one that makes a TUI hang forever if you do
not answer it. Answer `ESC [ 6 n` with `ESC [ row;col R` on stdin.
## Width and Unicode
- East Asian wide characters occupy two cells. Combining marks occupy zero.
  Use `wcwidth` semantics or a table; assuming one cell per `Character` breaks
  CJK and emoji.
- Store scalars, not `Character` values, in cells: a grapheme can span cells.
- Rendering: use a monospaced font and clip per cell, or a wide glyph will
  shift the whole row.
## Performance
- Coalesce incoming bytes and repaint at most once per display frame. A
  byte-at-a-time repaint during `cat bigfile` is the classic freeze.
- Repaint dirty rows only.
- Keep the grid in a contiguous buffer (flat array indexed `row * cols + col`),
  not an array of arrays; the latter is a cache miss per cell.
## Decisions you cannot defer
- **Does the emulator own the PTY, or does it receive bytes?** Receive bytes.
  That keeps it testable and lets the same emulator drive a local shell, SSH,
  or a test fixture.
- **Where does input encoding live?** In one function that maps key + modifiers
  to a byte string. Not scattered through the view.
- **How is resize handled?** Send `SIGWINCH` equivalent (or call the backend)
  and reflow or truncate. Pick one and document it.
## Testing
- Feed recorded real-world byte streams (the `esctest2` suite, or a `script`
  capture of `vim`) and diff the grid.
- Assert on the grid, never on a screenshot: screenshots regress on font
  fallback alone.
- Test the right-margin wrap, the alternate screen round trip, and a sequence
  split across two reads (the parser must survive a chunk boundary mid-CSI).
