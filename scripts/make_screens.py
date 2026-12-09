#!/usr/bin/env python3
"""Render the five Toish screens as PNG images for the README.

These are **mockups rendered from the same layout, colours and copy as the
SwiftUI sources**, not screenshots of a running app: this project was built on
a Windows host with no Xcode and no iOS simulator, so no real capture exists.
The README says so next to the images.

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


def shell(title, body, accent_tab):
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
.nav .side{{font-size:17px;color:{ACCENT}}}
.body{{flex:1;padding:12px 16px;overflow:hidden}}
.tabbar{{height:78px;flex:none;display:flex;border-top:.5px solid #2a2f3a;
        background:#0e1015;padding-bottom:16px}}
.tab{{flex:1;display:flex;flex-direction:column;align-items:center;
      justify-content:center;gap:4px;font-size:10px;color:{NOTICE}}}
.tab.on{{color:{ACCENT}}}
.tab .ic{{font-size:19px;line-height:1}}
h2{{font-size:15px;font-weight:700;margin:6px 0 10px}}
.card{{background:{CARD};border-radius:12px;padding:12px}}
.mono{{font-family:{MONO}}}
.cap{{font-size:11px;color:{NOTICE}}}
</style></head><body>
<div class="status"><span>9:41</span><span>&#9679;&#9679;&#9679; &#9679; 100%</span></div>
{body}
{tabbar(accent_tab)}
</body></html>"""


def tabbar(active):
    items = [("Home", "&#9638;"), ("Terminal", "&#8250;_"), ("Profiles", "&#9707;"),
             ("Files", "&#128193;"), ("Sessions", "&#8634;")]
    out = ['<div class="tabbar">']
    for name, icon in items:
        cls = "tab on" if name == active else "tab"
        out.append(f'<div class="{cls}"><span class="ic">{icon}</span>{name}</div>')
    out.append("</div>")
    return "".join(out)


def home():
    cards = [("Integrated shell", "builtin", "&#8250;_"), ("Claude Code", "remote", "&#10024;"),
             ("OpenCode", "remote", "&#9670;"), ("Python lab", "builtin", "&#9679;")]
    grid = "".join(
        f'<div class="card" style="margin:0"><div style="font-size:20px;margin-bottom:8px">{i}</div>'
        f'<div style="font-size:13px;font-weight:600">{n}</div>'
        f'<div class="cap">{b}</div></div>'
        for n, b, i in cards
    )
    engines = [("Builtin", "Interpreter runs in-process. Always available.", ACCENT),
               ("Wasm", "Not compiled into this build.", NOTICE),
               ("Remote", "Needs a host and credentials.", NOTICE)]
    eng = "".join(
        f'<div class="card" style="margin-bottom:8px"><div style="font-size:13px;font-weight:600;color:{c}">'
        f'{n}</div><div class="cap">{d}</div></div>'
        for n, d, c in engines
    )
    body = f"""
<div class="nav"><h1>Toish</h1><span class="side">&#9881;</span></div>
<div class="body">
  <h2>Quick start</h2>
  <div style="display:grid;grid-template-columns:1fr 1fr;gap:10px;margin-bottom:20px">{grid}</div>
  <h2>Execution engines</h2>
  {eng}
  <h2>Sessions</h2>
  <div class="card"><div style="font-size:13px">Session 1</div>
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
        ("~ $ ", ACCENT, "cut -d, -f2 data.csv"),
        ("1", FG, ""),
        ("2", FG, ""),
        ("3", FG, ""),
        ("~ $ ", ACCENT, ""),
    ]
    rows = "".join(
        f'<div style="white-space:pre;font-size:11px;line-height:1.55">'
        f'<span style="color:{c}">{p}</span>{t}</div>'
        for p, c, t in lines
    )
    body = f"""
<div class="nav"><h1>Integrated shell</h1><span class="side">&#9635;</span></div>
<div style="flex:1;padding:8px 14px;overflow:hidden;font-family:{MONO}">{rows}
  <span style="display:inline-block;width:7px;height:14px;background:{ACCENT};
        vertical-align:middle"></span></div>
<div style="flex:none;padding:8px;background:{CARD};display:flex;gap:8px;
     font-size:11px;font-family:{MONO};color:{NOTICE};overflow:hidden">
  <span>Tab</span><span>&#8593;</span><span>&#8595;</span><span>Esc</span>
  <span style="color:{ERROR}">^C</span><span>clear</span>
</div>"""
    return shell("Terminal", body, "Terminal")


def profiles():
    rows = [("&#8250;_", "Integrated shell", "In-process POSIX-like interpreter"),
            ("&#10024;", "Claude Code", "Anthropic gateway"),
            ("&#9670;", "OpenCode", "OpenAI-compatible gateway"),
            ("&#9633;", "Codex", "requires setup"),
            ("&#9679;", "Python lab", "WASM module")]
    items = "".join(
        f'<div style="display:flex;align-items:center;gap:12px;padding:11px 0;'
        f'border-bottom:.5px solid #23272f">'
        f'<span style="color:{ACCENT};width:22px;text-align:center">{i}</span>'
        f'<div style="flex:1"><div style="font-size:14px">{n}</div>'
        f'<div class="cap">{d}</div></div>'
        f'<span style="color:{ACCENT};font-size:17px">&#9654;</span></div>'
        for i, n, d in rows
    )
    body = f"""
<div class="nav"><h1>Profiles</h1>
  <span class="side">&#8943;</span></div>
<div class="body" style="padding-top:0">{items}</div>"""
    return shell("Profiles", body, "Profiles")


def files():
    rows = [("&#128193;", "projects", "folder"), ("&#128193;", "Documents", "folder"),
            ("&#128196;", "notes.txt", "128 B"), ("&#128196;", "data.csv", "42 B"),
            ("&#128196;", "setup.sh", "96 B")]
    items = "".join(
        f'<div style="display:flex;align-items:center;gap:12px;padding:11px 0;'
        f'border-bottom:.5px solid #23272f">'
        f'<span style="color:{ACCENT if t == "folder" else NOTICE}">{i}</span>'
        f'<div style="flex:1;font-size:14px">{n}</div>'
        f'<div class="cap">{"" if t == "folder" else t}</div>'
        f'{"<span class=cap>&#8250;</span>" if t == "folder" else ""}</div>'
        for i, n, t in rows
    )
    body = f"""
<div class="nav"><div style="color:{ACCENT};font-size:17px">&#8963;</div>
  <h1>projects</h1><span class="side">+</span></div>
<div class="body" style="padding-top:0">{items}</div>"""
    return shell("Files", body, "Files")


def sessions():
    rows = [("Integrated shell", "~/projects $ ls -l", "ready"),
            ("Claude Code", "waiting for a host", "suspended"),
            ("Python lab", "~ $ python", "ready")]
    items = "".join(
        f'<div style="display:flex;align-items:center;gap:10px;padding:12px 0;'
        f'border-bottom:.5px solid #23272f">'
        f'<div style="flex:1"><div style="font-size:14px">{n}</div>'
        f'<div class="cap mono">{d}</div></div>'
        f'<span class="cap" style="border-radius:9px;padding:2px 8px;'
        f'background:#242a34">{s}</span></div>'
        for n, d, s in rows
    )
    body = f"""
<div class="nav"><h1>Sessions</h1><span class="side">&#8681;</span></div>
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
