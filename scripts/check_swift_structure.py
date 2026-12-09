#!/usr/bin/env python3
"""Static structure guard for the Swift sources.

A Swift compiler is not always available (this repository is developed on a
Windows host as well as in macOS CI), so this script catches the class of error
a compiler would catch first: unbalanced delimiters, unterminated strings and
unterminated comments. It is string- and comment-aware, which a naive brace
counter is not, so a "(" inside a string literal or a "/*" inside a string does
not produce a false positive.

It is not a type checker and does not claim to be. CI runs the real compiler;
this runs everywhere.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

OPENERS = "([{"
CLOSERS = ")]}"
PAIRS = {")": "(", "]": "[", "}": "{"}
TRIPLE = '"' * 3


class StructureError(Exception):
    pass


def check(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    stack: list[tuple[str, int]] = []
    line = 1
    i = 0
    n = len(text)
    # code | line_comment | block_comment | string | multiline_string
    state = "code"
    depth = 0

    while i < n:
        c = text[i]
        nxt = text[i + 1] if i + 1 < n else ""

        if c == "\n":
            line += 1
            if state == "line_comment":
                state = "code"
            i += 1
            continue

        if state == "code":
            if c == "/" and nxt == "/":
                state = "line_comment"
                i += 2
                continue
            if c == "/" and nxt == "*":
                state = "block_comment"
                depth = 1
                i += 2
                continue
            if text.startswith(TRIPLE, i):
                state = "multiline_string"
                i += 3
                continue
            if c == '"':
                state = "string"
                i += 1
                continue
            if c in OPENERS:
                stack.append((c, line))
            elif c in CLOSERS:
                if not stack:
                    raise StructureError(f"{path}:{line}: {c!r} with nothing open")
                opener, opened_at = stack.pop()
                if PAIRS[c] != opener:
                    raise StructureError(
                        f"{path}:{line}: {c!r} closes {opener!r} opened at line {opened_at}"
                    )
            i += 1
            continue

        if state == "line_comment":
            i += 1
            continue

        if state == "string":
            if c == "\\":
                if nxt == "\n":
                    line += 1
                i += 2
                continue
            if c == '"':
                state = "code"
            i += 1
            continue

        if state == "multiline_string":
            if text.startswith(TRIPLE, i):
                state = "code"
                i += 3
                continue
            i += 1
            continue

        if state == "block_comment":
            if c == "/" and nxt == "*":
                depth += 1
                i += 2
                continue
            if c == "*" and nxt == "/":
                depth -= 1
                i += 2
                if depth == 0:
                    state = "code"
                continue
            i += 1
            continue

        raise StructureError(f"{path}:{line}: unknown scanner state {state!r}")

    if stack:
        trail = ", ".join(f"{o!r} opened at line {l}" for o, l in stack[-5:])
        raise StructureError(f"{path}: never closed: {trail}")
    if state in ("string", "multiline_string"):
        raise StructureError(f"{path}: unterminated {state}")
    if state == "block_comment":
        raise StructureError(f"{path}: unterminated block comment")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "roots",
        nargs="*",
        default=["Sources", "App", "Tests"],
        help="directories to scan (default: Sources App Tests)",
    )
    args = parser.parse_args()

    files: list[Path] = []
    for root in args.roots:
        path = Path(root)
        if path.is_dir():
            files.extend(sorted(path.rglob("*.swift")))
        elif path.suffix == ".swift":
            files.append(path)

    if not files:
        print("no Swift files found", file=sys.stderr)
        return 2

    failures = 0
    for file in files:
        try:
            check(file)
        except StructureError as error:
            print(f"FAIL {error}")
            failures += 1

    print(f"{len(files)} files checked, {failures} with structural problems")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
