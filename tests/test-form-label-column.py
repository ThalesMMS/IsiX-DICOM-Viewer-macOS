#!/usr/bin/env python3
"""The labels of a HorosFormView are shown whole. The column of the labels is as
wide as the widest one, in whole points, and a label keeps to one line: a label
that wrapped hid its second line, as the SUV sheet did with the origin of its
decay reference."""
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MAIN = r'''
import AppKit

func check(_ value: Bool, _ message: String) {
    if !value { print("FAIL: \(message)"); exit(1) }
}
let _ = NSApplication.shared
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
let form = HorosFormView(frame: NSRect(x: 0, y: 0, width: 427, height: 170))
window.contentView!.addSubview(form)
let titles = ["Patient's weight (Kg):", "Injected Dose (MBq):", "Corrected Dose (MBq):", "Injection Time:", "Acquisition Time:", "Half-Life (min.):"]
for (index, title) in titles.enumerated() {
    form.addRow()
    form.cell(at: index)!.title = title
}
for size: CGFloat in [NSFont.systemFontSize, NSFont.smallSystemFontSize, 12.5] {
    for title in ["Reference (SeriesTime):", "Reference (AcquisitionTime):", "Reference (Edited):", "Acquisition Time:", "R:", "Référence (modifiée) :", "基準(AcquisitionTime):"] {
        let labels = form.subviews.compactMap { $0 as? NSTextField }.filter { !($0 is HorosFormField) }
        for label in labels {
            label.font = NSFont.systemFont(ofSize: size)
            // What a nib gives: a label of text that wraps.
            label.cell!.wraps = true
            label.cell!.isScrollable = false
        }
        form.cell(at: 4)!.title = title
        for label in labels {
            let tall = NSRect(x: 0, y: 0, width: label.frame.width, height: 1000)
            check(label.cell!.cellSize(forBounds: tall).height <= label.cell!.cellSize.height + 0.01, "«\(label.stringValue)» wraps at \(size) points beside «\(title)»")
            check(label.frame.width == label.frame.width.rounded(), "the column of «\(title)» has a fraction of a point")
            check(label.cell!.usesSingleLineMode, "«\(label.stringValue)» may take a second line")
        }
        check(form.cell(at: 4)!.frame.minX >= labels[0].frame.maxX + 8, "the fields start over the labels")
        check(form.cell(at: 4)!.frame.maxX <= form.bounds.maxX, "the fields leave the form")
    }
}
print("PASS: the label column follows its widest label in whole points and no label wraps")
'''

with tempfile.TemporaryDirectory(prefix='horos-form-labels-') as tmp:
    main = Path(tmp) / 'main.swift'
    main.write_text(MAIN)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-default-isolation', 'MainActor', '-framework', 'AppKit', str(ROOT / 'Horos/Sources/HorosModernControls.swift'),
                    str(main), '-o', f'{tmp}/probe'], check=True)
    raise SystemExit(subprocess.run([f'{tmp}/probe'], timeout=60).returncode)
