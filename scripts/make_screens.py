#!/usr/bin/env python3
"""Render the five Toish screens as PNG images for the README.

These are **mockups rendered from the same layout, colours and copy as the
SwiftUI sources**, not screenshots of a running app: this project was built on
a Windows host with no Xcode and no iOS simulator, so no real capture exists.
The README says so next to the images.

Icons use crisp inline SVGs matching the Lucide icon set (ISC licence) and the
app's SF Symbols rather than emojis or Unicode dingbats.

They are produced by writing one HTML file per screen and taking a headless
Chrome screenshot at iPhone dimensions (390x844 at 2x), which is why the output
is pixel-crisp and needs no image library.

Usage:  python3 scripts/make_screens.py
"""

import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
OUT = os.path.join(ROOT, "Docs", "screens")

# Colours copied from App/Theme.swift (midnight), so the images cannot drift
# from the app without someone noticing.
BG = "#12141a"
FG = "#e6ebf2"
ACCENT = "#5ccbae"
ERROR = "#f2736b"
NOTICE = "#8c99ad"
CARD = "#1c2028"

CHROME_CANDIDATES = [
    r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/usr/bin/google-chrome",
    "/usr/bin/chromium",
]

FONT = ('-apple-system, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif')
MONO = '"SF Mono", "Cascadia Mono", Consolas, "DejaVu Sans Mono", monospace'

# Lucide vector icon paths (24x24 viewBox, ISC licence, https://lucide.dev).
ICONS = {
    "layout-grid": (
        '<rect width="7" height="7" x="3" y="3" rx="1"/>'
        '<rect width="7" height="7" x="14" y="3" rx="1"/>'
        '<rect width="7" height="7" x="14" y="14" rx="1"/>'
        '<rect width="7" height="7" x="3" y="14" rx="1"/>'
    ),
    "terminal": (
        '<polyline points="4 17 10 11 4 5"/>'
        '<line x1="12" x2="20" y1="19" y2="19"/>'
    ),
    "layers": (
        '<path d="m12.83 2.18a2 2 0 0 0-1.66 0L2.6 6.08a1 1 0 0 0 0 1.83l8.58 3.91a2 2 0 0 0 1.66 0l8.58-3.9a1 1 0 0 0 0-1.83Z"/>'
        '<path d="m22 17.65-9.17 4.16a2 2 0 0 1-1.66 0L2 17.65"/>'
        '<path d="m22 12.65-9.17 4.16a2 2 0 0 1-1.66 0L2 12.65"/>'
    ),
    "folder": (
        '<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>'
    ),
    "file-text": (
        '<path d="M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z"/>'
        '<path d="M14 2v4a2 2 0 0 0 2 2h4"/>'
        '<path d="M10 9H8"/>'
        '<path d="M16 13H8"/>'
        '<path d="M16 17H8"/>'
    ),
    "history": (
        '<path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"/>'
        '<path d="M3 3v5h5"/>'
        '<path d="M12 7v5l4 2"/>'
    ),
    "settings": (
        '<path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z"/>'
        '<circle cx="12" cy="12" r="3"/>'
    ),
    "sparkles": (
        '<path d="M9.937 15.5A2 2 0 0 0 8.5 14.063l-6.135-1.582a.5.5 0 0 1 0-.962L8.5 9.936A2 2 0 0 0 9.937 8.5l1.582-6.135a.5.5 0 0 1 .963 0L14.063 8.5A2 2 0 0 0 15.5 9.937l6.135 1.581a.5.5 0 0 1 0 .964L15.5 14.063a2 2 0 0 0-1.437 1.437l-1.582 6.135a.5.5 0 0 1-.963 0z"/>'
        '<path d="M20 3v4"/>'
        '<path d="M22 5h-4"/>'
    ),
    "braces": (
        '<path d="M8 3H7a2 2 0 0 0-2 2v5a2 2 0 0 1-2 2 2 2 0 0 1 2 2v5c0 1.1.9 2 2 2h1"/>'
        '<path d="M16 21h1a2 2 0 0 0 2-2v-5c0-1.1.9-2 2-2a2 2 0 0 1-2-2V5a2 2 0 0 0-2-2h-1"/>'
    ),
    "cpu": (
        '<rect width="16" height="16" x="4" y="4" rx="2"/>'
        '<rect width="6" height="6" x="9" y="9" rx="1"/>'
        '<path d="M15 2v2"/><path d="M15 20v2"/>'
        '<path d="M2 15h2"/><path d="M2 9h2"/>'
        '<path d="M20 15h2"/><path d="M20 9h2"/>'
        '<path d="M9 2v2"/><path d="M9 20v2"/>'
    ),
    "code": (
        '<path d="m18 16 4-4-4-4"/>'
        '<path d="m6 8-4 4 4 4"/>'
        '<path d="m14.5 4-5 16"/>'
    ),
    "play-circle": (
        '<circle cx="12" cy="12" r="10"/>'
        '<polygon points="10 8 16 12 10 16 10 8"/>'
    ),
    "ellipsis-circle": (
        '<circle cx="12" cy="12" r="10"/>'
        '<path d="M17 12h.01"/>'
        '<path d="M12 12h.01"/>'
        '<path d="M7 12h.01"/>'
    ),
    "chevron-up": '<path d="m18 15-6-6-6 6"/>',
    "chevron-right": '<path d="m9 18 6-6-6-6"/>',
    "plus": '<path d="M5 12h14"/><path d="M12 5v14"/>',
    "download": (
        '<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/>'
        '<polyline points="7 10 12 15 17 10"/>'
        '<line x1="12" x2="12" y1="15" y2="3"/>'
    ),
    "columns": (
        '<rect width="18" height="18" x="3" y="3" rx="2"/>'
        '<path d="M9 3v18"/>'
    ),
    "arrow-up": '<path d="m5 12 7-7 7 7"/><path d="M12 19V5"/>',
    "arrow-down": '<path d="M12 5v14"/><path d="m19 12-7 7-7-7"/>',
    "check-circle": (
        '<circle cx="12" cy="12" r="10"/>'
        '<path d="m9 12 2 2 4-4"/>'
    ),
    "wrench": (
        '<path d="M14.7 6.3a1 1 0 0 0 0 1.4l1.6 1.6a1 1 0 0 0 1.4 0l3.77-3.77a6 6 0 0 1-7.94 7.94l-6.91 6.91a2.12 2.12 0 0 1-3-3l6.91-6.91a6 6 0 0 1 7.94-7.94l-3.76 3.76z"/>'
    ),
    "x-circle": (
        '<circle cx="12" cy="12" r="10"/>'
        '<path d="m15 9-6 6"/>'
        '<path d="m9 9 6 6"/>'
    ),
    "wifi": (
        '<path d="M12 20h.01"/>'
        '<path d="M2 8.82a15 15 0 0 1 20 0"/>'
        '<path d="M5 12.859a10 10 0 0 1 14 0"/>'
        '<path d="M8.5 16.429a5 5 0 0 1 7 0"/>'
    ),
    "battery": (
        '<rect width="16" height="10" x="2" y="7" rx="2" ry="2"/>'
        '<line x1="22" x2="22" y1="11" y2="13"/>'
        '<rect width="12" height="6" x="4" y="9" rx="1" fill="currentColor" stroke="none"/>'
    ),
}


def svg(name: str, size: int = 18, color: str = "currentColor") -> str:
    paths = ICONS[name]
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" '
        f'viewBox="0 0 24 24" fill="none" stroke="{color}" stroke-width="1.8" '
        f'stroke-linecap="round" stroke-linejoin="round" style="display:block;flex:none">'
        f'{paths}</svg>'
    )


def shell(title, body, accent_tab):
    status_icons = (
        f'<span style="display:flex;align-items:center;gap:6px">'
        f'{svg("wifi", 14, FG)}{svg("battery", 16, FG)}'
        f'</span>'
    )
    return f"""<!doctype html>
<html><head><meta charset="utf-8"><style>
*{{box-sizing:border-box;margin:0;padding:0}}
body{{width:390px;height:844px;background:{BG};color:{FG};font-family:{FONT};
     display:flex;flex-direction:column;overflow:hidden}}
.status{{height:44px;display:flex;align-items:center;justify-content:space-between;
        padding:0 22px;font-size:13px;font-weight:600;color:{FG};flex:none}}
.nav{{height:52px;display:flex;align-items:center;justify-content:space-between;
      padding:0 16px;flex:none}}
.nav h1{{font-size:17px;font-weight:700;letter-spacing:-.2px}}
.nav .side{{display:flex;align-items:center;color:{ACCENT}}}
.body{{flex:1;padding:12px 16px;overflow:hidden}}
.tabbar{{height:78px;flex:none;display:flex;border-top:.5px solid #2a2f3a;
        background:#0e1015;padding-bottom:16px}}
.tab{{flex:1;display:flex;flex-direction:column;align-items:center;
      justify-content:center;gap:4px;font-size:10px;color:{NOTICE}}}
.tab.on{{color:{ACCENT}}}
h2{{font-size:15px;font-weight:700;margin:6px 0 10px}}
.card{{background:{CARD};border-radius:12px;padding:12px}}
.mono{{font-family:{MONO}}}
.cap{{font-size:11px;color:{NOTICE}}}
</style></head><body>
<div class="status"><span>9:41</span>{status_icons}</div>
{body}
{tabbar(accent_tab)}
</body></html>"""


def tabbar(active):
    items = [
        ("Home", "layout-grid"),
        ("Terminal", "terminal"),
        ("Profiles", "layers"),
        ("Files", "folder"),
        ("Sessions", "history"),
    ]
    out = ['<div class="tabbar">']
    for name, icon_name in items:
        is_on = name == active
        cls = "tab on" if is_on else "tab"
        color = ACCENT if is_on else NOTICE
        out.append(f'<div class="{cls}">{svg(icon_name, 20, color)}{name}</div>')
    out.append("</div>")
    return "".join(out)


def home():
    cards = [
        ("Integrated Shell", "Integrated shell", "terminal"),
        ("Claude Code", "SSH", "sparkles"),
        ("OpenCode", "SSH", "braces"),
        ("Python Lab", "SSH", "code"),
    ]
    grid = "".join(
        f'<div class="card" style="margin:0">'
        f'<div style="margin-bottom:8px">{svg(icon_name, 22, ACCENT)}</div>'
        f'<div style="font-size:13px;font-weight:600">{name}</div>'
        f'<div class="cap">{backend}</div></div>'
        for name, backend, icon_name in cards
    )
    engines = [
        ("Integrated shell", "Runs in-process. No setup.", ACCENT, "check-circle"),
        ("WebAssembly", "WebAssembly support is not compiled into this build.", "#f59e0b", "wrench"),
        ("SSH", "SSH transport is not compiled into this build.", "#f59e0b", "wrench"),
        ("External executable", "iOS forbids spawning unsigned executables.", NOTICE, "x-circle"),
    ]
    eng = "".join(
        f'<div class="card" style="margin-bottom:8px;display:flex;align-items:flex-start;gap:10px">'
        f'<div style="padding-top:1px">{svg(icon_name, 16, color)}</div>'
        f'<div><div style="font-size:13px;font-weight:600">{name}</div>'
        f'<div class="cap">{detail}</div></div></div>'
        for name, detail, color, icon_name in engines
    )
    body = f"""
<div class="nav"><h1>Toish</h1><span class="side">{svg("settings", 20, ACCENT)}</span></div>
<div class="body">
  <h2>Quick start</h2>
  <div style="display:grid;grid-template-columns:1fr 1fr;gap:10px;margin-bottom:18px">{grid}</div>
  <h2>Execution engines</h2>
  {eng}
  <h2>Sessions</h2>
  <div class="card"><div style="font-size:13px">Integrated Shell</div>
    <div class="cap mono">~/projects $ ...</div></div>
</div>"""
    return shell("Home", body, "Home")


def terminal():
    lines = [
        ("~ $ ", ACCENT, "ls -l"),
        ("total 3", FG, ""),
        ("drwxr-xr-x   3 user  staff   96 Dec  9 09:12 projects", FG, ""),
        ("-rw-r--r--   1 user  staff  128 Dec  9 09:14 notes.txt", FG, ""),
        ("~ $ ", ACCENT, "cat notes.txt | grep -c todo"),
        ("4", FG, ""),
        ("~ $ ", ACCENT, "source setup.sh"),
        ("first", FG, ""),
        ("setup.sh: line 2: nope-xyz: command not found", ERROR, ""),
        ("third", FG, ""),
        ("~ $ ", ACCENT, "echo $((2 + 3 * 4))"),
        ("14", FG, ""),
        ("~ $ ", ACCENT, ""),
    ]
    rows = "".join(
        f'<div style="white-space:pre;font-size:11px;line-height:1.55">'
        f'<span style="color:{c}">{p}</span>{t}</div>'
        for p, c, t in lines
    )
    body = f"""
<div class="nav"><h1>Integrated Shell</h1><span class="side">{svg("columns", 20, ACCENT)}</span></div>
<div style="flex:1;padding:8px 14px;overflow:hidden;font-family:{MONO}">{rows}
  <span style="display:inline-block;width:7px;height:14px;background:{ACCENT};
        vertical-align:middle"></span></div>
<div style="flex:none;padding:8px 10px;background:{CARD};display:flex;align-items:center;gap:10px;
     font-size:11px;font-family:{MONO};color:{FG};overflow:hidden">
  <span style="background:{BG};padding:4px 10px;border-radius:12px">Tab</span>
  <span style="background:{BG};padding:5px 10px;border-radius:12px;display:flex;align-items:center">{svg("arrow-up", 13, FG)}</span>
  <span style="background:{BG};padding:5px 10px;border-radius:12px;display:flex;align-items:center">{svg("arrow-down", 13, FG)}</span>
  <span style="background:{BG};padding:4px 10px;border-radius:12px">Esc</span>
  <span style="background:{BG};padding:4px 10px;border-radius:12px;color:{ERROR}">^C</span>
  <span style="background:{BG};padding:4px 10px;border-radius:12px">clear</span>
</div>"""
    return shell("Terminal", body, "Terminal")


def profiles():
    rows = [
        ("terminal", "Integrated Shell", "In-process POSIX-like shell. Works offline."),
        ("sparkles", "Claude Code", "Anthropic's coding agent via gateway."),
        ("braces", "OpenCode", "OpenAI-compatible coding agent."),
        ("cpu", "Codex CLI", "OpenAI Codex CLI with custom base URL."),
        ("code", "Python Lab", "REPL session for quick experiments."),
    ]
    items = "".join(
        f'<div style="display:flex;align-items:center;gap:12px;padding:12px 0;'
        f'border-bottom:.5px solid #23272f">'
        f'<div>{svg(icon_name, 20, ACCENT)}</div>'
        f'<div style="flex:1"><div style="font-size:14px">{name}</div>'
        f'<div class="cap">{desc}</div></div>'
        f'<div>{svg("play-circle", 22, ACCENT)}</div></div>'
        for icon_name, name, desc in rows
    )
    body = f"""
<div class="nav"><h1>Profiles</h1>
  <span class="side" style="gap:14px">{svg("ellipsis-circle", 20, ACCENT)}{svg("plus", 20, ACCENT)}</span></div>
<div class="body" style="padding-top:0">{items}</div>"""
    return shell("Profiles", body, "Profiles")


def files():
    rows = [
        ("folder", "projects", "folder"),
        ("folder", "Documents", "folder"),
        ("file-text", "notes.txt", "128 B"),
        ("file-text", "data.csv", "42 B"),
        ("file-text", "setup.sh", "96 B"),
    ]
    items = "".join(
        f'<div style="display:flex;align-items:center;gap:12px;padding:12px 0;'
        f'border-bottom:.5px solid #23272f">'
        f'<div>{svg(icon_name, 19, ACCENT if kind == "folder" else NOTICE)}</div>'
        f'<div style="flex:1;font-size:14px">{name}</div>'
        f'<div class="cap">{"" if kind == "folder" else kind}</div>'
        f'{svg("chevron-right", 15, NOTICE) if kind == "folder" else ""}</div>'
        for icon_name, name, kind in rows
    )
    body = f"""
<div class="nav"><span class="side">{svg("chevron-up", 20, ACCENT)}</span>
  <h1>projects</h1><span class="side">{svg("plus", 20, ACCENT)}</span></div>
<div class="body" style="padding-top:0">{items}</div>"""
    return shell("Files", body, "Files")


def sessions():
    rows = [
        ("Integrated Shell", "~/projects $ ls -l", "ready"),
        ("Claude Code", "remote: deploy@box.example.com", "suspended"),
        ("Python Lab", "~/scratch $ python3", "ready"),
    ]
    items = "".join(
        f'<div style="display:flex;align-items:center;gap:10px;padding:12px 0;'
        f'border-bottom:.5px solid #23272f">'
        f'<div style="flex:1"><div style="font-size:14px">{name}</div>'
        f'<div class="cap mono">{cmd}</div></div>'
        f'<span class="cap" style="border-radius:9px;padding:2px 8px;'
        f'background:#242a34">{state}</span></div>'
        for name, cmd, state in rows
    )
    body = f"""
<div class="nav"><h1>Sessions</h1><span class="side">{svg("download", 20, ACCENT)}</span></div>
<div class="body" style="padding-top:0">{items}</div>"""
    return shell("Sessions", body, "Sessions")


SCREENS = {
    "home": home,
    "terminal": terminal,
    "profiles": profiles,
    "files": files,
    "sessions": sessions,
}


def find_chrome():
    for path in CHROME_CANDIDATES:
        if os.path.exists(path):
            return path
    found = shutil.which("chrome") or shutil.which("chromium") or shutil.which("google-chrome")
    return found


def main():
    chrome = find_chrome()
    if not chrome:
        print("[error] no Chrome or Edge found; cannot render the mockups.", file=sys.stderr)
        return 1

    os.makedirs(OUT, exist_ok=True)
    work = tempfile.mkdtemp(prefix="toish-screens-")
    try:
        for name, builder in SCREENS.items():
            html = os.path.join(work, f"{name}.html")
            with open(html, "w", encoding="utf-8") as handle:
                handle.write(builder())

            png = os.path.join(OUT, f"{name}.png")
            subprocess.run(
                [
                    chrome,
                    "--headless=new",
                    "--disable-gpu",
                    "--hide-scrollbars",
                    "--force-device-scale-factor=2",
                    "--window-size=390,844",
                    f"--screenshot={png}",
                    f"file:///{html.replace(os.sep, '/')}",
                ],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            size = os.path.getsize(png)
            print(f"  {name}.png  {size // 1024} KB")
    finally:
        shutil.rmtree(work, ignore_errors=True)

    print(f"wrote {len(SCREENS)} images to {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
