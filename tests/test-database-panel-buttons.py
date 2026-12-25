#!/usr/bin/env python3
"""The three buttons at the lower left corner of the database window.

They take the place of the nib's one button, which was black on a dark window,
and the status line beside it gives them its room. Each shows or hides one
pane around the study list, through the browser's own commands where it has
one, and is in the accent colour while its pane is shown, whoever hid it: the
button, a menu or the divider.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import tempfile

import harness_defaults  # the harness's preferences stay in its own process
import process_graph_stand_in  # the layout reads the preferences through the process graph
import sources

ROOT = Path(__file__).resolve().parents[1]
toolbar = sources.source_text('BrowserToolbar')
install = toolbar[toolbar.index('    func install()'):]
assert 'DatabasePanelButtons.install(in: browser.horos_bottomSplit, browser: browser)' in install[:install.index('\n    }\n')], \
    'FAIL: the window does not install the buttons of its panes'
code = r'''
import AppKit
@MainActor final class BrowserController: NSObject {
    static var horizontal = false
    static func horizontalHistory() -> Bool { horizontal }
    var horos_splitDrawer, horos_splitViewHorz, horos_splitComparative: NSSplitView?
    var sent: [String] = []
    func flip(_ split: NSSplitView?, _ index: Int) { split!.subviews[index].isHidden.toggle(); split!.adjustSubviews() }
    @objc func drawerToggle(_ sender: Any?) { sent.append("drawer"); flip(horos_splitDrawer, 0) }
    @objc func comparativeToggle(_ sender: Any?) { sent.append("history"); flip(horos_splitComparative, Self.horizontal ? 0 : 1) }
}
@MainActor func panes(_ vertical: Bool) -> NSSplitView {
    let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
    split.isVertical = vertical
    split.dividerStyle = .thin
    for _ in 0..<2 { split.addSubview(NSView(frame: NSRect(x: 0, y: 0, width: vertical ? 449 : 900, height: vertical ? 600 : 299))) }
    split.adjustSubviews()
    return split
}
@MainActor func check(horizontal: Bool) {
    BrowserController.horizontal = horizontal
    let browser = BrowserController()
    browser.horos_splitDrawer = panes(true)
    browser.horos_splitViewHorz = panes(false)
    browser.horos_splitComparative = panes(!horizontal)
    // The bar as the nib has it.
    let bar = NSSplitView(frame: NSRect(x: 0, y: 0, width: 1043, height: 21)), side = NSView(frame: NSRect(x: 0, y: 0, width: 431, height: 21))
    let former = NSButton(image: NSImage(), target: browser, action: #selector(BrowserController.drawerToggle(_:)))
    former.frame = NSRect(x: 2, y: 2, width: 21, height: 17)
    let line = NSTextField(labelWithString: "Local Database")
    line.frame = NSRect(x: 27, y: 3, width: 400, height: 14)
    line.autoresizingMask = .width
    side.addSubview(former)
    side.addSubview(line)
    bar.addSubview(side)
    DatabasePanelButtons.install(in: bar, browser: browser)
    DatabasePanelButtons.install(in: nil, browser: browser)

    precondition(former.superview == nil && side.subviews.count == 2, "the nib's button is still there")
    let panel = side.subviews[0], buttons = panel.subviews.compactMap { $0 as? NSButton }
    let frames = buttons.map { $0.convert($0.bounds, to: side) }
    precondition(buttons.count == 3 && zip(frames, frames.dropFirst()).allSatisfy { $0.maxX <= $1.minX && $0.midY == $1.midY }, "the buttons are not side by side: \\(frames)")
    precondition(frames.allSatisfy { side.bounds.contains($0) && $0.width >= 16 } && buttons.allSatisfy { ($0.image?.size.width ?? 0) > 5 && $0.image?.isTemplate == true })
    precondition(line.frame.minX >= frames[2].maxX && line.frame.maxX == 427, "the status line is at \\(line.frame)")
    precondition(Set(buttons.map { $0.toolTip ?? "" }).count == 3 && buttons.allSatisfy { !($0.toolTip ?? "").isEmpty && !($0.accessibilityLabel() ?? "").isEmpty })

    func shown() -> [Bool] {
        for button in buttons {
            precondition(button.contentTintColor == (button.state == .on ? .controlAccentColor : .secondaryLabelColor), "the colour does not say the state")
        }
        return buttons.map { $0.state == .on }
    }
    precondition(shown() == [true, true, true])
    for index in 0..<3 {
        var expected = [true, true, true]
        expected[index] = false
        buttons[index].performClick(nil)
        precondition(shown() == expected, "after button \\(index): \\(shown())")
        let hidden = [!DatabaseBrowserLayout.isPaneShown(0, in: browser.horos_splitDrawer), !DatabaseBrowserLayout.isPaneShown(1, in: browser.horos_splitViewHorz),
                      !DatabaseBrowserLayout.isPaneShown(horizontal ? 0 : 1, in: browser.horos_splitComparative)]
        precondition(hidden == expected.map { !$0 }, "button \\(index) hides \\(hidden)")
        buttons[index].performClick(nil)
        precondition(shown() == [true, true, true], "button \\(index) does not show its pane again")
    }
    precondition(browser.sent == ["drawer", "drawer", "history", "history"], "\\(browser.sent)")
    // Hidden by something else.
    browser.drawerToggle(nil)
    precondition(shown() == [false, true, true], "a pane hidden by a menu leaves its button on")
    browser.flip(browser.horos_splitViewHorz, 1)
    precondition(shown() == [false, false, true], "a pane hidden by its divider leaves its button on")
}
MainActor.assumeIsolated {
    _ = NSApplication.shared
    check(horizontal: false)
    check(horizontal: true)
    print("PASS: three buttons in the corner show, hide and tell the panes of the database window")
}
'''
with tempfile.TemporaryDirectory(prefix='horos-panel-buttons-') as folder:
    work = Path(folder)
    (work / 'main.swift').write_text(harness_defaults.SWIFT + code)
    subprocess.run(['xcrun', 'swiftc', *process_graph_stand_in.swift_flags(work / 'isix'),
                    *(str(ROOT / 'Horos/Sources' / name) for name in ('DatabasePanelButtons.swift', 'DatabaseBrowserLayout.swift', 'NSSplitViewSave.swift')),
                    str(work / 'main.swift'), '-o', str(work / 'test')], check=True)
    subprocess.run([str(work / 'test')], check=True, timeout=60)
