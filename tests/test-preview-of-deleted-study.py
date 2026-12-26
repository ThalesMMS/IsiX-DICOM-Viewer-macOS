#!/usr/bin/env python3
"""The preview outlives the deletion of the study whose thumbnails it waits for.

The web portal, an XML-RPC request and the automatic cleaning delete studies
outside the database window. When the study was the one selected and its first
thumbnail was still being made, the frames arrived for a row that had no files
left. The view then looked for the row of its image: the place of the frame
among the frames, read in the empty list of files. That list is a Swift array,
which ends the application when read past its end, where an NSArray raises an
exception the callers catch.

`seriesObj`, `imageObj` and `studyObj` of DCMView+Capture.swift are compiled as
they are, with the real SeriesDisplay rule, over doubles of the view and its
rows. Checked with an empty Swift list, a list shorter than the frames, no list,
and a whole one. Read in the source: the preview hands the view no frames for a
row without files.

`<git revision>` as an optional argument reads DCMView+Capture.swift and
BrowserPreviewPane.swift from that revision, the negative control.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

ROOT = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(ROOT), 'show', f'{revision}:{path}']).decode('utf-8')
    return (ROOT / path).read_text(encoding='utf-8')


def member(source, start):
    at = source.index(start)
    return source[at:source.index('\n    }\n', at) + 7]


if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

failures = []
pane = member(read('Horos/Sources/BrowserPreviewPane.swift'), '    private func showPreviewList() {')
if 'let hasFiles = files?.count ?? 0 > 0' not in pane or 'setPixels(hasFiles ? browser.horos_previewPix : nil,' not in pane:
    failures.append('the preview hands the view the frames of a row without files')

capture = read('Horos/Sources/DCMView+Capture.swift')
starts = ['    public dynamic func imageObj()', '    public dynamic func seriesObj()', '    public dynamic func studyObj()',
          '    private func indexOfShownPix()', '    private func listedImage(at index: Int)']
members = '\n'.join(member(capture, start) for start in starts if start in capture)

DOUBLES = r'''
import Foundation

final class DicomStudy: NSObject {}
final class DicomSeries: NSObject { @objc dynamic var study: DicomStudy? = DicomStudy() }
final class DicomImage: NSObject { let series: DicomSeries? = DicomSeries() }
/// Its own row is asked for only where the view has no place for it.
final class DCMPix: NSObject {
    let row = DicomImage()
    func imageObj() -> DicomImage? { row }
    func seriesObj() -> DicomSeries? { row.series }
    func studyObj() -> DicomStudy? { row.series?.study }
}

class DCMView: NSObject {
    var horos_dcmFilesList: NSArray?
    var horos_dcmPixList: NSMutableArray?
    var horos_curImage: Int32 = 0
    var curDCM: DCMPix?
    func warnIfNotOnMainThread() {}
MEMBERS
}
'''

MAIN = r'''
import Foundation

var failed = false
func check(_ condition: Bool, _ message: String) {
    if !condition { failed = true; print("FAIL:", message) }
}
func view(frames: Int, files: NSArray?, shown: Int, current: Int) -> DCMView {
    let view = DCMView(), pixels = (0..<frames).map { _ in DCMPix() }
    view.horos_dcmPixList = NSMutableArray(array: pixels)
    view.horos_dcmFilesList = files
    view.curDCM = pixels[shown]
    view.horos_curImage = Int32(current)
    return view
}
func rows(_ count: Int) -> [Any] { (0..<count).map { _ in DicomImage() } }

for (what, files) in [("no file left", rows(0) as NSArray), ("fewer files than frames", rows(1) as NSArray), ("no list", nil)] as [(String, NSArray?)] {
    print("checking:", what)
    fflush(stdout)
    let view = view(frames: 2, files: files, shown: 1, current: 1)
    check(view.seriesObj() == nil, "\(what): a series")
    check(view.studyObj() == nil, "\(what): a study")
    // The lists do not match: the image is the frame's own.
    check(view.imageObj() === view.curDCM?.row, "\(what): not the image of the frame")
}

// Both lists empty or missing, as in a view that shows nothing.
let empty = DCMView()
empty.horos_dcmFilesList = rows(0) as NSArray
check(empty.seriesObj() == nil && empty.studyObj() == nil && empty.imageObj() == nil, "a view without images has a row")

let files = rows(3) as NSArray
for current in [2, -1] {
    let whole = view(frames: 3, files: files, shown: 2, current: current), row = files[2] as! DicomImage
    check(whole.imageObj() === row && whole.seriesObj() === row.series && whole.studyObj() === row.series?.study,
          "the row of the image shown is not the one of its place, with \(current) as the current image")
}
// A frame that is not in the list of the view answers for itself.
let other = view(frames: 3, files: files, shown: 0, current: -1)
other.curDCM = DCMPix()
check(other.imageObj() === other.curDCM?.row && other.seriesObj() === other.curDCM?.row.series, "a frame out of the list has another row")

if failed { exit(1) }
'''

with tempfile.TemporaryDirectory(prefix='horos-deleted-preview-') as tmp:
    work = Path(tmp)
    (work / 'Doubles.swift').write_text(DOUBLES.replace('MEMBERS', members))
    (work / 'main.swift').write_text(MAIN)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(work / 'Doubles.swift'), str(work / 'main.swift'),
                    str(ROOT / 'Modules/IsiXImaging/Sources/ViewSeries/SeriesDisplay.swift'), '-o', str(work / 'driver')], check=True)
    run = subprocess.run([str(work / 'driver')], capture_output=True, text=True, timeout=120)
    if run.returncode:
        sys.stdout.write(run.stdout)
        failures.append(f'the row of the image shown: the driver ended with {run.returncode}')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: a view whose files are gone has no series, and the preview of a deleted study is blank')
