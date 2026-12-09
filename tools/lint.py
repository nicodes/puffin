"""Puffin's repository checks that Goose's own formatter and checker do not cover.

1. Every non-generic top-level `coro fn puffin_*` in the package has a layout anchor in src/frames.goose, and every anchor names
   a coroutine.
2. The product is pure Goose: no tracked file is C, C++, Objective-C or another compiled source, and the only Markdown file is
   the root README.md.
3. The README carries the digest of the reviewed source it was generated from.
"""

from pathlib import Path
import hashlib
import re
import subprocess
import sys

from common import ROOT

PACKAGE = ("puffin.goose", "src")
COROUTINE = re.compile(r"^coro\s+fn\s+(\w+)\s*(<)?\s*\(", re.MULTILINE)
ANCHOR = re.compile(r"^var\s+(\w+)\s*:\s*(\w+)\[\.\.1\]\s*=\s*\[\];", re.MULTILINE)
FOREIGN_SOURCE = {".c", ".h", ".cc", ".cpp", ".cxx", ".hpp", ".m", ".mm", ".rs", ".zig", ".s", ".asm"}
# Development-only comparison programs, outside the package.
DEVELOPMENT = Path("benchmarks/reference")


def package_files():
    for entry in PACKAGE:
        path = ROOT / entry
        yield from [path] if path.is_file() else sorted(path.rglob("*.goose"))


def check_anchors():
    problems = []
    coroutines, anchors = {}, {}
    for path in package_files():
        text = path.read_text(encoding="utf-8")
        for match in COROUTINE.finditer(text):
            if not match.group(2):
                coroutines[match.group(1)] = path.relative_to(ROOT)
        if path.name == "frames.goose":
            for match in ANCHOR.finditer(text):
                anchors[match.group(1)] = match.group(2)
    for name, path in coroutines.items():
        expected = "puffin_anchor_" + name.removeprefix("puffin_")
        if not name.startswith("puffin_"):
            problems.append(f"{path}: coroutine {name} is not named puffin_*")
        elif anchors.get(expected) != name:
            problems.append(f"{path}: coroutine {name} has no layout anchor `var {expected}: {name}[..1] = [];`")
    for anchor, target in anchors.items():
        if target not in coroutines:
            problems.append(f"frames.goose: anchor {anchor} names {target}, which is not a non-generic coroutine")
    return problems


def check_tree():
    done = subprocess.run(["git", "ls-files"], cwd=ROOT, capture_output=True, text=True, check=True)
    problems = []
    for line in done.stdout.splitlines():
        path = Path(line)
        if not (ROOT / path).exists():
            continue
        if path.suffix.lower() in FOREIGN_SOURCE and DEVELOPMENT not in path.parents:
            problems.append(f"{path}: Puffin's product is pure Goose, with no {path.suffix} source")
        if path.suffix.lower() in {".md", ".markdown"} and path != Path("README.md"):
            problems.append(f"{path}: the root README.md is the only tracked Markdown file")
    return problems


README_HEADER = re.compile(
    r"\A<!-- Generated from private documentation source\. Do not edit directly\. Source SHA256: ([0-9a-f]{64}) -->\n\n"
)


def check_docs():
    problems = []
    readme = (ROOT / "README.md").read_bytes()
    header = README_HEADER.match(readme.decode("utf-8"))
    if not header:
        problems.append("README.md lacks the generated-source header")
    elif hashlib.sha256(readme[header.end():]).hexdigest() != header.group(1):
        problems.append("README.md does not match the source digest in its header")
    docs = ROOT / "docs"
    if docs.is_dir():
        if not (docs / ".nojekyll").is_file():
            problems.append("docs/.nojekyll is missing")
        assets = docs / "assets"
        for example in ("hello", "json_api", "auth", "timeouts", "shutdown", "leaderboard"):
            for name in ("main", "tasks"):
                published = assets / f"{example}-{name}.goose"
                source = ROOT / "examples" / example / f"{name}.goose"
                if not published.is_file() or published.read_bytes() != source.read_bytes():
                    problems.append(f"docs/assets/{published.name} differs from examples/{example}/{name}.goose: refresh the site")
    return problems


def main():
    problems = check_anchors() + check_tree() + check_docs()
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        return 1
    print("Layout anchors, tree and documentation checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
