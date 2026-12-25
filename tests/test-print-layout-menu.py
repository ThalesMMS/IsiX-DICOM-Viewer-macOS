#!/usr/bin/env python3
"""Every layout of the 2D viewer's print sheet prints the images per page it counts, in every language.

The sheet counts the pages with the tag of the layout chosen, the images per
page, and the print draws the grid its title starts with. An item titled 4x6
said 30 images per page: "Automatically adjusted" picked it for a series of 29
or 30 images and announced one page, and two came out.

In each copy of ViewerPanels.xib the columns times the rows of every title are
the tag of its item, no grid is offered twice, and the grids are those of the
English copy in its order. The plan and the settings of the print are compiled
as they stand (ViewerPrintJob.swift) and given the titles and tags of each
copy: 24 images take 4x6, 29 and 30 take 5x6, on one page each, and the sheet
opens again on the layout printed last. The Arabic titles wrote "5 × 6" and the
Russian one a Cyrillic letter: the first printed no page, and neither was
restored. A title saved in those forms is still read.

Exit 2 (skipped) without swiftc.
"""
from pathlib import Path
import json
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ElementTree

import private_tmpdir  # noqa: F401  (swiftc leaves folders in TMPDIR)
from sources import source_text

ROOT = Path(__file__).resolve().parents[1]
GRID = re.compile(r'\s*(\d+)\s*[x\u00d7\u0445]\s*(\d+)')     # the Latin letter, the sign and the Cyrillic letter
failures = []


def layouts(nib):
    """The (columns, rows, tag, title) of the layouts of the print sheet, in the order of its menu."""
    popup = next(cell for cell in ElementTree.parse(nib).iter('popUpButtonCell') if cell.get('id') == '2342')
    found = []
    for item in popup.iter('menuItem'):
        grid = GRID.match(item.get('title', ''))
        if grid:
            found.append((int(grid.group(1)), int(grid.group(2)), int(item.get('tag', 0)), item.get('title')))
        elif item.get('tag'):
            failures.append(f'{nib.parent.name}: "{item.get("title")}" names no grid')
    return found


nibs = sorted((ROOT / 'Horos/Resources').glob('*.lproj/ViewerPanels.xib'))
menus = {nib.parent.name: layouts(nib) for nib in nibs}
english = menus['en.lproj']
if len(menus) != 9 or len(english) < 15:
    failures.append(f'{len(menus)} copies of the nib, {len(english)} layouts in the English one')
for language, menu in menus.items():
    failures += [f'{language}: {columns}x{rows} counts {tag} images per page' for columns, rows, tag, _ in menu if columns * rows != tag]
    if len({(columns, rows) for columns, rows, *_ in menu}) != len(menu):
        failures.append(f'{language}: a grid is offered twice')
    failures += [f'{language}: "{title}" is not written {columns}x{rows}' for columns, rows, _, title in menu if not title.startswith(f'{columns}x{rows}')]
    if [layout[:3] for layout in menu] != [layout[:3] for layout in english]:
        failures.append(f'{language}: other layouts than the English nib')

if shutil.which('xcrun') is None:
    print(*(f'FAIL: {failure}' for failure in failures), sep='\n')
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(1 if failures else 2)

job = source_text('ViewerPrintJob')

plan = job[job.index('// MARK: - The plan'):job.index('// MARK: - The job')]
program = 'import AppKit\n' + plan + r'''
let menus: [(String, [(title: String, tag: Int)])] = [%s]
for (language, menu) in menus {
    func grid(_ title: String) -> (columns: Int, rows: Int) { ViewerPrintPlan.dimensions(ofLayoutTitle: title) ?? (0, 0) }
    for (images, expected) in [(1, [1, 1]), (24, [4, 6]), (29, [5, 6]), (30, [5, 6])] {
        let tag = ViewerPrintPlan.adjustedLayoutTag(images: images, itemTags: menu.map(\.tag))
        // The popup selects the first item of the tag; the print draws its grid.
        let (columns, rows) = grid(menu.first { $0.tag == tag }!.title)
        let counted = ViewerPrintPlan.pageCount(images: Int32(images), perPage: Int32(tag))
        let printed = columns * rows > 0 ? ViewerPrintPlan.pageCount(images: Int32(images), perPage: Int32(columns * rows)) : 0
        if [columns, rows] != expected || counted != 1 || printed != 1 {
            print("FAIL: \(language): \(images) images take \(columns)x\(rows), \(counted) pages counted and \(printed) printed")
        }
    }
    let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    popup.addItems(withTitles: menu.map(\.title))
    for (item, layout) in zip(popup.itemArray, menu) { item.tag = layout.tag }
    for (index, layout) in menu.enumerated() {
        let (columns, rows) = grid(layout.title)
        if columns < 1 || rows < 1 || columns * rows != layout.tag {
            print("FAIL: \(language): \"\(layout.title)\" is read as \(columns)x\(rows)")
        }
        let printed = ViewerPrintSettings(layout: layout.title, columns: Int32(columns), rows: Int32(rows), comments: nil, patientInfo: false,
                                          studyInfo: false, whiteBackground: false, format: 0, interval: 1)
        ViewerPrintSettings.selectLayout(in: popup, for: ViewerPrintSettings(stored: printed.propertyList))
        if popup.indexOfSelectedItem != index {
            print("FAIL: \(language): \"\(layout.title)\" opens again as \"\(popup.titleOfSelectedItem ?? "nothing")\"")
        }
    }
}
// Titles saved by the former menus, and titles that name no grid.
for (title, expected) in [("5 \u{D7} 6 (30)", [5, 6]), ("2\u{D7}3 (6)", [2, 3]), ("3\u{445}3 (9)", [3, 3]), ("12x10", [12, 10]),
                          ("", []), ("0x4", []), ("5 6", []), ("x6", []), ("layout 2x2", [])] {
    let read = ViewerPrintPlan.dimensions(ofLayoutTitle: title).map { [$0.columns, $0.rows] } ?? []
    if read != expected { print("FAIL: \"\(title)\" is read as \(read)") }
}
''' % ', '.join(f'("{language}", [{", ".join(f"({json.dumps(title, ensure_ascii=False)}, {tag})" for *_, tag, title in menu)}])'
                for language, menu in menus.items())

with tempfile.TemporaryDirectory(prefix='horos-print-layouts-') as directory:
    source, binary = Path(directory) / 'main.swift', Path(directory) / 'check'
    source.write_text(program, encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-module-cache-path', str(Path(directory) / 'cache'), str(source),
                    str(ROOT / 'Modules/IsiXPreferences/Sources/PropertyListValue.swift'), '-o', str(binary)], check=True, timeout=300)
    ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
    failures += [line.removeprefix('FAIL: ') for line in ran.stdout.splitlines()]
    if ran.returncode:
        failures.append(f'the check stopped: {ran.returncode} {ran.stderr[-1000:]}')

if failures:
    print(*(f'FAIL: {failure}' for failure in failures), sep='\n')
    sys.exit(1)
print(f'ok: the {len(english)} layouts of the print sheet count the images they print in {len(menus)} languages, 29 or 30 images take 5x6 on one page, and the sheet opens on the last layout')
