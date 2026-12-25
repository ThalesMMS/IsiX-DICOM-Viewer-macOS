#!/usr/bin/env python3
"""Two series are two windows, and the preference that says otherwise is asked.

Three things have to hold together for several series to be several viewers, and
each was measured at runtime before being written down here.

macOS groups new windows into tabs when the user sets "Prefer tabs: always".
`AppController` opts the whole application out, so with that global preference
set to `always` four open viewers reported `tabbedWindows` nil and four distinct
single-window tab groups.

Opening a *series* must make a window rather than reuse one: `databaseOpenStudy:`
(Swift, in BrowserController+DatabaseDragExport.swift) passes
`viewer: nil`, and `openViewerFromImages:` only calls `changeImageData:` on
a viewer it was handed.

And the XML-RPC open path must keep *asking* whether to close what is already
open, instead of closing it unconditionally. That preference is the Listener
checkbox "Automatically close all 2D Viewers before displaying studies with
XML-RPC orders", registered as 1. With it on, three DisplaySeries calls leave one
viewer - the debugger showed `closeAllWindows` called from
`_onMainThreadOpenObjectsWithIDs:` - and with it off the same three calls leave
three, tiled side by side. Hard-wiring that call would take the only scriptable
way to open several viewers with it.
"""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import class_text, source_text  # noqa: E402
failures = []


def strip(text):
    text = re.sub(r'//[^\n]*', '', text)
    return re.sub(r'/\*.*?\*/', '', text, flags=re.S)


# AppController is Swift: the tabbing policy is read in its Swift spelling.
application = strip(class_text('AppController'))
# databaseOpenStudy: is Swift: the browser hands it to its ViewerOpener.
browser = strip(source_text('BrowserController+DatabaseDragExport'))
opener = strip(source_text('ViewerOpener'))
# The XML-RPC interface is Swift; the main-thread open is XMLRPCInterface+Opening.swift.
rpc = strip(class_text('XMLRPCInterface'))

# --- the application refuses macOS window tabs -------------------------------
tabbing = re.search(r'NSWindow\s*\.\s*allowsAutomaticWindowTabbing\s*=\s*(\w+)', application)
if not tabbing:
    failures.append('nothing switches off automatic window tabbing, so "Prefer tabs: always" '
                    'collects the viewers into one tabbed window')
elif tabbing.group(1) != 'false':
    failures.append('automatic window tabbing is set to %r rather than false' % tabbing.group(1))
else:
    before = application[:tabbing.start()]
    if 'applicationDidFinishLaunching' not in before:
        failures.append('the tabbing policy is set outside application start-up, so windows made '
                        'earlier would still be tabbed')

# --- opening a series makes a viewer rather than taking one ------------------
at = browser.find('@objc(databaseOpenStudy:)\n    func databaseOpenStudy(_ item: NSManagedObject!)')
facade = browser[at:at + 200] if at >= 0 else ''
at = opener.find('func openStudy(_ item: NSManagedObject?, request: ViewerOpeningRequest? = nil) {')
opening = opener[at:at + 1400] if at >= 0 and 'viewerOpener.openStudy(item)' in facade else ''
if not opening:
    failures.append('databaseOpenStudy: is gone')
elif not re.search(r'open\([^\n]*,\s*movie:\s*false\s*,\s*viewer:\s*nil\s*,\s*request:\s*request\s*\)', opening):
    failures.append('opening a series no longer asks for a new viewer, so the second series would '
                    'replace the first in the same window')

# --- and the documented preference is still consulted ------------------------
at = rpc.find('@objc(_onMainThreadOpenObjectsWithIDs:)')
opener = rpc[at:at + 1200] if at >= 0 else ''
if not opener:
    failures.append('the XML-RPC open entry point is gone')
else:
    closing = opener.find('closeAllWindows()')
    if closing < 0:
        failures.append('the XML-RPC open path no longer offers to close the open viewers')
    else:
        guard = opener[:closing]
        # The catalog's key of CloseAllWindowsBeforeXMLRPCOpen.
        if 'NetworkPreferences.closeAllWindowsBeforeXMLRPCOpen' not in guard:
            failures.append('the XML-RPC open path closes every viewer without asking the '
                            'CloseAllWindowsBeforeXMLRPCOpen preference, so several series can no '
                            'longer be opened from a script')

sys.path.insert(0, str(Path(__file__).resolve().parent))
import default_preferences  # noqa: E402
defaults = default_preferences.registered()
if 'CloseAllWindowsBeforeXMLRPCOpen' not in defaults:
    failures.append('the preference has no registered default, so its meaning depends on whether '
                    'the user has ever seen the Listener pane')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: window tabbing is refused at start-up, opening a series asks for its own viewer, and '
      'the XML-RPC path still consults the preference that closes the others')
