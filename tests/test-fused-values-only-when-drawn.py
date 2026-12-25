#!/usr/bin/env python3
"""The values of a fused series are read only while it is drawn over the image.

Past the end of the fused series the 2D viewer hides its layer, and the series
stays on its last slice, of another place of the patient. The labels of the
ROIs and the value under the mouse read the fused view all the same, and gave
the mean and the SUV of that slice as those of the image. They ask
-[DCMView fusedViewShown] now, which answers the fused view by the rule the
drawing goes by (PlanarPresentation.drawsFusion).

The pixel under the mouse is the one drawn there. It was converted in the frame
of the fused series' own view, in its own window: with windows of two sizes the
value and the SUV were those of another point of the patient. It goes through
-[DCMView horosPixelAt:drawnIn:] now, as the drawing does.

Compiled from the sources and run over a double of the view: fusedViewShown
(ViewerFusedPair.swift), the reading of the pixel under the mouse
(DCMView+MouseTracking.swift), the conversion of the drawing
(DCMView+PlanarSnapshot.swift) and the values the annotation writes
(DCMView+WindowLevel+Coordinates.swift). The labels are run by
test-roi-fusion-redraw.py; that each of them asks the same is read here.

Flatten Fused Image merged that last slice into every image past the end;
test-flatten-fused-image.py runs it.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'


def text(name):
    return (SOURCES / name).read_text(encoding='utf-8')


def method(source, signature):
    """A method of a type, from its signature to the brace that closes it."""
    start = source.index(signature)
    return source[start:source.index('\n    }\n', start) + 7]


label = text('ROI+Label.swift')
assert 'roiBlendingView' not in label, 'a label of a ROI reads the fused view whether or not its series is drawn'
assert label.count('view.fusedViewShown') >= 6, 'a label of a ROI no longer has the values of the fused series'
assert '@objc(fusedViewShown) var fusedViewShown: ROIDrawingView? { get }' in text('ROI+View.swift')

pair = text('ViewerFusedPair.swift')
tracking = text('DCMView+MouseTracking.swift')
assert 'base.refreshFusedPixelUnderMouse()' in method(pair, '    func checkLayer()'), \
    'the value under a still mouse is not read again when the fused series moves'
mouse = method(tracking, '    private func readPixelsUnderMouse(')
assert 'self.readFusedPixel(at: eventLocationInView)' in mouse and 'self.blending' not in mouse
shown = method(pair, '    @objc final var fusedViewShown: DCMView?')
reading = ''.join(method(tracking, signature) for signature in (
    '    private func readFusedPixel(', '    private func clearFusedPixelUnderMouse(', '    final func refreshFusedPixelUnderMouse('))
drawn = method(text('DCMView+PlanarSnapshot.swift'), '    func horosPixel(at point: NSPoint, drawnIn host: DCMView) -> NSPoint')
probe = method(text('DCMView+WindowLevel+Coordinates.swift'), '    func pixelProbe() -> AnnotationPixelProbe?')
values = (ROOT / 'Modules/IsiXImaging/Sources/Annotations/AnnotationOverlayValues.swift').read_text(encoding='utf-8')
start = values.index('/// The value under the mouse, in the image')
values = values[start:values.index('\n}\n', start) + 3]

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

PROGRAM = r'''
import AppKit

struct Plane { func valueText(x: Int, y: Int, missing: String, ambiguous: String) -> String { "" } }
/// An image of 10 x 10 pixels of one value.
final class DCMPix {
    let value: Float, isRGB: Bool, quantitativePlane: Plane? = nil
    let pwidth = 10, pheight = 10, pixelRatio = 1.0, suvConverted = false, displaySUVValue = true, hasSUV = true
    let valueDecimals: Int? = nil, valuesAreSUV = false, calculatedUnit: String? = nil
    var reads = 0
    init(_ value: Float, isRGB: Bool = false) { self.value = value; self.isRGB = isRGB }
    func colourAtPixel(x: Int, y: Int) -> (red: Int, green: Int, blue: Int) { reads += 1; return (Int(value), 2, 3) }
    func getPixelValueX(_ x: Int, y: Int) -> Float { reads += 1; return value }
}
final class Window { var mouseLocationOutsideOfEventStream = NSPoint(x: 4, y: 5) }
class DCMView: NSObject {
    static let horos_static_drawLock: NSRecursiveLock? = NSRecursiveLock()
    var curDCM: DCMPix?, blending: DCMView?, window: Window? = Window(), horos_stringID: NSString?
    var horos_syncOnLocationImpossible = false, isKeyView = true, twoD = true
    var horos_mouseXPos: Float = 4, horos_mouseYPos: Float = 5, horos_pixelMouseValue: Float = 1
    var horos_pixelMouseValueR = 0, horos_pixelMouseValueG = 0, horos_pixelMouseValueB = 0
    var horos_blendingMouseXPos: Float = 0, horos_blendingMouseYPos: Float = 0, horos_blendingPixelMouseValue: Float = 0
    var horos_blendingPixelMouseValueR = 0, horos_blendingPixelMouseValueG = 0, horos_blendingPixelMouseValueB = 0
    var drawingFrameRect = NSRect(x: 0, y: 0, width: 10, height: 10)
    var horos_xFlipped = false, horos_yFlipped = false, horos_scaleValue: Float = 1, horos_rotation: Float = 0, horos_origin = NSPoint.zero
    init(_ pix: DCMPix) { curDCM = pix }
    func is2DViewer() -> Bool { twoD }
    func convert(_ point: NSPoint, from view: DCMView?) -> NSPoint { point }
    func convertToBacking(_ point: NSPoint) -> NSPoint { point }
    /// ConvertFromNSView2GL: the conversion in the view's own frame.
    func convert(fromNSView2GL point: NSPoint) -> NSPoint { pixel(at: point, in: drawingFrameRect.size) }
    func pixel(at point: NSPoint, in frame: NSSize) -> NSPoint {
        PlanarPresentation.fusedImagePixel(backing: point, frame: frame, xFlipped: horos_xFlipped, yFlipped: horos_yFlipped, scale: horos_scaleValue,
                                           rotation: horos_rotation, origin: horos_origin,
                                           image: curDCM.map { (width: $0.pwidth, height: $0.pheight, pixelRatio: $0.pixelRatio) })
    }
    func getSUV() -> Float { horos_pixelMouseValue * 2 }
    func getBlendedSUV() -> Float { horos_blendingPixelMouseValue * 2 }
}
extension DCMView {
DRAWN
SHOWN
READING
}
struct Values {
    let view: DCMView
PROBE
}

func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition { FileHandle.standardError.write(Data("FAIL: \(message) (line \(line))\n".utf8)); exit(1) }
}
let ct = DCMView(DCMPix(40)), pet = DCMView(DCMPix(7))
ct.blending = pet
func fused() -> AnnotationPixelProbe.Reading? { Values(view: ct).pixelProbe()?.fused }

// Drawn: the value and the SUV of the fused series, as before.
ct.refreshFusedPixelUnderMouse()
check(ct.fusedViewShown === pet && fused() == .init(x: 4, y: 5, value: .grey(7), suvConverted: false, suv: 14), "the fused value is not read: \(String(describing: fused()))")

// Past the end of the fused series: nothing of it is read, kept or written, though its view is still there.
ct.horos_syncOnLocationImpossible = true
check(fused() == nil, "the annotation writes the value of a series that is not drawn")
pet.curDCM!.reads = 0
ct.refreshFusedPixelUnderMouse()
check(ct.fusedViewShown == nil && pet.curDCM!.reads == 0 && ct.blending === pet, "the mouse reads a series that is not drawn")
check(ct.horos_blendingPixelMouseValue == 0 && ct.horos_blendingMouseXPos == 0 && ct.horos_blendingMouseYPos == 0, "the last value stays")
check(Values(view: ct).pixelProbe()?.image.value == .grey(1), "the value of the image went too")

// Back, on another slice, with the mouse where it was.
pet.curDCM = DCMPix(9); ct.horos_syncOnLocationImpossible = false
ct.refreshFusedPixelUnderMouse()
check(fused()?.value == .grey(9) && fused()?.suv == 18, "the value is not that of the slice shown now")
pet.curDCM = DCMPix(5, isRGB: true)
ct.refreshFusedPixelUnderMouse()
check(fused()?.value == .colour(red: 5, green: 2, blue: 3), "the colour of a fused colour image")
// Not over the image, no pixel.
ct.horos_mouseXPos = 0; ct.horos_mouseYPos = 0
ct.refreshFusedPixelUnderMouse()
check(ct.horos_blendingPixelMouseValueR == 0, "a pixel is read with the mouse elsewhere")
// The other tiles of a 2D viewer draw no fusion; the reconstructions have no key view.
ct.isKeyView = false
check(ct.fusedViewShown == nil, "a tile that draws no fusion has its values")
ct.twoD = false
check(ct.fusedViewShown === pet, "a reconstruction lost the values of its fusion")

// The window of the fused series is of another size, or of the same: the pixel is the one drawn in this view,
// zoomed, panned, turned and flipped as the fused series is.
ct.isKeyView = true; ct.twoD = true; pet.curDCM = DCMPix(7); ct.horos_mouseXPos = 4; ct.horos_mouseYPos = 5
ct.drawingFrameRect.size = NSSize(width: 40, height: 20)
ct.window!.mouseLocationOutsideOfEventStream = NSPoint(x: 22, y: 11)
for size in [NSSize(width: 40, height: 20), NSSize(width: 24, height: 30)] {
    pet.drawingFrameRect.size = size
    for (xFlipped, yFlipped, scale, rotation, origin) in [(false, false, Float(1), Float(0), NSPoint.zero), (true, false, 2, 30, NSPoint(x: 1, y: -2)),
                                                          (false, true, 1.5, 90, NSPoint(x: -2, y: 1)), (true, true, 3, 0, NSPoint(x: 3, y: 2))] {
        (pet.horos_xFlipped, pet.horos_yFlipped, pet.horos_scaleValue, pet.horos_rotation, pet.horos_origin) = (xFlipped, yFlipped, scale, rotation, origin)
        let expected = pet.pixel(at: NSPoint(x: 22, y: 11), in: ct.drawingFrameRect.size)
        pet.curDCM!.reads = 0
        ct.refreshFusedPixelUnderMouse()
        check(ct.horos_blendingMouseXPos == Float(expected.x) && ct.horos_blendingMouseYPos == Float(expected.y) && pet.curDCM!.reads == 1,
              "with a PET view of \(size), the pixel (\(ct.horos_blendingMouseXPos), \(ct.horos_blendingMouseYPos)) is read and \(expected) is drawn")
        // With two views of one size, the reading of before.
        if size == ct.drawingFrameRect.size { check(expected == pet.convert(fromNSView2GL: NSPoint(x: 22, y: 11)), "a reading that was right changed") }
    }
}
'''.replace('DRAWN', drawn).replace('SHOWN', shown).replace('READING', reading).replace('PROBE', probe)

with tempfile.TemporaryDirectory() as work:
    folder = Path(work)
    (folder / 'main.swift').write_text(PROGRAM, encoding='utf-8')
    (folder / 'Values.swift').write_text('import Foundation\n' + values, encoding='utf-8')
    modules = [ROOT / 'Modules/IsiXImaging/Sources' / name for name in ('ViewInput/PixelProbe.swift', 'ViewDrawing/PlanarPresentation.swift')]
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'), str(folder / 'Values.swift'),
                            *map(str, modules), '-o', str(folder / 'probe')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe does not build:\n' + built.stderr[-4000:])
    ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=60)
    if ran.returncode:
        sys.exit(ran.stderr or 'FAIL: the probe stopped with %d' % ran.returncode)
print('PASS: the label of a ROI, the mouse and the annotation read the fused series only while it is drawn over the image, and the mouse the pixel drawn')
