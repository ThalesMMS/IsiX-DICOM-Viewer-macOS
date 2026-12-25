#!/usr/bin/env python3
"""Translated page scan commands must never select a named film template."""
from pathlib import Path
import json
import plistlib
import subprocess
import tempfile
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
resources = root / "Horos/Resources"
source = (root / "Horos/Sources/ViewerImageExporter.swift").read_text()
selection = source[source.index("let senderTitle:", source.index("func createPagesDocument(")):source.index("// The PAGES folder")]
creation = source[source.index("func createPagesDocument("):source.index("private static func pdf2dcmConfiguration(")]
assert "NSWorkspace.shared.open(URL(fileURLWithPath: pagesFile))" in creation, "the document created is no longer opened"
assert "sleep(" not in creation, "creating a document stops the application for a fixed time"
probe = """
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.
import AppKit
func scans(_ sender: Any?) -> Bool {
""" + selection + """
    return isScan
}
func item(_ title: String) -> NSMenuItem {
    NSMenuItem(title: title, action: nil, keyEquivalent: "")
}
let localized = CommandLine.arguments[1]
precondition(NSLocalizedString("SCAN", comment: "") == localized)
precondition(scans(item(localized)) && scans(item("SCAN")))
precondition(!scans(item("P2x3")) && !scans(nil))
"""
with tempfile.TemporaryDirectory() as scratch:
    folder = Path(scratch)
    main = folder / "main.swift"
    main.write_text(probe)
    contents = folder / "Commands.app/Contents"
    program = contents / "MacOS/Commands"
    program.parent.mkdir(parents=True)
    (contents / "Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleExecutable="Commands", CFBundleDevelopmentRegion="en", CFBundlePackageType="APPL")))
    subprocess.run(["xcrun", "swiftc", str(main), "-o", str(program)], check=True)
    translations = {}
    for table in sorted(resources.glob("*.lproj/Localizable.strings")):
        copied = contents / "Resources" / table.parent.name / table.name
        copied.parent.mkdir(parents=True)
        copied.write_bytes(table.read_bytes())
        catalog = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(table)]))
        name = table.parent.stem
        title = catalog["SCAN"]
        viewer = table.with_name("Viewer.xib")
        if viewer.exists():
            command = ET.parse(viewer).find(".//menuItem[@id='1795']")
            assert command.find("./connections/action").get("selector") == "PagePadCreate:"
            assert title == command.get("title"), (name, title, command.get("title"))
        translations[name] = title
    for name, title in translations.items():
        subprocess.run([str(program), title, "-AppleLanguages", f"({name})"], check=True)
print(f"PASS: scan and film template selection in {len(translations)} languages")
