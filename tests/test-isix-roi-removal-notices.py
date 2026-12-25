#!/usr/bin/env python3
"""ROIs a plugin removes by a criterion are told of once each.

IsiXViewerAdapter.removeROIs(matching:) posts OsirixRemoveROI with each ROI
before it leaves its list, which the ROI windows and plugins depend on, then
empties the lists, posts once that ROIs left and redraws once. A ROI posts
OsirixRemoveROI again as it is deallocated, so a removal of 5,000 ROIs gave
every observer of the application 10,000 notices.

The removal now lets the ROIs go inside ROI.releasingAnnounced, where a ROI
that is deallocated stays silent. Taken as they stand - removeROIs(matching:),
removeROI(_:) and take(_:out:together:) from IsiXViewerAdapter.swift, the
mark, the post and the deinit from ROI.swift - and compiled over a viewer that
has only its lists, this checks:

* 5,000 ROIs on 40 images removed by a criterion: 5,000 notices, one for each
  ROI, each while the ROI is still in its list; one notice that ROIs left;
  one redraw; the lists hold the ROIs the criterion left out; the ROIs
  removed are deallocated when the call returns;
* a ROI something else keeps is told of once in the removal, and says that it
  goes when it is released, after it;
* nothing found: no notice, no redraw;
* a ROI released outside a removal still says that it goes, and so does one
  removed alone by its identifier, once it left its list: the ROI manager
  hears of a single removal that way;
* the mark does not outlive the removal.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

SKIPPED = 2
ROOT = Path(__file__).resolve().parents[1]
failures = []

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)


def extract(text, pattern, what):
    found = re.search(pattern, text, re.S | re.M)
    if not found:
        raise SystemExit(f'FAIL: no {what}')
    return found.group(0)


adapter = (ROOT / 'Horos/Sources/IsiXViewerAdapter.swift').read_text(encoding='utf-8')
roi = (ROOT / 'Horos/Sources/ROI.swift').read_text(encoding='utf-8')

adapter_parts = [
    extract(adapter, r'^    private struct Found \{\n.*?^    \}\n', 'Found in IsiXViewerAdapter.swift'),
    extract(adapter, r'^    func removeROIs\(matching query: IsiXROIQuery\) throws -> Int \{\n.*?^    \}\n', 'removeROIs(matching:)'),
    extract(adapter, r'^    private func take\(_ found: \[Found\], out viewer: ViewerController, together: Bool\) \{\n.*?^    \}\n',
            'take(_:out:together:)'),
    extract(adapter, r'^    func removeROI\(_ id: IsiXROIID\) throws \{\n.*?^    \}\n', 'removeROI(_:)'),
]
roi_parts = [
    extract(roi, r'^    final func postOnMainThreadOnly\(_ name: Notification\.Name\) \{\n.*?^    \}\n', 'postOnMainThreadOnly in ROI.swift'),
    extract(roi, r'^    private static func marking\(_ key: String, _ body: \(\) -> Void\) \{\n.*?^    \}\n', 'marking in ROI.swift'),
    extract(roi, r'^    private static let announcedReleaseKey = .*?^    private static var releasesAnnounced: Bool \{[^\n]*\}\n',
            'releasingAnnounced in ROI.swift'),
    extract(roi, r'^    deinit \{\n.*?^    \}\n', 'deinit in ROI.swift'),
]
if 'postOnMainThreadOnly(.OsirixRemoveROI)' not in roi_parts[3]:
    failures.append('the deinit of ROI no longer posts OsirixRemoveROI; this test needs a new look')

PROGRAM = r'''
import Foundation

enum HorosObjCException {
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
}

/// A ROI with what its deinit touches, and its own notices as ROI.swift has them.
final class ROI: NSObject {
    let name: String
    var _parentROI: AnyObject?
    var isUnlistedCopy = false
    var _textureBuffer: UnsafeMutableRawPointer?
    nonisolated(unsafe) static var deallocated = 0

    init(_ name: String) { self.name = name }

    func prepareForRelease() { ROI.deallocated += 1 }
    func textureBufferHasChanged() {}

@@ROI@@
}

final class ViewerController {
    var lists: [NSMutableArray] = []
    var redraws = 0
    func needsDisplayUpdate() { redraws += 1 }
}

/// How many times the viewer was told, before its lists change, that a plugin edits them (tests/test-isix-plugin-roi-undo.py).
enum PluginROIUndo { nonisolated(unsafe) static var edits = 0; static func willChange(_ viewer: ViewerController) { edits += 1 } }
struct IsiXROIQuery { var namePrefix: String }
struct IsiXROIID: Hashable { var rawValue: String }
enum IsiXPluginError: Error { case roiNotFound }

final class Adapter {
    typealias ROIList = NSMutableArray
    struct Place { let phase: Int; let slice: Int }
    struct Located { let viewer: ViewerController; let slice: Int; let phase: Int }
    let viewer = ViewerController()

    func openViewer() throws -> ViewerController { viewer }

    private func find(matching query: IsiXROIQuery, in viewer: ViewerController) -> [Found] {
        var found: [Found] = []
        for (slice, list) in viewer.lists.enumerated() {
            for case let roi as ROI in list where roi.name.hasPrefix(query.namePrefix) {
                found.append(Found(roi: roi, list: list, place: Place(phase: 0, slice: slice)))
            }
        }
        return found
    }

    private func find(_ id: IsiXROIID) throws -> (ROI, ROIList, Located) {
        for (slice, list) in viewer.lists.enumerated() {
            for case let roi as ROI in list where roi.name == id.rawValue {
                return (roi, list, Located(viewer: viewer, slice: slice, phase: 0))
            }
        }
        throw IsiXPluginError.roiNotFound
    }

@@ADAPTER@@
}

var failed = false
func expect(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); failed = true }
}

let adapter = Adapter()
let center = NotificationCenter.default
/// The notices of each ROI, by its name, and how many found their ROI still in a list.
var notices: [String: Int] = [:]
var listed = 0
var arrays = 0
let removal = center.addObserver(forName: .OsirixRemoveROI, object: nil, queue: nil) { note in
    guard let roi = note.object as? ROI else { return }
    expect(note.userInfo == nil, "a removal must not carry the added detail")
    notices[roi.name, default: 0] += 1
    if adapter.viewer.lists.contains(where: { $0.indexOfObjectIdentical(to: roi) != NSNotFound }) { listed += 1 }
}
let left = center.addObserver(forName: .OsirixROIRemovedFromArray, object: nil, queue: nil) { _ in arrays += 1 }

// 5,000 ROIs of a plugin and 40 of the user on 40 images.
let images = 40, each = 125
for image in 0..<images {
    let list = NSMutableArray()
    list.add(ROI("user-\(image)"))
    for index in 0..<each { list.add(ROI("batch-\(image)-\(index)")) }
    adapter.viewer.lists.append(list)
}
/// A ROI of the batch that something else keeps: a window that shows it.
var kept: ROI? = adapter.viewer.lists[3][7] as? ROI
let keptName = kept?.name ?? ""

let removed = try adapter.removeROIs(matching: IsiXROIQuery(namePrefix: "batch-"))
let total = images * each
expect(removed == total, "removed \(removed) of \(total)")
expect(notices.count == total && notices.values.allSatisfy { $0 == 1 }, "\(notices.values.reduce(0, +)) notices of removal for \(total) ROIs, of \(notices.count) ROIs")
expect(listed == total, "\(listed) of the notices found their ROI still in its list")
expect(arrays == 1, "\(arrays) notices that ROIs left, not one")
expect(adapter.viewer.redraws == 1, "\(adapter.viewer.redraws) redraws, not one")
expect(PluginROIUndo.edits == 1, "\(PluginROIUndo.edits) states recorded for one removal")
expect(adapter.viewer.lists.allSatisfy { $0.count == 1 && ($0[0] as? ROI)?.name.hasPrefix("user-") == true }, "the lists do not hold the ROIs left out, and only them")
expect(ROI.deallocated == total - 1, "\(ROI.deallocated) ROIs deallocated when the removal returned, not \(total - 1)")

// The ROI kept elsewhere goes later, and says so then.
kept = nil
expect(ROI.deallocated == total && notices[keptName] == 2 && notices.values.reduce(0, +) == total + 1,
       "a ROI kept past its removal did not say that it went: \(notices[keptName] ?? 0) notices of it, \(notices.values.reduce(0, +)) in all")

// Nothing found.
notices = [:]; arrays = 0; adapter.viewer.redraws = 0
expect(try adapter.removeROIs(matching: IsiXROIQuery(namePrefix: "nobody")) == 0 && notices.isEmpty && arrays == 0 && adapter.viewer.redraws == 0
       && PluginROIUndo.edits == 1,
       "a removal that finds nothing told or drew something")

// The mark is gone: a ROI released now says that it goes.
autoreleasepool { _ = ROI("loose") }
expect(notices["loose"] == 1, "a ROI released after a removal is silent: the mark outlived it")

// One ROI removed by its identifier: told as it leaves and, out of its list, as it goes.
notices = [:]; listed = 0
try adapter.removeROI(IsiXROIID(rawValue: "user-5"))
expect(notices["user-5"] == 2 && listed == 1 && arrays == 0, "a ROI removed alone: \(notices["user-5"] ?? 0) notices, \(listed) in its list, \(arrays) for the lists")
expect(adapter.viewer.lists[5].count == 0, "the ROI removed alone is still in its list")

center.removeObserver(removal)
center.removeObserver(left)
if failed { exit(1) }
print("ok")
'''

with tempfile.TemporaryDirectory(prefix='isix-roi-removal-') as folder:
    work = Path(folder)
    program = PROGRAM.replace('@@ROI@@', '\n'.join(roi_parts)).replace('@@ADAPTER@@', '\n'.join(adapter_parts))
    (work / 'main.swift').write_text(program)
    subprocess.run(['xcrun', 'clang', '-fobjc-arc', '-c', ROOT / 'Horos/Sources/Notifications.m',
                    '-o', work / 'Notifications.o'], check=True)
    built = subprocess.run(['xcrun', 'swiftc', '-Onone', '-swift-version', '5', '-suppress-warnings',
                            '-import-objc-header', ROOT / 'Horos/Sources/Notifications.h', work / 'Notifications.o',
                            str(work / 'main.swift'), '-o', str(work / 'removal')], capture_output=True, text=True, timeout=600)
    if built.returncode != 0:
        raise SystemExit('FAIL: the removal does not compile with its stand-ins\n' + built.stderr[-6000:])
    ran = subprocess.run([str(work / 'removal')], capture_output=True, text=True, timeout=120)
    failures += [line[len('FAIL: '):] for line in ran.stdout.splitlines() if line.startswith('FAIL: ')]
    if ran.returncode != 0 and not failures:
        failures.append('the removal program ended with %d\n%s' % (ran.returncode, (ran.stdout + ran.stderr)[-3000:]))

for failure in failures:
    print('FAIL: ' + failure)
if failures:
    raise SystemExit(1)
print('ok: ROIs removed by a criterion are told of once each, in their lists, with one notice for the lists and one redraw; '
      'a ROI kept elsewhere, or removed alone, still says when it goes')
