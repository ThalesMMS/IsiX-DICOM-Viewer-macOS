#!/usr/bin/env python3
"""Revert Series reads a series again when its only post-processing is a change of plane.

A change of plane of the 2D viewer makes its new slices of the volume as it
is: a cut or a filter a 3D window made before the change is in them, and
Revert Series refused the resliced series as post processed, so nothing took
the cut back. The viewer now remembers the slices a change of plane made of
slices read from their files (or of an earlier such change), and Revert Series
of them reads the series from its files again and changes the plane again.
Any other post-processed series, and a 4D one, is refused as before.

The window on screen goes back on the slices read, unless it was set on other
values than theirs: pixels inverted, normalized or made colour, or in an SUV
that the reading does not convert to. The series then has the window it keeps.

The wiring is read in the sources: the change of plane and the reading of a
series need the viewer, its window and the database.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def read(path):
    return (ROOT / path).read_text(encoding='utf-8')


def method(source, signature):
    start = source.find(signature)
    if start < 0:
        return ''
    end = source.find('\n    }\n', start)
    return source[start:end]


failures = []
orientation = read('Horos/Sources/ViewerController+Orientation.swift')
change = method(orientation, '    func change(to newOrientationTool: Int32) -> Bool {')
before = change.find('let ofFiles = !wasPostprocessed || viewer.geometryState.planeChangedSeries === viewer.horos_pixList(at: 0)')
reslice = change.find('succeed = viewer.reorient(change, newViewer: newViewer)')
failed = change.find('if !succeed {')
recorded = change.find('viewer.geometryState.planeChangedSeries = ofFiles ? viewer.horos_pixList(at: 0) : nil')
if not (-1 < before < reslice < failed < recorded):
    failures.append('a change of plane of slices read from their files, or of an earlier such change, is remembered once it is made, '
                    'by the slices the viewer then shows')
if 'planeChangedSeries' in change[failed:change.find('return succeed', failed)]:
    failures.append('a change of plane that could not be made leaves what the viewer remembered')
if not re.search(r'weak var planeChangedSeries: AnyObject\?', read('Horos/Sources/ViewerController+GeometryState.swift')):
    failures.append('the viewer does not keep alive the slices it remembers')

revert = method(orientation, '    func revertToFiles() -> Bool {')
guard = revert[:revert.find('else { return false }')]
for needed, what in (('viewer.horos_movieCount == 1', 'one time'),
                     ('viewer.geometryState.planeChangedSeries === shown', 'the slices the change of plane made'),
                     ('as? DicomImage)?.series, !series.isDeleted', 'a series still in the database')):
    if needed not in guard:
        failures.append('Revert Series of a change of plane: only for ' + what)
order = [revert.find(part) for part in (
    'let plane = Int32(viewer.horos_currentOrientationTool)',
    'viewer.horos_imageView?.getWLWW(&level, &width)',
    'let hadOtherValues = ViewerImageViews.hasOtherValues(viewer), wasSUV = viewer.horos_imageView?.curDCM?.suvConverted',
    'viewer.horosSeriesLoad.keepingPreviousSeriesForOtherWindows {',
    '.load(series, into: viewer, keyImagesOnly: false)',
    'viewer.checkEverythingLoaded()',
    'if viewer.horos_pixList(at: 0) === shown { return false }',
    '_ = change(to: plane)',
    'if !hadOtherValues && viewer.horos_imageView?.curDCM?.suvConverted == wasSUV { viewer.horos_imageView?.setWLWW(level, width) }')]
if -1 in order or order != sorted(order):
    failures.append('Revert Series of a change of plane: the series read from its files again, the other windows keeping the resliced '
                    'volume, then the plane and the window level it had, when that was set on the values read')

# The ROIs of slices that no file has: asked about before anything of the revert, and by whatever closes the viewer or
# changes its series, each before it does.
asks = revert.find('guard ViewerUnstoredROIs.allowsLeaving([viewer]) else { return true }')
if not (-1 < revert.find('else { return false }') < asks < order[0]):
    failures.append('Revert Series: the user is asked first about the ROIs that no file has')
LEAVING = (
    ('ViewerController+WindowLifecycle', 'func windowShouldClose(', 'return ViewerUnstoredROIs.allowsLeaving([self])', None),
    ('ViewerWindowArranger', 'func closeAllViewers(', 'if asking && !ViewerUnstoredROIs.allowsLeaving(', 'ViewerController.closeAllWindows()'),
    ('ViewerController+CommentsStatus', 'func databaseWindow(', 'guard ViewerUnstoredROIs.allowsLeaving(', 'ViewerController.closeAllWindows()'),
    ('ApplicationMenus', 'func loadRecentStudy(', 'guard ViewerUnstoredROIs.allowsLeaving(', 'ViewerController.closeAllWindows()'),
    ('BrowserQuitAgreement', 'func allowsQuit(', 'if asking && !ViewerUnstoredROIs.allowsLeaving(', 'UnsavedDrafts.allowQuit('),
    ('ViewerOpener+Navigation', 'func loadNextPatient(', 'guard ViewerUnstoredROIs.allowsLeaving(', 'changePatient('),
    ('ViewerOpener+Navigation', 'func closeViewersOfOtherPatients(', 'guard ViewerUnstoredROIs.allowsLeaving(leaving)', '.close()'),
    ('ViewerOpener', 'private func restoreWorkspace(', 'ViewerUnstoredROIs.allowsLeaving(', 'ViewerController.closeAllWindows()'),
    ('ViewerSeriesLoader', 'func open(_ toOpenArray', 'if !ViewerUnstoredROIs.allowsLeaving([viewer] + others) {', 'listStays = '),
    ('ViewerStudyCommands', 'let closing = StudyViewerClosing', 'guard ViewerUnstoredROIs.allowsLeaving(', '.close()'),
    ('ViewerController+WindowLayout', 'func fillTiling(', 'if ViewerUnstoredROIs.allowsLeaving(leaving)', '.close()'),
)
for name, where, question, leaves in LEAVING:
    source = read(f'Horos/Sources/{name}.swift')
    body = method(source, where)
    if question not in body or (leaves and not body.find(question) < body.find(leaves)):
        failures.append(f'{name}, {where.strip("(")}: the ROIs of slices that no file has go without a question')
if 'closeAllViewers(asking: !(sender is AppController || sender is BrowserController))' not in read('Horos/Sources/AppController.swift'):
    failures.append('Close All Viewers asks about them, and the quit and the change of database, which cannot stop there, do not')

navigation = read('Horos/Sources/ViewerController+StudyNavigation.swift')
unless = method(navigation, '    func revertUnlessPostprocessed() {')
if not re.search(r'if viewer\.horos_postprocessed \{\s*if ViewerPlaneChange\(viewer: viewer\)\.revertToFiles\(\) \{ return \}\s*'
                 r'HorosAlertPanel\.run\(title: NSLocalizedString\("Revert"', unless):
    failures.append('Revert Series of a post-processed series: the change of plane is reverted, any other is refused with its alert')

for failure in failures:
    print('FAIL: ' + failure)
if failures:
    sys.exit(1)
print('PASS: Revert Series reads again a series whose only post-processing is a change of plane, and refuses the others')
