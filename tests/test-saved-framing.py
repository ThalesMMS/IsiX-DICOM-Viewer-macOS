#!/usr/bin/env python3
"""The zoom and the pan saved with a series come back as the same region of the image.

A series shown again takes the zoom and the pan it was left with. The zoom was
saved relative to the size of the view in points and the pan in pixels of the
screen: in a window made smaller meanwhile the pan put another region in the
middle, and on a screen of another density the zoom was twice or half. Both are
saved relative to the view's pixels now, with a display style of their own.

They are saved by the 2D viewer of the series alone, and so is the rotation: that
of a plane made from the series, in the 2D viewer or in an MPR, was saved with
it, and an axial series opened turned as its coronal plane had been.

Compiled as they stand, over doubles of the view and of the database's objects:
what the view saves and restores (DCMView+Geometry.swift), the store
(ImagePresentationStore.swift) and the settings that the images of several
series take in one viewer (SelectionMarkedImages.swift), with the IsiXImaging
module. What a database has from earlier versions is read as it was, and what
is written beside it leaves the rest as it was shown.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import isix_modules

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'


def between(source, start, end):
    first = source.index(start)
    return source[first:source.index(end, first)]


geometry = (SOURCES / 'DCMView+Geometry.swift').read_text(encoding='utf-8')
marked = (SOURCES / 'SelectionMarkedImages.swift').read_text(encoding='utf-8')
saving = ''.join(between(geometry, '    private func ' + name, '\n    }\n') + '\n    }\n' for name in ('saveScale() {', 'saveOffset() {'))
saving += between(geometry, '    private var savesPresentation: Bool {', '\n    }\n') + '\n    }\n'
saving += between(geometry, '    final func horosSetRotation(', '\n    }\n') + '\n    }\n'
origin_restored = '                self.origin = o\n            }\n        }\n'
restoring = between(geometry, '        let seriesScale = store.seriesScale\n', origin_restored) + origin_restored
gathering = between(marked, '            for presentation in presentations {\n', '\n        if preferences[ViewerPreferences.autoTiling]')
gathering = gathering[:gathering.rindex('        }\n')]
presentation = between(marked, '@MainActor private struct SeriesPresentation {', '\n}\n').replace('private ', '') + '\n}\n'

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

PROGRAM = r'''
import AppKit
import IsiXImaging

@MainActor var failures = 0
@MainActor func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition { failures += 1; print("FAIL: \(message) (line \(line))") }
}
final class DicomSeries: NSObject {
    var windowWidth, windowLevel, scale, displayStyle, rotationAngle, yFlipped, xFlipped, xOffset, yOffset: NSNumber?
}
final class DicomImage: NSObject {
    var windowWidth, windowLevel, scale, rotationAngle, yFlipped, xFlipped, xOffset, yOffset: NSNumber?
    var series: DicomSeries!
    init(of series: DicomSeries) { self.series = series }
}
@MainActor struct Viewer { var postprocessed = false; func isPostprocessed() -> Bool { postprocessed } }

/// A 2D viewer's view, of `points` on a screen of `density` pixels in a point, with an image of 512 x 512.
@MainActor final class DCMView {
    let points: CGSize, density: Double, series: DicomSeries, image: DicomImage
    var imageKeepsPresentation: Bool, viewer: Viewer? = Viewer(), horos_scaleToFitNoReentry = false
    var horos_scaleValue: Float = 1, horos_origin = NSPoint.zero
    init(_ width: Double, _ height: Double, density: Double, _ image: DicomImage, imageKeeps: Bool = false) {
        (points, self.density, self.image, series, imageKeepsPresentation) = (CGSize(width: width, height: height), density, image, image.series, imageKeeps)
        restore()
    }
    var savedFraming: SavedFraming { SavedFraming(points: points, pixels: CGSize(width: points.width * density, height: points.height * density)) }
    var presentationStore: ImagePresentationStore { ImagePresentationStore(series: series, image: image) }
    var isIn2DViewer = true, viewport = ViewportState(), needsDisplay = false
    func is2DViewer() -> Bool { isIn2DViewer }
    func updateTilingViews() {}
    var fit: Float { Float(points.height * density / 512) }
    func isScaledFit() -> Bool { ViewTransform.isFitted(scale: scaleValue, origin: origin, fitScale: fit, fitOrigin: .zero) }
    func scaleToFit() { scaleValue = fit; horos_origin = .zero }
    var scaleValue: Float { get { horos_scaleValue } set { horos_scaleValue = newValue; saveScale() } }
    var origin: NSPoint { get { horos_origin } set { if horos_origin != newValue { horos_origin = newValue; saveOffset() } } }
    var horos_rotation: Float { viewport.rotation }
    var rotation: Float { get { viewport.rotation } set { horosSetRotation(newValue) } }
SAVING
    func restore() {
        let store = presentationStore
        let rule = ViewportRestoration(onlyImage: imageKeepsPresentation, restoresScale: true, restoresOffset: true, isPreview: false, alwaysFit: false,
                                       copiesSettingsInSeries: !imageKeepsPresentation)
RESTORING
    }
    /// The image's pixel in the middle of the view, and how many of its rows the view shows.
    var region: [Double] {
        [Double(horos_origin.x) / Double(horos_scaleValue), Double(horos_origin.y) / Double(horos_scaleValue), points.height * density / Double(horos_scaleValue)]
    }
}
@MainActor func same(_ a: [Double], _ b: [Double]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) < 0.01 } }

PRESENTATION
@MainActor struct MarkedViewer { let view: DCMView; func imageView() -> DCMView? { view } }
/// The images of several series in one viewer, each with what its series saved.
@MainActor func gather(_ presentations: [SeriesPresentation], in viewer: MarkedViewer?) {
    let framing = viewer?.imageView()?.savedFraming ?? SavedFraming(points: .zero, pixels: .zero)
GATHERING
}

@main struct Test {
    @MainActor static func main() {
        // Saved in one view and shown again in another: of half the size, and of another density, both ways.
        for (width, height, density) in [(800.0, 500.0, 1.0), (1600, 1000, 2), (800, 500, 2), (400, 250, 1)] {
            let image = DicomImage(of: DicomSeries())
            let left = DCMView(1600, 1000, density: density == 2 ? 1 : 2, image)
            left.scaleValue = 5; left.origin = NSPoint(x: 400, y: -150)
            check(image.series.displayStyle?.int32Value == SavedFraming.displayStyle, "the display style")
            let again = DCMView(width, height, density: density, image)
            check(same(again.region, left.region), "left at \(left.region), shown again in \(width) x \(height) at \(density): \(again.region)")
            // Marked images of several series.
            let kept = [SeriesPresentation(of: image)]
            let gathered = DCMView(width, height, density: density, DicomImage(of: DicomSeries()))
            // The viewer that opens saves the series of its first image again.
            image.series.scale = nil; image.series.xOffset = nil
            gather(kept, in: MarkedViewer(view: gathered))
            let marked = DCMView(width, height, density: density, image, imageKeeps: true)
            check(same(marked.region, left.region), "a marked image: \(marked.region)")
        }

        // A view divided or enlarged: the images it does not show follow, their pan with their zoom.
        let image = DicomImage(of: DicomSeries())
        (image.scale, image.xOffset, image.yOffset) = (4, 100, -60)
        ImagePresentationStore(series: nil, image: image).storeResized(by: 0.5)
        check(image.scale == 2 && image.xOffset == 50 && image.yOffset == -30, "an image that keeps its own framing: \(image.scale ?? -1) \(image.xOffset ?? -1)")
        image.xOffset = nil
        ImagePresentationStore(series: nil, image: image).storeResized(by: 0.5)
        check(image.xOffset == nil && image.yOffset == -15, "a pan an image has not")

        // What earlier versions saved: relative to the area or the width in points, or absolute; the pan always absolute.
        for (style, scale, shown) in [(3, Float(5 / 1600000.0.squareRoot()), Float(5)), (2, 0.002, 3.2), (1, 6, 6), (nil, 6, 6)] as [(Int32?, Float, Float)] {
            let older = DicomImage(of: DicomSeries())
            func saved() -> DicomSeries {
                let series = older.series!
                (series.scale, series.xOffset, series.yOffset) = (NSNumber(value: scale), 400, -150)
                series.displayStyle = style.map { NSNumber(value: $0) }
                return series
            }
            _ = saved()
            let gathered = DicomImage(of: older.series), view = DCMView(1600, 1000, density: 2, DicomImage(of: DicomSeries()))
            gather([SeriesPresentation(of: gathered)], in: MarkedViewer(view: view))
            check(gathered.scale.map { abs($0.floatValue - shown) < 0.0001 } == true && gathered.xOffset == 400 && gathered.yOffset == -150,
                  "marked, style \(style ?? 0): \(gathered.scale ?? -1)")
            let read = DCMView(1600, 1000, density: 2, older)
            check(abs(read.scaleValue - shown) < 0.0001 && abs(read.origin.x - 400) < 0.001 && abs(read.origin.y + 150) < 0.001,
                  "style \(style ?? 0) is read as \(read.scaleValue) at \(read.origin)")
            // Only the pan changes: the zoom beside it stays what was shown, in the present style.
            _ = saved()
            ImagePresentationStore(series: older.series, image: nil).storeSeriesOffset(x: 80, y: 40, framing: read.savedFraming)
            let again = DCMView(1600, 1000, density: 2, older)
            check(abs(again.scaleValue - shown) < 0.0001 && abs(again.origin.x - 80) < 0.001, "style \(style ?? 0) after a pan: \(again.scaleValue) at \(again.origin)")
            // And only the zoom.
            _ = saved()
            ImagePresentationStore(series: older.series, image: nil).storeScale(7, framing: read.savedFraming, fitted: false, imageKeeps: false)
            let zoomed = DCMView(1600, 1000, density: 2, older)
            check(abs(zoomed.scaleValue - 7) < 0.0001 && abs(zoomed.origin.x - 400) < 0.001 && abs(zoomed.origin.y + 150) < 0.001,
                  "style \(style ?? 0) after a zoom: \(zoomed.scaleValue) at \(zoomed.origin)")
        }

        // Fitted: no scale is saved, in a view or in none; a view without a size says nothing of the framing.
        let fitted = DicomImage(of: DicomSeries())
        let view = DCMView(1600, 1000, density: 2, fitted)
        check(view.scaleValue == view.fit && fitted.series.scale == nil && view.isScaledFit(), "a new series is not fitted")
        view.scaleValue = 5; view.origin = NSPoint(x: 10, y: 20)
        let (scale, x) = (fitted.series.scale, fitted.series.xOffset)
        ImagePresentationStore(series: fitted.series, image: nil).storeScale(1, framing: SavedFraming(points: .zero, pixels: .zero), fitted: false, imageKeeps: false)
        ImagePresentationStore(series: fitted.series, image: nil).storeSeriesOffset(x: 1, y: 1, framing: SavedFraming(points: .zero, pixels: .zero))
        check(scale != nil && fitted.series.scale == scale && fitted.series.xOffset == x, "a view without a size changed what was saved")

        // Turned in the 2D viewer of the series, the rotation is saved and comes back, with the settings copied to the series and without.
        for imageKeeps in [false, true] {
            let turned = DicomImage(of: DicomSeries()), view = DCMView(1600, 1000, density: 2, turned, imageKeeps: imageKeeps)
            view.rotation = 30
            check(turned.series.rotationAngle == 30 && turned.rotationAngle == (imageKeeps ? 30 : nil), "a rotation saved: \(String(describing: turned.rotationAngle))")
            check(DCMView(1600, 1000, density: 2, turned, imageKeeps: imageKeeps).rotation == 30, "a rotation restored")

            // A plane made from the series, and a view of another window (the three of the orthogonal MPR): turned, and reset.
            for (isIn2DViewer, viewer) in [(true, Viewer(postprocessed: true)), (false, nil), (false, Viewer())] as [(Bool, Viewer?)] {
                let plane = DCMView(1600, 1000, density: 2, turned, imageKeeps: imageKeeps)
                (plane.isIn2DViewer, plane.viewer) = (isIn2DViewer, viewer)
                for angle in [90, 0] as [Float] {
                    plane.rotation = angle
                    check(plane.rotation == angle, "the plane is not turned")
                    check(turned.series.rotationAngle == 30 && turned.rotationAngle == (imageKeeps ? 30 : nil),
                          "\(isIn2DViewer ? "a plane in the 2D viewer" : "a view of an MPR") turned to \(angle): the series has \(turned.series.rotationAngle ?? -1)")
                }
            }
        }
        exit(failures == 0 ? 0 : 1)
    }
}
'''.replace('SAVING', saving).replace('RESTORING', restoring).replace('PRESENTATION', presentation).replace('GATHERING', gathering)

with tempfile.TemporaryDirectory() as work:
    folder = Path(work)
    (folder / 'Test.swift').write_text(PROGRAM, encoding='utf-8')
    module = isix_modules.module_flags('IsiXImaging', folder / 'module')
    built = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-swift-version', '5', '-suppress-warnings', str(folder / 'Test.swift'),
                            str(SOURCES / 'ImagePresentationStore.swift'), *module, '-o', str(folder / 'test')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe does not build:\n' + built.stderr[-4000:])
    ran = subprocess.run([str(folder / 'test')], capture_output=True, text=True, timeout=60)
    if ran.returncode:
        sys.exit(ran.stdout + ran.stderr or 'FAIL: the probe stopped with %d' % ran.returncode)
print('PASS: the zoom and the pan saved with a series show the same region in a view of another size or density, what earlier versions saved is read as it was, and the rotation is saved by the 2D viewer of the series alone')
