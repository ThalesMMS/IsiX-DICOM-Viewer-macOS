#!/usr/bin/env python3
"""The toolbar panel is as tall as its toolbar, not as tall as a number from 2009.

When the 2D viewer's toolbar is detached into its own panel across the top of the
screen, two constants decided the geometry:

    static int fixedHeight = 100;                                  // ToolbarPanel.m
    screenFrame.size.height -= 78;  //[[AppController toolbarFor…] // AppController.m

78 is 100 minus a 22-point menu bar, frozen in place beside the expression it
replaced. Both halves have moved since. The toolbar draws an icon and a label in
the expanded style at the current system font, and on macOS 26 that needs more
than a hundred points: the panel's `contentLayoutRect` came back **zero points
tall**, which is AppKit saying the title bar and the toolbar had already taken
everything the window had. What did not fit was the bottom of the labels - a
capture of the panel had lit pixels on its very last row, the descenders of
"Cloud Report" and "Key Image" cut against the windows tiled underneath.

So the panel asks AppKit what its chrome takes, keeps 100 only as a floor, and
the tiling subtracts what the panel actually reserves instead of 78.

ToolbarPanelController is Swift (ToolbarPanel.swift): the checks read
its Swift spelling, where the floor is `fixedHeightFloor` because `fixedHeight`
names the method. The tiling's area is ViewerWindowArranger's, read there.
"""
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sources

root = Path(__file__).resolve().parents[1]
failures = []


def strip(text):
    text = re.sub(r'//[^\n]*', '', text)
    return re.sub(r'/\*.*?\*/', '', text, flags=re.S)


def method(code, signature):
    """The body of a Swift method, braces included; '' when it is gone."""
    at = code.find(signature)
    if at < 0:
        return ''
    opening = code.index('{', at)
    depth = 0
    for index in range(opening, len(code)):
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        if depth == 0:
            return code[opening:index + 1]
    return ''


panel = sources.source_text('ToolbarPanel')
application = sources.source_text('AppController')
code = strip(panel)

if not re.search(r'@objc\(heightForPanelWindow:\)\s*public class func heightForPanelWindow\(_ window: NSWindow\?\) -> Int', code):
    failures.append('the panel does not offer to measure a window, so nothing can ask AppKit '
                    'what the toolbar takes')

body = method(code, 'class func heightForPanelWindow(')
if not body:
    failures.append('heightForPanelWindow: is gone')
elif 'frameRect(forContentRect:' not in body:
    failures.append('the height is not asked of AppKit, so it cannot follow the toolbar style, '
                    'the system font or the labels')

body = method(code, 'public func fixedHeight() -> Int')
if not body:
    failures.append('fixedHeight is gone')
else:
    if 'heightForPanelWindow' not in body:
        failures.append('fixedHeight answers without measuring, so the panel is whatever the '
                        'constant says and the labels are cut again')
    if re.search(r'return\s+fixedHeightFloor\b', body):
        failures.append('fixedHeight still returns the constant')

# The floor has to stay: a window that cannot be measured must not shrink the panel.
body = method(code, 'public class func panelHeight() -> Int')
if not body or 'fixedHeightFloor' not in body:
    failures.append('nothing keeps the historical 100 as a floor, so an unmeasurable window '
                    'would give a panel of no height at all')

for which in ('public func exposedHeight() -> Int', 'public class func exposedHeight() -> Int'):
    body = method(code, which)
    if not body:
        failures.append('%s is gone' % which)
    elif 'panelHeight' not in body and 'ToolbarPanelController.exposedHeight(on: viewer?.window?.screen)' not in body:
        failures.append('%s still computes from the constant, so the room left for the viewers '
                        'does not follow the panel' % which)

if '@objc(toolbarDidChange:)' not in panel or 'func toolbarDidChange(_ aNotification: Notification?)' not in panel:
    failures.append('customizing the toolbar does not remasure the panel')

# And the tiling takes its number from the panel rather than from 78.
useful = method((Path(__file__).resolve().parents[1] / 'Horos/Sources/ViewerWindowArranger.swift').read_text(),
                'static func usefulRect(for screen: NSScreen?, showFloatingWindows: Bool) -> NSRect')
if not useful:
    failures.append('usefullRectForScreen:showFloatingWindows: is gone')
else:
    if re.search(r'screenFrame\.size\.height\s*-=\s*(CGFloat\(\s*)?\d', useful):
        failures.append('the tiling still subtracts a literal height for the toolbar panel, so '
                        'the two numbers drift apart and the windows cover the labels')
    if 'ToolbarPanelController.exposedHeight(on: screen)' not in useful:
        failures.append('the tiling does not ask the panel how much room it takes')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: the panel measures its own toolbar, keeps 100 only as a floor, and the tiling leaves '
      'room by asking the panel')
