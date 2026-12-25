#!/usr/bin/env python3
"""Protect fork attribution and inherited credits in every checkout Swift file.

Discovered by tools/run-tests.py, with no build, fixture or Git history needed.
Git supplies tracked AND non-ignored new files; generated/ignored build outputs
are outside the checkout contract. Exceptions name individual vendored files,
so adding our own Swift source under a vendor directory does not bypass this.
In Plugins/BuiltIn, a Swift file from a checked-in plugin snapshot is exempt
only while its SHA-256 matches ORIGIN.md. For plugins built from a pinned
checkout, the local adaptations always need the project's own header.

swift-converted-headers.json records which files were converted (including
helpers) and pins their original comment blocks. This prevents replacing a
conversion's inherited credits with the otherwise-valid new-file header.
For a new conversion, add its path and the SHA-256 of the ORIGINAL .m/.mm
leading comment, through */. Do not refresh hashes to accept changed credits.
Years stay with the files: a future calendar year must not invalidate old work.
"""
import hashlib
import json
import tempfile
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
AUTHOR = "Thales Matheus M Santos (ThalesMMS)"
YEAR = r"20\d{2}"
NEW_HEADER = re.compile(
    rf"//  Copyright \(c\) {YEAR} {re.escape(AUTHOR)}\n"
    r"//\n"
    # The current header names no one else; the earlier one, still valid in the
    # files that carry it, also said the file was part of a fork of Horos.
    r"(?://  This file is free software"
    r"|//  This file is part of a fork of Horos \(https://github.com/ThalesMMS/horos\).\n//\n//  It is free software)"
    r": you can redistribute it and/or modify it under the\n"
    r"//  terms of the GNU Lesser General Public License as published by the Free\n"
    r"//  Software Foundation, version 3 of the License.\n"
    r"//\n"
    r"//  It is distributed in the hope that it will be useful, but WITHOUT ANY\n"
    r"//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR\n"
    r"//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.\n"
)
MODIFICATIONS = re.compile(
    rf"\n//\n//  Copyright \(c\) {YEAR} {re.escape(AUTHOR)} — modifications in this fork\n"
)

# Each exception carries its origin and a checked-in license/provenance reference.
# Keep paths exact; no directory globs or automatic 'ThirdParty' exemptions.
EXCEPTIONS = {}



def built_in_snapshots(root):
    """{path: (reason, references)} for the Swift files of the plugins listed in
    Plugins/BuiltIn/BuiltInPlugins.json that are, byte for byte, the files their
    folder's ORIGIN.md lists with their SHA-256: copies of the plugin's own
    repository, under the licence of the folder."""
    manifest = root / "Plugins/BuiltIn/BuiltInPlugins.json"
    if not manifest.is_file():
        return {}
    exceptions = {}
    for entry in json.loads(manifest.read_text(encoding="utf-8"))["plugins"]:
        # Only the swiftVersion entries are snapshots. For repository builds
        # ORIGIN.md pins our local changes that the builder overlays.
        if set(entry) != {"folder", "swiftVersion"}:
            continue
        folder = Path("Plugins/BuiltIn") / entry["folder"]
        origin = root / folder / "ORIGIN.md"
        listed = re.findall(r"^([0-9a-f]{64})  (\S[^\n]*)$", origin.read_text(encoding="utf-8"), re.M) if origin.is_file() else []
        for digest, relative in listed:
            path = (folder / relative).as_posix()
            if (path.endswith(".swift") and (root / path).is_file()
                    and hashlib.sha256((root / path).read_bytes()).hexdigest() == digest):
                exceptions[path] = ("copied unchanged from the plugin's own repository, as ORIGIN.md records",
                                    (folder / "ORIGIN.md").as_posix(), (folder / "LICENSE").as_posix())
    return exceptions


def check_snapshot_rejections():
    """Exempt only intact listed copies and check local adaptations as project sources."""
    with tempfile.TemporaryDirectory() as scratch:
        root = Path(scratch)
        folder = root / "Plugins/BuiltIn/Copy"
        (folder / "Sources").mkdir(parents=True)
        manifest = root / "Plugins/BuiltIn/BuiltInPlugins.json"
        manifest.write_text('{"plugins": [{"folder": "Copy", "swiftVersion": "6"}]}')
        listed, unlisted = folder / "Sources/Listed.swift", folder / "Sources/Unlisted.swift"
        listed.write_text("struct Listed {}\n")
        unlisted.write_text("struct Unlisted {}\n")
        digest = hashlib.sha256(listed.read_bytes()).hexdigest()
        (folder / "ORIGIN.md").write_text(f"```\n{digest}  Sources/Listed.swift\n```\n")
        assert set(built_in_snapshots(root)) == {"Plugins/BuiltIn/Copy/Sources/Listed.swift"}
        listed.write_text("struct Listed { var edited = true }\n")
        assert built_in_snapshots(root) == {}, "an edited copy kept its exemption"
        manifest.write_text(json.dumps({"plugins": [{
            "folder": "Copy", "repository": "https://example.org/plugin.git",
            "revision": "1" * 40, "script": "script/build.py"
        }]}))
        digest = hashlib.sha256(listed.read_bytes()).hexdigest()
        (folder / "ORIGIN.md").write_text(f"```\n{digest}  Sources/Listed.swift\n```\n")
        assert built_in_snapshots(root) == {}, "a local adaptation was exempted by its build digest"
        assert header_error(listed.read_bytes()), "a local adaptation without attribution passed"
    return 3


def swift_files(root):
    result = subprocess.run(
        ["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z", "--", "*.swift"],
        cwd=root, capture_output=True, check=True,
    )
    return sorted(set(result.stdout.decode("utf-8").split("\0")) - {""})


def converted_headers():
    manifest = json.loads((ROOT / "tests/swift-converted-headers.json").read_text(encoding="utf-8"))
    headers = {}
    for group in manifest["headers"]:
        if not re.fullmatch(r"[0-9a-f]{64}", group["sha256"]):
            raise ValueError("invalid converted-header SHA-256")
        for path in group["files"]:
            if path in headers or path in EXCEPTIONS:
                raise ValueError(f"duplicate/conflicting converted-header entry: {path}")
            headers[path] = group["sha256"]
    if not headers:
        raise ValueError("empty converted-header inventory")
    return headers


def header_error(data, original_digest=None):
    # A shebang is permitted only for executable Swift scripts. The notice must
    # immediately follow it; no whitespace, BOM, code or other comments before it.
    if data.startswith(b"#!/usr/bin/env swift\n"):
        data = data.split(b"\n", 1)[1]
    # A Swift package manifest must start with its tools version; the notice follows it.
    if re.match(rb"// swift-tools-version: ?[0-9.]+\n", data):
        data = data.split(b"\n", 1)[1]
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return "source is not UTF-8"
    if original_digest is not None:
        end = data.find(b"*/") + 2
        if not data.startswith(b"/*") or end < 2:
            return "converted file must start with its inherited Horos/OsiriX block"
        if hashlib.sha256(data[:end]).hexdigest() != original_digest:
            return "inherited Horos/OsiriX block changed (restore original credits/header)"
        if not MODIFICATIONS.match(data[end:].decode("utf-8")):
            return "missing fork modifications attribution immediately after inherited block"
    else:
        match = NEW_HEADER.match(text)
        if not match:
            return "expected complete ThalesMMS LGPLv3 new-file header; register conversions in the inventory"
        comments = re.match(r"(?:\s+|//[^\n]*(?:\n|$)|/\*.*?\*/)*",
                            text[match.end():], re.DOTALL).group()
        if re.search(r"Copyright\s*(?:\([cC]\)|©)", comments, re.IGNORECASE):
            return "new-file header must contain only the fork author's copyright"
    return None


def check_rejections():
    """In-memory mutations prove that the check detects the requested regressions."""
    native = f"""//  Copyright (c) 2026 {AUTHOR}
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.
""".encode("utf-8")
    # Synthetic notice: this tests preservation, not a particular app filename.
    legacy = b"/* Original Horos/OsiriX notice: Copyright (c) OsiriX Team. */"
    converted = legacy + f"\n//\n//  Copyright (c) 2026 {AUTHOR} — modifications in this fork\n".encode("utf-8")
    digest = hashlib.sha256(legacy).hexdigest()
    current = native.replace(
        b"//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).\n//\n//  It is free software",
        b"//  This file is free software", 1)
    assert current != native
    assert header_error(native) is None
    assert header_error(current) is None
    assert header_error(b"#!/usr/bin/env swift\n" + native) is None
    assert header_error(converted, digest) is None
    assert header_error(native.replace(b"2026", b"2027", 1)) is None
    mutations = (
        (b"import Foundation\n" + native, None),
        (b"\n" + native, None),
        (b"\xef\xbb\xbf" + native, None),
        (native.replace(AUTHOR.encode(), b"Horos Project", 1), None),
        (native.replace(b"version 3", b"version 2", 1), None),
        (native.replace(b"WITHOUT ANY", b"WITH", 1), None),
        (native.replace(b"https://github.com/ThalesMMS/horos", b"https://example.org", 1), None),
        (native + b"// Copyright (c) Horos Project\n", None),
        (current.replace(AUTHOR.encode(), b"Horos Project", 1), None),
        (current.replace(b"version 3", b"version 2", 1), None),
        (current + b"// Copyright (c) Yves Starreveld\n", None),
        (converted.replace(b"Copyright (c) OsiriX Team", b"Copyright (c) Someone", 1), digest),
        (converted.replace(b"modifications in this fork", b"", 1), digest),
        (converted.replace(AUTHOR.encode(), b"Horos Project", 1), digest),
        (native, digest),  # Removing inherited credits cannot reclassify a conversion.
        (converted, None),  # New conversions need an explicit provenance entry.
    )
    for index, (data, expected_digest) in enumerate(mutations, 1):
        if header_error(data, expected_digest) is None:
            raise AssertionError(f"header check accepted invalid mutation {index}")
    return len(mutations)


def main():
    original = converted_headers()
    files = swift_files(ROOT)
    if not files:
        raise ValueError("no Swift files found; refusing a vacuous pass")
    rejected = check_rejections() + check_snapshot_rejections()
    exceptions = {**built_in_snapshots(ROOT), **EXCEPTIONS}
    failures = []
    for path in sorted((original.keys() | exceptions.keys()) - set(files)):
        failures.append(f"{path}: stale inventory/exception; update it after removing or moving this file")
    for path in files:
        if path in exceptions:
            reason, *references = exceptions[path]
            if not reason or any(not (ROOT / ref).is_file() for ref in references):
                failures.append(f"{path}: exception lacks origin/license evidence")
            continue
        try:
            error = header_error((ROOT / path).read_bytes(), original.get(path))
        except OSError as exc:
            error = str(exc)
        if error:
            failures.append(f"{path}: {error}")
    for failure in failures:
        print(f"FAIL: {failure}", file=sys.stderr)
    if failures:
        return 1
    print(f"PASS: Swift license headers: {len(original)} converted, "
          f"{len(files) - len(original) - len(exceptions)} new, "
          f"{len(exceptions)} explicit vendor exceptions; {rejected} invalid mutations rejected")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
