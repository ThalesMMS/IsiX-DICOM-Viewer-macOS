#!/usr/bin/env python3
"""List NSLocalizedString keys used by the current host sources.

Menu titles are a subset of this list; tools/collect-menu-strings.py stays the
check for titles built in code. This collector is the catalog contract for
alerts, progress, preferences and the rest of the host flow.
"""
import argparse
import json
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TREES = (
    ROOT / "Horos/Sources",
    ROOT / "Preference Panes",
    ROOT / "Nitrogen/Sources",
    ROOT / "DICOMPrint",
    *sorted((ROOT / "Modules").glob("*/Sources")),
)

# A key may be written in pieces: adjacent literals in Objective-C, which the
# compiler joins, and literals joined with + in Swift. NSLocalizedString looks up
# the whole string, so the whole string is the key; the pieces are captured
# together and joined by `literal`.
OBJC = re.compile(
    r'NSLocalizedString(?:FromTable)?\(\s*(@"(?:\\.|[^"\\])*"(?:\s*@?"(?:\\.|[^"\\])*")*)', re.S)
SWIFT = re.compile(
    r'NSLocalizedString\(\s*("(?:\\.|[^"\\])*"(?:\s*\+\s*"(?:\\.|[^"\\])*")*)', re.S)
PIECE = re.compile(r'"((?:\\.|[^"\\])*)"')


def literal(pieces):
    """The string a captured run of literal pieces makes, or None when a piece
    does not decode."""
    try:
        return "".join(json.loads('"' + piece + '"') for piece in PIECE.findall(pieces))
    except ValueError:
        return None


def keys():
    found = {}
    for tree in TREES:
        if not tree.exists():
            continue
        for path in sorted(tree.rglob("*")):
            if path.suffix not in {".m", ".mm", ".h", ".swift"}:
                continue
            raw = path.read_bytes()
            try:
                text = raw.decode("utf-8")
            except UnicodeDecodeError:
                text = raw.decode("latin1")
            pattern = SWIFT if path.suffix == ".swift" else OBJC
            for match in pattern.finditer(text):
                line = text.rfind("\n", 0, match.start()) + 1
                if text[line:match.start()].lstrip().startswith("//"):
                    continue
                key = literal(match[1])
                if key:
                    found.setdefault(key, path.name)
    return found


def catalog(language):
    path = ROOT / f"Horos/Resources/{language}.lproj/Localizable.strings"
    return json.loads(subprocess.check_output(
        ["plutil", "-convert", "json", "-o", "-", str(path)]))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--language", action="append", default=None)
    arguments = parser.parse_args()
    languages = arguments.language or ["it-IT", "es", "ja-JP", "pt-BR", "fr", "de", "ko", "hi", "ar", "ru", "zh-Hans"]
    found = keys()
    if not arguments.check:
        for key, source in sorted(found.items()):
            print(f"{key}\t{source}")
        return
    missing = {}
    for language in languages:
        present = catalog(language)
        absent = sorted(key for key in found if key not in present)
        if absent:
            missing[language] = absent
    if missing:
        for language, absent in missing.items():
            for key in absent:
                print(f"{language}: {key!r} ({found[key]}) is not in the catalog")
        raise SystemExit(
            "Host NSLocalizedString keys must be catalog entries, or they stay "
            "English. Add them, or document a residual English value.")
    print(f"{len(found)} source keys present in {', '.join(languages)}")


if __name__ == "__main__":
    main()
