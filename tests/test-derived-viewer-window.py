#!/usr/bin/env python3
"""The window of a viewer of images made from a series is not kept with the series.

Generate Mask Series opens a viewer at 0.5/1, whose images point at the files
of the CT they were made from: the window was written to the CT, which opened
in black and white. The scale, the pan and the flips of such a viewer were
already its own. Compiled here over stand-ins of the viewer, the view and the
database objects: what -setWLWW:: records (DCMView+WindowLevel.swift), the
store it records with (ImagePresentationStore.swift) and the viewer's own
windows (ViewerController+ImageViews.swift). Checked:

- a window set in the mask is not written to the CT, nor to its image, and the
  mask finds it again when its first drawing restores the presentation, with
  the settings of the series or with each image's own;
- a window set in a viewer of the CT is written to it, also after a change of
  plane, whose slices have the values of the files;
- an image with its own window, the "propagate the settings in the series"
  switch and an orthogonal MPR of the mask leave the CT alone too;
- a second change of plane starts from the window set after the first, and not
  from one the viewer kept while it was given the slices of the first;
- the CT shown in the viewer of the mask has its own window and is no mask, and
  a series the viewer refuses leaves the mask with its window;
- every place that records or restores a window says whose it is.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import isix_modules

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'


def text(name):
    return (sources / f'{name}.swift').read_text(encoding='utf-8')


def part(source, signature, indent=''):
    start = source.index(indent + signature)
    return source[start:source.index(f'\n{indent}}}\n', start) + len(indent) + 3]


views = text('ViewerController+ImageViews')
record = part(text('DCMView+WindowLevel'), 'private func storeWindowLevelInPresentationState(').replace('private func', '@MainActor func', 1)
members = part(views, '@MainActor static func hasOtherValues(', '    ') + part(views, '@MainActor static func derivedWindows(', '    ') + part(views, '@MainActor static func givingFiles(', '    ')

wanted = 'derivedWindows: ViewerImageViews.derivedWindows(in:'
for name, signature in (('DCMView+Geometry', 'updatePresentationState(fromSeriesOnlyImageLevel onlyImage: Bool, scale: Bool, offset: Bool) {'),
                        ('OrthogonalMPRView', 'HorosObjCException.logged("-[OrthogonalMPRView mouseDraggedWindowLevel:]")')):
    body = text(name)
    body = body[body.index(signature):]
    store = body[:body.index('store.storedWindow(' if 'Geometry' in name else '.storeWindow(')]
    if wanted not in store:
        sys.exit(f'FAIL: {name}.swift takes the window of a viewer of derived images for the series\'')
loader = text('ViewerSeriesLoader')
given = [m.start() for m in re.finditer(r'\bchangeViewerImageData\(viewer, viewerPix', loader)]
if len(given) != 2 or any('ViewerImageViews.givingFiles(to: viewer) {' not in loader[at - 200:at] for at in given):
    sys.exit('FAIL: a viewer given a series of files keeps the windows of the images it showed before')

program = r'''
import Foundation
import IsiXImaging

final class DicomSeries: NSObject {
    var windowWidth: NSNumber?, windowLevel: NSNumber?, scale: NSNumber?, displayStyle: NSNumber?, rotationAngle: NSNumber?
    var xFlipped: NSNumber?, yFlipped: NSNumber?, xOffset: NSNumber?, yOffset: NSNumber?
}
final class DicomImage: NSObject {
    var windowWidth: NSNumber?, windowLevel: NSNumber?, scale: NSNumber?, rotationAngle: NSNumber?
    var xFlipped: NSNumber?, yFlipped: NSNumber?, xOffset: NSNumber?, yOffset: NSNumber?
}
enum HorosObjCException { static func logged(_ context: String, _ body: () -> Void) { body() } }
final class DCMPix {
    var suvConverted = false
    let subtractedfImage: UnsafeMutablePointer<Float>? = nil // tests/test-subtraction-window.py is about those that have
    let hasOtherValues = false // tests/test-changed-pixels-keep-stored-window.py is about those that have
    func storedWindowLevel(forCalibratedLevel level: Float) -> Float { level }
}
final class Geometry { weak var planeChangedSeries: AnyObject? }
@MainActor final class ViewerImageViews {
    lazy var derivedWindows = DerivedSeriesWindows()
    var isMask = false
MEMBERS
}
@MainActor final class ViewerController {
    var pixels = NSMutableArray(), horos_postprocessed = false
    let geometryState = Geometry(), imageViewsState = ViewerImageViews()
    func horos_pixList(at index: Int) -> NSMutableArray? { pixels }
}
@MainActor final class OrthogonalMPRViewer {
    let source: ViewerController
    init(_ source: ViewerController) { self.source = source }
    func viewer() -> ViewerController! { source }
}
@MainActor final class DCMView {
    let controller: ViewerController, series: DicomSeries, curDCM: DCMPix? = DCMPix()
    var image: DicomImage, windowLevelState = WindowLevelState(level: 0, width: 0), horos_curImage: Int32 = 0, horos_COPYSETTINGSINSERIES = true
    init(_ controller: ViewerController, _ series: DicomSeries, _ image: DicomImage) { (self.controller, self.series, self.image) = (controller, series, image) }
    func is2DViewer() -> Bool { true }
    func windowSUVFactor() -> Float { 1 }
    func windowController() -> Any! { controller }
    func seriesObj() -> DicomSeries! { series }
    func imageObj() -> DicomImage! { image }
    /// What -setWLWW:: does of the window once it is the view's.
    func set(_ level: Float, _ width: Float) {
        windowLevelState = WindowLevelState(level: level, width: width)
        storeWindowLevelInPresentationState(self, "set")
    }
    var store: ImagePresentationStore {
        ImagePresentationStore(series: series, image: image, derivedWindows: ViewerImageViews.derivedWindows(in: controller))
    }
    /// The window -updatePresentationStateFromSeries restores: [level, width].
    func restored(imageOnly: Bool = false) -> [Float?] {
        let window = store.storedWindow(imageOnly: imageOnly)
        return [window.storedLevel, window.width]
    }
}
RECORD

@main @MainActor struct Test {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) {
        if !condition { failed = true; print("FAIL:", message) }
    }
    static func main() {
        let ct = DicomSeries(), images = [DicomImage(), DicomImage()]
        func isWindowed(_ level: Float, _ width: Float) -> Bool { ct.windowLevel?.floatValue == level && ct.windowWidth?.floatValue == width }
        func imagesAreClear() -> Bool { images.allSatisfy { $0.windowWidth == nil && $0.windowLevel == nil } }

        let viewer = ViewerController(), view = DCMView(viewer, ct, images[0])
        view.set(40, 400)
        check(isWindowed(40, 400) && view.restored() == [40, 400], "the window of the CT is not remembered")

        // The mask: a viewer of its own over the same database objects.
        let masking = ViewerController(), mask = DCMView(masking, ct, images[0])
        masking.horos_postprocessed = true
        check(mask.restored() == [40, 400], "images made from the CT do not open with its window")
        mask.set(0.5, 1)
        check(isWindowed(40, 400) && imagesAreClear(), "the window of the mask is written to the CT")
        check(mask.restored() == [0.5, 1], "the mask is drawn with the window of the CT")
        check(view.restored() == [40, 400], "the CT opens again with the window of the mask")

        // Each image with its own window, and the switch between the two.
        mask.horos_COPYSETTINGSINSERIES = false
        mask.set(0.4, 0.9)
        check(isWindowed(40, 400) && imagesAreClear() && mask.restored(imageOnly: true) == [0.4, 0.9], "an image of the mask writes its window to the CT")
        mask.image = images[1]
        check(mask.restored(imageOnly: true) == [nil, nil], "an image of the mask has the window of another")
        let stored = mask.store.storedViewport
        mask.store.storeCopySettings(SeriesSettingsPropagation.writes(propagate: false, onScreen: true, stored: stored), width: 2, storedLevel: { 1 },
                                     viewport: ViewportState(), fitted: { true })
        check(imagesAreClear() && mask.restored(imageOnly: true) == [1, 2], "the switch writes the window of the mask to the CT")
        images[0].windowWidth = 350
        mask.image = images[0]
        mask.store.storeCopySettings(SeriesSettingsPropagation.writes(propagate: true, onScreen: false, stored: stored), width: 2, storedLevel: { 1 },
                                     viewport: ViewportState(), fitted: { true })
        check(images[0].windowWidth == 350, "the switch removes the window of an image of the CT")
        images[0].windowWidth = nil
        mask.horos_COPYSETTINGSINSERIES = true
        mask.set(0.5, 1)

        // The orthogonal MPR of the mask, and that of the CT.
        ImagePresentationStore(series: ct, image: nil, derivedWindows: ViewerImageViews.derivedWindows(in: OrthogonalMPRViewer(masking)))
            .storeWindow(width: 3, storedLevel: 2, image: .untouched)
        check(isWindowed(40, 400) && mask.restored() == [2, 3], "an MPR of the mask writes its window to the CT")
        check(ViewerImageViews.derivedWindows(in: OrthogonalMPRViewer(viewer)) == nil, "an MPR of the CT does not write its window to it")

        // A series the viewer refuses, then the CT itself in the viewer of the mask.
        masking.imageViewsState.isMask = true
        ViewerImageViews.givingFiles(to: masking) {}
        check(mask.restored() == [2, 3] && masking.imageViewsState.isMask, "the mask loses its window to a series it did not take")
        ViewerImageViews.givingFiles(to: masking) {
            masking.pixels = NSMutableArray()
            check(mask.restored() == [40, 400], "the CT is shown with the window of the mask that was there")
            masking.horos_postprocessed = false
        }
        check(!masking.imageViewsState.isMask, "the CT shown after the mask is taken for one")
        mask.set(50, 350)
        check(isWindowed(50, 350), "the CT shown after the mask does not remember its window")

        // A change of plane: the values of the files, in other slices.
        viewer.horos_postprocessed = true
        viewer.geometryState.planeChangedSeries = viewer.pixels
        view.set(300, 1500)
        check(isWindowed(300, 1500), "the window of the CT in another plane is not remembered")
        // Resampled after it, the slices are no longer that.
        viewer.pixels = NSMutableArray()
        view.set(1, 2)
        check(isWindowed(300, 1500), "the window of a resampled series is written to the CT")

        // Two changes of plane, as the viewer makes each: its new images are
        // given, and drawn with the window found for them, before it knows
        // them for the files' in another plane.
        let turning = ViewerController(), turned = DCMView(turning, ct, images[0])
        func changePlane() -> [Float?] {
            turning.horos_postprocessed = true
            turning.pixels = NSMutableArray()
            let found = turned.restored()
            turned.set(found[0] ?? 0, found[1] ?? 0)
            turning.geometryState.planeChangedSeries = turning.pixels
            turned.set(turned.windowLevelState.level, turned.windowLevelState.width)
            return found
        }
        turned.set(40, 400)
        check(changePlane() == [40, 400], "a change of plane loses the window of the CT")
        turned.set(300, 1500)
        check(changePlane() == [300, 1500] && isWindowed(300, 1500), "a second change of plane goes back to the window before the first")
        if failed { exit(1) }
        print("PASS: a viewer of derived images keeps its window to itself, and a viewer of the series records it")
    }
}
'''.replace('MEMBERS', members).replace('RECORD', record)

with tempfile.TemporaryDirectory(prefix='derived-window-') as folder:
    folder = Path(folder)
    (folder / 'Test.swift').write_text(program)
    module = isix_modules.module_flags('IsiXImaging', folder / 'module')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', str(folder / 'Test.swift'),
                    str(sources / 'ImagePresentationStore.swift'), *module, '-o', str(folder / 'test')], check=True)
    sys.exit(subprocess.run([str(folder / 'test')]).returncode)
