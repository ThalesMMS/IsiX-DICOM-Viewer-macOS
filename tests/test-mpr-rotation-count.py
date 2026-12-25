#!/usr/bin/env python3
"""The rotation and the batch the 3D MPR exports.

The images of a rotation are those asked for, whatever the number of phases of
the series. A rotation and a batch stop at the first image that cannot be
written, with the files of those before it: the loops went on, with an alert for
each image after it. The two loops are compiled as they stand.
"""
from pathlib import Path
import subprocess
import tempfile

import private_tmpdir  # noqa: F401

sources = Path(__file__).resolve().parents[1] / 'Horos/Sources'
controller = (sources / 'MPRController.swift').read_text()
start = controller.index('if _dcmSeriesMode == 1 { // 3D rotation')
rotation = controller[start:controller.index('\n                curExportView?.vrView?.endRenderImageWithBestQuality()', start)]
write = controller[controller.index('            let writeImage = {'):controller.index('            // CURRENT image only', controller.index('            let writeImage = {'))]
batch = (sources.parents[1] / 'Modules/IsiXDICOMFile/Sources/SeriesExportBatch.swift')
driver = r'''
import AppKit
final class Export {}
class VRView: NSObject {
    var exportDCM: Export? = Export()
    /// The images written so far, and the one from which none can be.
    var written = 0, failsAt = Int.max
    func setViewSizeToMatrix3DExport() {}
    func setLOD(_ value: Int) {}
    func factor() -> Float { 1 }
    func write() -> String? { written += 1; return written < failsAt ? "/\(written).dcm" : nil }
    func writeDCMCurrentImage(in16bit: Bool) -> String? { write() }
}
struct ViewSecondaryCapture {
    let view: Plane
    func write(through export: Export?, size: Int, views: [Any]?, viewsRect: [Any]?, exportSpacingAndOrigin: Bool, reportsFailure: Bool) -> [AnyHashable: Any] {
        precondition(export != nil && exportSpacingAndOrigin && !reportsFailure)
        return view.vrView!.write().map { ["file": $0] } ?? [:]
    }
}
final class Point3D {
    let x: Float, y: Float, z: Float
    init(_ x: Float, _ y: Float, _ z: Float) { (self.x, self.y, self.z) = (x, y, z) }
    static func point(withX x: Float, y: Float, z: Float) -> Point3D? { Point3D(x, y, z) }
}
final class Camera { var position: Point3D? = Point3D(0, 0, 0), focalPoint: Point3D? = Point3D(0, 0, 0) }
final class Pix { func orientation(_ cosines: UnsafeMutablePointer<Float>) { for i in 0..<9 { cosines[i] = i % 4 == 0 ? 1 : 0 } } }
class Plane {
    var angleMPR: Float = 0
    var LOD = 0
    let vrView: VRView? = VRView(), camera: Camera? = Camera(), pix: Pix? = Pix()
    func restoreCamera() {}
    func updateViewMPR(_ value: Bool = false) {}
    func restoreCameraAndCheckForFrame(_ value: Bool) {}
    func exportNSImageCurrentImage(withSize: Int) -> Int? { 1 }
}
class Window { func makeFirstResponder(_ view: Plane?) {} }
class Progress {
    var frames = 0, maxValue: Double = 0
    func progress() -> Progress? { self }
    func increment(by amount: Int) { frames += amount }
    func aborted() -> Bool { false }
}
final class VRExportLayout { init(view: VRView, pixelSize: Int) {}; func restore() {} }
let HorosObjCExceptionKey = "exception"
enum HorosObjCException { static func perform(_ body: () -> Void) throws { body() } }
enum ReconstructionPreferences { static let exportIncludesAllViews = "all" }
func addObject(_ target: NSMutableArray?, _ value: Int?) { if let value { target?.add(value) } }
final class Controller {
    let window: Window? = Window()
    let mprView1: Plane? = Plane(), mprView2: Plane? = Plane(), mprView3: Plane? = Plane()
    var curExportView: Plane?
    let _dcmRotation = 180, _dcmRotationDirection = 0, _LOD = 1, dcmQuality = 1
    let _dcmInterval: Float = 2, _dcmBatchReverse = false, _dcmTo: Int32 = 4, _dcmFrom: Int32 = 0
    let preferenceStore = ["all":false], quicktimeExportMode = false, qtFileArray: NSMutableArray? = []
    var _dcmSeriesMode = 1, dcmNumberOfFrames: Int32 = 5, dcmBatchNumberOfFrames: Int32 = 5, _maxMovieIndex: Int32 = 9
    var _dcmBatchNumberOfFrames: Int32 { dcmBatchNumberOfFrames }
    var dcmFormat = 0
    func run(_ format: Int, count: Int32, failsAt: Int = .max) {
        dcmFormat = format
        (dcmNumberOfFrames, dcmBatchNumberOfFrames) = (count, count)
        curExportView = mprView1
        curExportView!.vrView!.failsAt = failsAt
        let hiddenVRView: VRView? = nil
        let progress: Progress? = Progress()
        let views = NSArray(), viewsRect = NSArray(), resizeImage = 0
        let batch = SeriesExportBatch()
WRITE
ROTATION
        let written = min(Int(count), failsAt - 1)
        precondition(dcmNumberOfFrames == count && batch.total == Int(count) && progress?.maxValue == Double(count))
        precondition(batch.files == (0..<written).map { "/\($0 + 1).dcm" }, "\(batch.files)")
        precondition(batch.failed == (failsAt <= Int(count)) && progress?.frames == written)
        precondition(curExportView!.vrView!.written == min(Int(count), failsAt), "\(curExportView!.vrView!.written) images tried")
        if _dcmSeriesMode == 1 && !batch.failed { precondition(abs(mprView2!.angleMPR - 180) < 0.001) }
    }
}
for series in [1, 0] {
    for format in 0...1 {
        for count: Int32 in [1, 5, 10, 17] {
            let controller = Controller()
            controller._dcmSeriesMode = series
            controller.run(format, count: count)
        }
        let controller = Controller()
        controller._dcmSeriesMode = series
        controller.run(format, count: 17, failsAt: 3)
    }
}
print("PASS: 10 phases, 1/5/10/17 rotation and batch frames, RGB and full depth, stopped at the first not written")
'''.replace('WRITE', write).replace('ROTATION', rotation)
with tempfile.TemporaryDirectory(prefix='mpr-rotation-') as tmp:
    folder = Path(tmp)
    (folder / 'main.swift').write_text(driver)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', folder / 'main.swift', batch, '-o', folder / 'check'], check=True)
    subprocess.run([folder / 'check'], check=True)
