#!/usr/bin/env python3
"""A missing fused frame must leave the base plane usable in MPR and CPR."""
from pathlib import Path
import subprocess
import tempfile

import isix_modules


sources = Path(__file__).resolve().parents[1] / "Horos/Sources"
capture = (sources / "VRView+Capture.swift").read_text()
geometry = capture[capture.index("private extension IsiXVTKRayCastImageGeometry"):capture.index("// The pictures VRView")]
plane = (sources / "MPRBlendedPlane.swift").read_text()
install = plane[plane.index("@MainActor\nenum MPRBlendedPlane"):]


def call(name):
    source = (sources / (name + ".swift")).read_text()
    start = source.index("if !MPRBlendedPlane.install(")
    end = source.index("\n            }\n        }", start)
    assert "self.needsDisplay = true" in source[end:source.index("@objc(updateViewMPROnLoading:)", end)]
    return source[start:end]


assert call("MPRDCMView") == call("CPRMPRDCMView")
driver = r'''
import Foundation
import IsiXImaging

struct IsiXVTKRayCastImageGeometry {
    var inUseSize: (Int32, Int32) = (3, 2)
    var memorySize: (Int32, Int32) = (4, 2)
    var sampleDistance: Double = 1
}
''' + geometry + r'''
class NSView {}
protocol HorosMPRVRViewMessages {
    func getOrigin(_ p: UnsafeMutablePointer<Float>, windowCentered: Bool, sliceMiddle: Bool, blendedView: Bool)
    func getOrientation(_ p: UnsafeMutablePointer<Float>)
    func getClippingRangeThicknessInMm() -> Double
    func getResolution() -> Double
    func blendingImageSampleDistance() -> Float
    func horosMPRFusedPictureHasItsColours() -> Bool
}
final class Renderer: NSView, HorosMPRVRViewMessages {
    var sample: Float = 2
    var x: Float = 3
    func getOrigin(_ p: UnsafeMutablePointer<Float>, windowCentered: Bool, sliceMiddle: Bool, blendedView: Bool) {
        precondition(windowCentered && sliceMiddle && blendedView)
        p[0] = x
    }
    func getOrientation(_ p: UnsafeMutablePointer<Float>) { p[0] = 1; p[4] = 1; p[8] = 1 }
    func getClippingRangeThicknessInMm() -> Double { 5 }
    func getResolution() -> Double { 0.25 }
    func blendingImageSampleDistance() -> Float { sample }
    var ofGreySeries = true
    func horosMPRFusedPictureHasItsColours() -> Bool { ofGreySeries }
}
final class Pix {
    var pwidth = 3, pheight = 2
    var pixelSpacingX = 1.0, pixelSpacingY = 1.0, sliceThickness = 1.0
    var isRGB = false, hasItsColours = false
    var fImage: UnsafeMutablePointer<Float>! { didSet { if oldValue != fImage { free(oldValue) } } }
    var originX: Float = 0
    func freefImage(whenDone: Bool) { precondition(whenDone) }
    func setOrientation(_ p: UnsafeMutablePointer<Float>) { precondition(p[4] == 1) }
    func setOrigin(_ p: UnsafeMutablePointer<Float>) { originX = p[0] }
    deinit { free(fImage) }
}
final class DCMView {
    var curDCM: Pix! = Pix()
    var scaleValue: Float = 1
    var reloads = 0
    func setIndex(_ index: Int) { precondition(index == 0); reloads += 1 }
    func setWLWW(_ level: Float, _ width: Float) { precondition(level == 20 && width == 100) }
}
''' + install + r'''
final class Camera { var forceUpdate = false }
@MainActor final class Controller {
    var horos_syncOnLocationImpossible = false
    let _camera: Camera? = Camera()
    let _vrView = Renderer()
    let blendingView = DCMView()
    func apply(_ blendedImagePtr: UnsafeMutablePointer<Float>?, _ w: Int = 3, _ h: Int = 2,
               _ _moveCenter: Bool = false, rgb: Bool = false) {
        let isRGB = ObjCBool(rgb), previousWL: Float = 20, previousWW: Float = 100
        _camera?.forceUpdate = false
        ''' + call("MPRDCMView") + r'''
    }
}
func frame(_ value: Float, count: Int = 6) -> UnsafeMutablePointer<Float> {
    let pixels = malloc(count * 4)!.assumingMemoryBound(to: Float.self)
    pixels.initialize(repeating: value, count: count)
    return pixels
}
@main struct Test {
    @MainActor static func main() {
        var geometry = IsiXVTKRayCastImageGeometry()
        precondition(geometry.hasReadablePlane)
        for sample in [0, -1, Double.infinity, .nan] {
            geometry.sampleDistance = sample
            precondition(!geometry.hasReadablePlane)
        }
        geometry.sampleDistance = 1
        for size: (Int32, Int32) in [(0,2), (3,0), (5,2), (4,3)] {
            geometry.inUseSize = size
            precondition(!geometry.hasReadablePlane)
        }

        let host = Controller(), view = host.blendingView, pix = view.curDCM!
        let first = frame(7)
        pix.fImage = first
        func refused() {
            precondition(host.horos_syncOnLocationImpossible && host._camera!.forceUpdate)
            precondition(pix.fImage == first && first[5] == 7 && pix.pwidth == 3 && pix.pheight == 2)
            precondition(pix.pixelSpacingX == 1 && pix.originX == 0)
        }
        host.apply(nil); refused()
        host.apply(nil, 1, 1); refused()
        for (width,height) in [(0,2),(3,-1),(Int.max,2)] {
            host.apply(frame(99), width, height); refused()
        }
        host._vrView.sample = .nan
        host.apply(frame(77)); refused()
        host._vrView.sample = 2
        host._vrView.x = .infinity
        host.apply(frame(88)); refused()
        host._vrView.x = 3
        for phase in 0..<4 {
            host.apply(nil)
            precondition(host.horos_syncOnLocationImpossible && host._camera!.forceUpdate)
            host.apply(frame(Float(phase)))
            precondition(!host.horos_syncOnLocationImpossible && !host._camera!.forceUpdate)
            precondition(pix.fImage == first && first[5] == Float(phase))
        }
        precondition(pix.pixelSpacingX == 0.5 && pix.pixelSpacingY == 0.5 && pix.sliceThickness == 5 && view.scaleValue == 2)
        host._vrView.x = 8
        host.apply(first, 3, 2, true)
        precondition(pix.originX == 8 && pix.fImage == first && first[5] == 3 && !pix.hasItsColours)
        let replacement = frame(43, count: 8)
        host.apply(replacement, 4, 2, rgb: true)
        precondition(pix.fImage == replacement && pix.fImage[7] == 43 && pix.isRGB && pix.pwidth == 4 && view.reloads == 1)
        pix.fImage = nil
        host.apply(frame(5, count: 8), 4, 2, rgb: true)
        precondition(pix.fImage[7] == 5 && view.reloads == 2)
        // The colours of a grey series' picture are its table's; a colour series' are not, nor is a plane of values coloured.
        precondition(pix.hasItsColours)
        host.apply(pix.fImage, 4, 2, true, rgb: true)
        precondition(pix.hasItsColours)
        host._vrView.ofGreySeries = false
        host.apply(frame(5, count: 8), 4, 2, rgb: true)
        precondition(pix.isRGB && !pix.hasItsColours)
        host._vrView.ofGreySeries = true
        host.apply(frame(5, count: 8), 4, 2, rgb: true)
        host.apply(frame(6, count: 8), 4, 2)
        precondition(!pix.isRGB && !pix.hasItsColours)
        view.curDCM = nil
        host.apply(frame(42))
        precondition(host.horos_syncOnLocationImpossible && host._camera!.forceUpdate)
    }
}
'''

with tempfile.TemporaryDirectory(prefix="mpr-blend-") as work:
    folder = Path(work)
    program = folder / "check.swift"
    program.write_text(driver)
    flags = isix_modules.module_flags("IsiXImaging", folder / "modules")
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-sanitize=address", "-parse-as-library",
                    *flags, program, sources / "VolumeAllocation.swift", "-o", folder / "test"], check=True)
    subprocess.run([folder / "test"], check=True)
print("PASS: MPR and CPR skip empty or invalid overlays and recover through four phases under ASan")
