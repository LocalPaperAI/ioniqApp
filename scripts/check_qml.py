#!/usr/bin/env python3
"""Refuse JavaScript that the car's Qt 5.4 (ES5) cannot read: one such line and the whole app does not load."""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
# Comments, strings and regular expressions: their contents are not code
SKIP = re.compile(
    r"""//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'"""
    r"""|(?<=[=(,:!&|?])(\s*)/(?![/*])(?:\\.|\[(?:\\.|[^\]\\\n])*\]|[^/\\\n\[])+/[gimuy]*""", re.S)
ES6 = [
    (r"\b(?:let|const)\s+[\w$\[{]", "let / const"),
    (r"=>", "arrow function"),
    (r"`", "template string"),
    (r"\bclass\s+\w+\s*(?:extends\b|\{)", "class"),
    (r"\bfor\s*\([^;)]*\bof\b", "for ... of"),
    (r"\.\.\.", "spread / rest"),
    (r"\?\.(?!\d)|\?\?", "?. / ??"),
    (r"\b(?:async|await)\s+\w", "async / await"),
    (r"\.(?:includes|startsWith|endsWith|padStart|padEnd|repeat)\(", "ES6 string or array method"),
    (r"\b(?:Object\.(?:assign|values|entries)|Array\.from|new (?:Promise|Map|Set))\b", "ES6 library"),
]


def blank(match):
    return re.sub(r"[^\n]", " ", match.group(0))


errors = 0
files = sorted([*ROOT.glob("ui/*.qml"), *ROOT.glob("ui/*.js")])
for path in files:
    code = SKIP.sub(blank, path.read_text(encoding="utf-8"))
    for pattern, name in ES6:
        for match in re.finditer(pattern, code):
            line = code.count("\n", 0, match.start()) + 1
            print(f"{path.relative_to(ROOT)}:{line}: {name} is not ES5")
            errors += 1
if errors:
    sys.exit(1)
print(f"qml: {len(files)} files are ES5")
