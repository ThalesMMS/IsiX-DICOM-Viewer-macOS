#!/usr/bin/env python3
"""The Mouse button function palettes draw as framed segments.

Every viewer's tool matrix is a radio matrix of bordered square bevel buttons.
Inside a macOS 26 toolbar such a button is drawn as a glass button: the
selected tool becomes an accent circle wider than its segment and the others
lose their frame. `ToolbarPolicy.prepare` makes those cells `ToolPaletteCell`,
which frames each tool as a segment, fills the selected one with the accent
colour over the whole segment, and keeps the icon the same size in every state.

Settings -> Viewers can bring back AppKit's accent circle: with
`ToolPaletteSelectionStyle` at 1 the cell draws as a plain button cell, and
open palettes are redrawn when the preference changes.
"""
import re
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sources = [
    root / 'Horos/Sources/ToolbarPolicy.swift',
    root / 'Horos/Sources/ToolbarImage.swift',
    root / 'Horos/Sources/ToolbarMenuBridge.swift',
]
for source in sources:
    assert source.is_file(), f'missing {source}'

# The tool palette each viewer puts in its toolbar, by matrix id. They must
# stay what ToolPaletteCell.isToolPalette recognises: a radio matrix (no
# `mode` attribute) whose cells are bordered square bevel buttons with an image.
tool_matrices = {
    'Viewer.xib': ('24',),
    'MPR.xib': ('700',),
    'VR.xib': ('243',),
    'Endoscopy.xib': ('41', '59'),
    'CPR.xib': ('700',),
    'OrthogonalMPR.xib': ('62',),
    'PETCT.xib': ('39',),
}
for name, ids in tool_matrices.items():
    # Japanese has no copy of these nibs: the English ones load there.
    for language in ('en',):
        xib = root / 'Horos/Resources' / f'{language}.lproj' / name
        text = xib.read_text(encoding='latin-1')
        for matrix_id in ids:
            at = text.index(f'id="{matrix_id}"')
            start = text.rfind('<matrix ', 0, at)
            end = text.index('</matrix>', at)
            matrix = text[start:end]
            head = matrix.split('>', 1)[0]
            assert f'id="{matrix_id}"' in head, f'{xib}: {matrix_id} is not a matrix'
            assert ' mode=' not in head, f'{xib}: tool matrix {matrix_id} is no longer a radio matrix'
            spacing = re.search(r'<size key="intercellSpacing" width="([-0-9.]+)"', matrix)
            assert spacing and float(spacing.group(1)) == -2, f'{xib}: tool matrix {matrix_id} spacing changed'
            cells = re.findall(r'<buttonCell (?!key="prototype")[^>]*>', matrix)
            assert cells, f'{xib}: tool matrix {matrix_id} has no cells'
            for cell in cells:
                assert 'bezelStyle="regularSquare"' in cell and 'borderStyle="border"' in cell and ' image="' in cell, \
                    f'{xib}: tool matrix {matrix_id} has a cell ToolPaletteCell would not adopt: {cell}'

# The choice is offered in Settings -> Viewers and starts on the frames.
for language in ('Base', 'ja-JP'):
    pane = (root / 'Preference Panes/OSIViewerPreferencePane' / f'{language}.lproj/OSIViewerPreferencePanePref.xib').read_text()
    assert pane.count('name="selectedTag" keyPath="values.ToolPaletteSelectionStyle"') == 1, language
    popup = pane[pane.index('id="tool-style-popup"'):pane.index('</popUpButton>', pane.index('id="tool-style-popup"'))]
    assert 'id="tool-style-framed"' in popup and 'tag="1" id="tool-style-circle"' in popup, language
import sys  # noqa: E402
sys.path.insert(0, str(Path(__file__).resolve().parent))
import default_preferences  # noqa: E402
assert default_preferences.registered().get('ToolPaletteSelectionStyle') == '0'

code = r'''
import AppKit
import ObjectiveC

@MainActor func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); exit(1) }
}

// The code under test is the main actor's.
MainActor.assumeIsolated {
_ = NSApplication.shared

// A tool palette as the xibs build it, next to the Left/Right radios.
let images = ["WLWW", "Move", "Zoom"].map { _ in NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
    NSColor.black.setFill(); rect.fill(); return true } }
let prototype = NSButtonCell()
prototype.setButtonType(.pushOnPushOff)
let tools = NSMatrix(frame: NSRect(x: 2, y: 2, width: 92, height: 33), mode: .radioModeMatrix, prototype: prototype, numberOfRows: 1, numberOfColumns: 3)
tools.cellSize = NSSize(width: 32, height: 33)
tools.intercellSpacing = NSSize(width: -2, height: 0)
for (column, image) in images.enumerated() {
    let cell = tools.cell(atRow: 0, column: column) as! NSButtonCell
    cell.bezelStyle = .regularSquare
    cell.isBordered = true
    cell.imagePosition = .imageOnly
    cell.image = image
    cell.tag = column
}
tools.selectCell(atRow: 0, column: 1)
let radios = NSMatrix(frame: NSRect(x: 2, y: 36, width: 154, height: 18), mode: .radioModeMatrix, prototype: NSButtonCell(), numberOfRows: 1, numberOfColumns: 2)
for case let cell as NSButtonCell in radios.cells { cell.setButtonType(.radio) }
let container = NSView(frame: NSRect(x: 0, y: 0, width: 199, height: 56))
container.addSubview(tools)
container.addSubview(radios)
let toolsItem = NSToolbarItem(itemIdentifier: .init("tools"))
toolsItem.view = container
ToolbarPolicy.prepare(toolsItem)
check(tools.cells.allSatisfy { $0 is ToolPaletteCell }, "every tool becomes a segment")
check(!radios.cells.contains { $0 is ToolPaletteCell }, "the Left/Right Button radios are not a tool palette")
check((tools.cell(withTag: 1) as? NSButtonCell)?.state == .on && tools.selectedTag() == 1, "adoption keeps the selection")
ToolbarPolicy.prepare(toolsItem)
check(tools.cells.allSatisfy { object_getClass($0) == ToolPaletteCell.self }, "a second prepare leaves the palette alone")

// Segments tile: each owns 30 pt, the separator is shared, nothing overlaps.
let segments = (0..<3).map { ToolPaletteCell.segmentRect(forCellFrame: tools.cellFrame(atRow: 0, column: $0), in: tools) }
for (index, segment) in segments.enumerated() {
    check(segment.width == 30 && segment.height == 33, "segment \(index) is \(segment)")
    if index > 0 { check(segments[index - 1].maxX == segment.minX, "segments \(index - 1) and \(index) must share an edge") }
}
// The icon box does not depend on the state.
let fitted = ToolPaletteCell.imageRect(for: NSSize(width: 64, height: 64), in: segments[1].insetBy(dx: 3, dy: 3))
check(fitted.width == 24 && fitted.height == 24, "a square icon fills the inset segment, got \(fitted)")
check(abs(fitted.midX - segments[1].midX) <= 0.5 && abs(fitted.midY - segments[1].midY) <= 0.5, "the icon is centred in its segment")

// Drawn, the selection covers its segment and only its segment, in both appearances.
@MainActor func pixel(_ rep: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> NSColor {
    rep.colorAt(x: Int(x * CGFloat(rep.pixelsWide) / tools.bounds.width),
                y: Int(y * CGFloat(rep.pixelsHigh) / tools.bounds.height))!.usingColorSpace(.deviceRGB)!
}
@MainActor func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
    abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) + abs(a.alphaComponent - b.alphaComponent)
}
for name in [NSAppearance.Name.aqua, .darkAqua] {
    let appearance = NSAppearance(named: name)!
    tools.appearance = appearance
    var rep: NSBitmapImageRep!
    appearance.performAsCurrentDrawingAppearance {
        rep = tools.bitmapImageRepForCachingDisplay(in: tools.bounds)!
        tools.cacheDisplay(in: tools.bounds, to: rep)
    }
    // Inside the segment, between its frame and the icon (flipped matrix: y from the top).
    let selectedCorner = pixel(rep, segments[1].minX + 2.5, 2.5)
    let otherCorner = pixel(rep, segments[2].minX + 2.5, 2.5)
    check(distance(selectedCorner, otherCorner) > 0.3, "\(name.rawValue): the selected tool is not evident (\(selectedCorner) vs \(otherCorner))")
    check(distance(pixel(rep, segments[0].minX + 2.5, 2.5), otherCorner) < 0.05, "\(name.rawValue): the selection spills out of its segment")
    let separator = pixel(rep, segments[2].minX + 0.5, 16)
    check(distance(separator, pixel(rep, segments[2].minX + 2.5, 16)) > 0.1, "\(name.rawValue): tools must be framed as segments")
}

// The accent circle. The cell hands the drawing back to AppKit, so the
// tools are no longer framed, and an open palette is redrawn on the change.
@MainActor func render() -> NSBitmapImageRep {
    let rep = tools.bitmapImageRepForCachingDisplay(in: tools.bounds)!
    tools.cacheDisplay(in: tools.bounds, to: rep)
    return rep
}
tools.appearance = NSAppearance(named: .darkAqua)
check(ToolPaletteCell.drawsFramedSegments, "the frames are the default")
let framed = render()
// A view outside any window ignores needsDisplay; a toolbar's views are in one.
let host = NSWindow(contentRect: container.frame, styleMask: [.titled], backing: .buffered, defer: true)
host.contentView!.addSubview(container)
tools.needsDisplay = false
UserDefaults.standard.setVolatileDomain(["ToolPaletteSelectionStyle": 1], forName: UserDefaults.argumentDomain)
NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
check(!ToolPaletteCell.drawsFramedSegments, "style 1 is the accent circle")
check(tools.needsDisplay, "an open palette is redrawn when the style changes")
let circle = render()
let separatorFramed = pixel(framed, segments[2].minX + 0.5, 16)
let separatorCircle = pixel(circle, segments[2].minX + 0.5, 16)
check(distance(separatorFramed, separatorCircle) > 0.1, "with the circle the tools are not framed")
check(tools.cells.allSatisfy { $0 is ToolPaletteCell }, "the cells stay adopted, so switching back needs no reopening")
UserDefaults.standard.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
check(ToolPaletteCell.drawsFramedSegments, "back to the frames")

// The planar volume tool is inserted before the ROI cell, even when the
// toolbar is rebuilt. Read the actual icon and check the drawn segment.
let bone = NSImage(contentsOfFile: CommandLine.arguments[1])!
let roiCell = tools.cells.last!
tools.selectCell(withTag: roiCell.tag)
for _ in 0..<2 {
    ToolPaletteCell.insertBeforeROI(in: tools, tag: 21, image: bone, title: "Remove Bone", help: "Remove Bone")
    ToolbarPolicy.prepare(toolsItem)
}
check(tools.numberOfColumns == 4 && tools.cells.last === roiCell && tools.selectedCell() === roiCell,
      "adding the bone tool preserves the selected ROI and the last column")
let inserted = tools.cell(atRow: 0, column: 2)!
check(inserted.tag == 21 && inserted is ToolPaletteCell && inserted.image?.isTemplate == true,
      "the bone tool has template artwork in its own segment")
check(tools.bounds.width == 122 && tools.toolTip(for: inserted) == "Remove Bone",
      "the palette grows one step and the tool has its own help")
tools.selectCell(withTag: 21)
for name in [NSAppearance.Name.aqua, .darkAqua] {
    tools.appearance = NSAppearance(named: name)!
    tools.appearance!.performAsCurrentDrawingAppearance {
        let rep = render()
        let frame = tools.cellFrame(atRow: 0, column: 2)
        let background = pixel(rep, frame.minX + 3, 3)
        let ink = (5...27).flatMap { y in (5...26).map { x in
            distance(pixel(rep, frame.minX + CGFloat(x), CGFloat(y)), background)
        } }.filter { $0 > 0.35 }
        check(ink.count > 12, "the bone icon is visible on the selected background in \(name.rawValue)")
    }
}

print("PASS: tool palettes drawn as segments, or as AppKit's circle when chosen")
}
'''

with tempfile.TemporaryDirectory(prefix='horos-tool-palette-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(code)
    subprocess.run([
        'xcrun', 'swiftc', '-swift-version', '5',
        *[str(s) for s in sources], str(folder / 'main.swift'),
        '-framework', 'AppKit',
        '-o', str(folder / 'test'),
    ], check=True)
    subprocess.run([str(folder / 'test'), str(root / 'Horos/Resources/Icons/bonesRemoval.pdf')], check=True)

print('PASS: Mouse button function palettes draw as framed segments')
