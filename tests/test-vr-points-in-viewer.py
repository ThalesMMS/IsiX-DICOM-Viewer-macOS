#!/usr/bin/env python3
"""The 3D points of the VR window and the point ROIs of its 2D viewer.

Each sphere of the window is a point ROI of the viewer, at the same index of
the view's lists and of the controller's. The code that keeps them together
(VRController+Points.swift, -[VRView throw3DPointOnSurface::] and the place of a
point in a series, MPRSourcePoint.place) is compiled here over stand-ins of the
viewer, its images and its ROIs, on synthetic axial and coronal stacks:

* a point marked in 3D once the viewer shows another plane goes to the image
  and the pixel of its position in the patient, not to those of its voxel in
  the window's volume, and one the viewer's images do not reach gets neither a
  sphere nor a ROI. On the window's own series the ROI is at the voxel;
* the points the window takes from the viewer, imported on several slices or
  put back by an undo, are each recorded on the slice of its ROI and not on the
  one on screen, so that a double click goes there; and a point deleted in 3D
  leaves the viewer, wherever its slice is by then, and not another point
  beside it; the double click tells the viewer in terms of its own images;
* the ROI has the colour of the point, whichever it is, without giving it to the
  next ROI drawn, and that of a new ROI when the point comes without one;
* a point ROI selected in another viewer, whose image is of another exam, has no
  point in the VR window (nor in the endoscopy's, which inherits it), nor in the
  surface window (SRController+Points.swift); those of the window's own viewer
  are shown and follow a move or another colour.

    python3 tests/test-vr-points-in-viewer.py [<git revision>]

A revision reads the sources from it instead of the tree: the negative control.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def source(name):
    path = 'Horos/Sources/' + name
    if revision:
        return subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], check=True, capture_output=True, text=True).stdout
    return (root / path).read_text(encoding='utf-8')


def member(text, signature):
    """The declaration of `signature`, from its line through its closing brace."""
    at = text.find(signature)
    if at < 0:
        sys.exit('FAIL: not found: ' + signature)
    start, depth = text.rindex('\n', 0, at) + 1, 0
    for index in range(text.index('{', at), len(text)):
        depth += {'{': 1, '}': -1}.get(text[index], 0)
        if depth == 0:
            return text[start:index + 1] + '\n'
    sys.exit('FAIL: not closed: ' + signature)


points = source('VRController+Points.swift')
points = points[points.index('    // MARK: - 3D points'):points.index('    // MARK: - ROI volumes')]
# The selector is of the plug-in contract; the colour, a C struct there, is a Swift one here.
points = points.replace('    @objc(add2DPoint:::::)\n', '')

surface = source('SRController+Points.swift')
surface = surface[surface.index('    /// The patient location of a 2D point ROI'):surface.index('    // MARK: ROI volumes')]

STANDINS = '''
import AppKit
import simd

enum NSSound { static func beep() {} }
enum ToolMode { case t2DPoint, tOval }
struct RGBColor: Equatable { var red: UInt16 = 0, green: UInt16 = 0, blue: UInt16 = 0 }

extension Notification.Name {
    static let OsirixRemoveROI = Notification.Name("removeROI"), OsirixUpdateView = Notification.Name("updateView")
}

final class MyPoint: NSObject {
    let x: Float, y: Float
    init(_ p: NSPoint) { x = Float(p.x); y = Float(p.y) }
}

@MainActor final class ROI: NSObject {
    /// The colour a new ROI takes: the one last chosen for them all.
    static let factory = RGBColor(red: 9000, green: 40000, blue: 8000)
    static var next = factory
    let type: ToolMode, pixelSpacingX: Float
    var rect = NSRect.zero, thickness: Float = 2, _pix: DCMPix?
    weak var curView: DCMView?
    private var colour = ROI.next
    var rgbcolor: RGBColor { get { colour } set { setColor(newValue, globally: true) } }
    func setColor(_ color: RGBColor, globally: Bool) { colour = color; if globally { ROI.next = color } }
    /// As in the application: without an image of its own, the one on screen.
    var pix: DCMPix! { _pix ?? curView?.curDCM }
    var points: NSMutableArray! { [MyPoint(rect.origin)] }
    init!(type: ToolMode, _ x: Float, _ y: Float, _ origin: NSPoint) { self.type = type; pixelSpacingX = x }
}

final class DCMPix: NSObject {
    let origin: SIMD3<Double>, cosines: [Double], pwidth: Int, pheight: Int
    let pixelSpacingX: Double, pixelSpacingY: Double, sliceInterval: Double
    init(_ origin: SIMD3<Double>, _ cosines: [Double], size: (Int, Int), spacing: (Double, Double), interval: Double) {
        self.origin = origin; self.cosines = cosines; (pwidth, pheight) = size
        (pixelSpacingX, pixelSpacingY) = spacing; sliceInterval = interval
    }
    private func axis(_ i: Int) -> SIMD3<Double> { SIMD3(cosines[i], cosines[i + 1], cosines[i + 2]) }
    func convertX(_ x: Float, pixY y: Float, toDICOMCoords d: UnsafeMutablePointer<Float>!, pixelCenter: Bool) {
        let half = pixelCenter ? 0.5 : 0
        let p = origin + (Double(x) - half) * pixelSpacingX * axis(0) + (Double(y) - half) * pixelSpacingY * axis(3)
        for i in 0..<3 { d[i] = Float(p[i]) }
    }
    func convertDICOMCoords(_ d: UnsafeMutablePointer<Float>!, toSliceCoords s: UnsafeMutablePointer<Float>!, pixelCenter: Bool) {
        let half = pixelCenter ? 0.5 : 0
        let v = SIMD3(Double(d[0]), Double(d[1]), Double(d[2])) - origin
        s[0] = Float(simd_dot(v, axis(0)) + half * pixelSpacingX)
        s[1] = Float(simd_dot(v, axis(3)) + half * pixelSpacingY)
        s[2] = Float(simd_dot(v, axis(6)))
    }
    static func originCorrected(accordingToOrientation pix: DCMPix!) -> NSPoint { .zero }
}

@MainActor final class DCMView: NSObject {
    var curImage = 0
    unowned let viewer: ViewerController
    init(_ viewer: ViewerController) { self.viewer = viewer }
    var curDCM: DCMPix? { viewer.pixList()[curImage] as? DCMPix }
    func roiSet(_ roi: ROI!) { roi.curView = self }
}

@MainActor final class ViewerController: NSObject {
    var images: NSMutableArray, rois: NSMutableArray
    let horos_movieCount = 1
    private(set) lazy var view = DCMView(self)
    init(_ stack: [DCMPix]) { images = NSMutableArray(array: stack); rois = Self.empty(stack.count) }
    static func empty(_ count: Int) -> NSMutableArray { NSMutableArray(array: (0..<count).map { _ in NSMutableArray() }) }
    func show(_ stack: [DCMPix]) { images = NSMutableArray(array: stack); rois = Self.empty(stack.count); view.curImage = 0 }
    func imageView() -> DCMView? { view }
    func pixList() -> NSMutableArray! { images }
    func roiList() -> NSMutableArray! { rois }
    func horos_pixList(at movie: Int) -> NSMutableArray? { images }
    func horos_roiList(at movie: Int) -> NSMutableArray? { rois }
}

@MainActor enum ROIEventEmitter { static func changed(_ roi: ROI) {} }

@MainActor enum MPRSourcePoint {
@@PLACE@@
}

enum CConversion { static func int(_ value: Double) -> Int32 { Int32(value) } }
struct Sphere: Equatable { var place: SIMD3<Float>, red: Float, green: Float, blue: Float }

@MainActor final class VRView: NSObject {
    unowned(unsafe) var horos_controller: VRController?
    var horos_point3DDefaultColorRed: Float = 0, horos_point3DDefaultColorGreen: Float = 1, horos_point3DDefaultColorBlue: Float = 0
    var needsDisplay = false, spheres: [Sphere] = []
    /// The voxel under the mouse, and its place in the patient.
    var under: (voxel: [Int], place: [Float])?
    func get3DPixelUnder2DPositionX(_ x: Float, y: Float, pixel: UnsafeMutablePointer<Int>!, position: UnsafeMutablePointer<Float>!,
                                    value: UnsafeMutablePointer<Float>!) -> Bool {
        guard let under else { return false }
        for i in 0..<3 { pixel[i] = under.voxel[i]; position[i] = under.place[i] }
        return true
    }
    func add3DPoint(_ x: Double, _ y: Double, _ z: Double, _ radius: Float, _ r: Float, _ g: Float, _ b: Float) {
        spheres.append(Sphere(place: SIMD3(Float(x), Float(y), Float(z)), red: r, green: g, blue: b))
    }
    func add3DPoint(_ x: Double, _ y: Double, _ z: Double) {
        add3DPoint(x, y, z, 5, horos_point3DDefaultColorRed, horos_point3DDefaultColorGreen, horos_point3DDefaultColorBlue)
    }
    func remove3DPoint(at index: UInt32) { spheres.remove(at: Int(index)) }
@@THROW@@
}

@MainActor final class VRController: NSObject {
    var viewer2DStorage: ViewerController?, vrView: VRView?
    let pixLists: [NSMutableArray?], curMovieIndexStorage: Int16 = 0
    var roi2DPointsArray: NSMutableArray? = [], sliceNumber2DPointsArray: NSMutableArray? = []
    var x2DPointsArray: NSMutableArray? = [], y2DPointsArray: NSMutableArray? = [], z2DPointsArray: NSMutableArray? = []
    init(_ viewer: ViewerController?, _ slices: NSMutableArray) {
        viewer2DStorage = viewer; pixLists = [slices]
        super.init()
        let view = VRView()
        view.horos_controller = self
        vrView = view
        NotificationCenter.default.addObserver(self, selector: #selector(remove3DPoint(_:)), name: .OsirixRemoveROI, object: nil)
    }
    func viewer2D() -> ViewerController! { viewer2DStorage }
    func factor() -> Float { 1 }
    var slices: [Int] { sliceNumber2DPointsArray as! [Int] }
    var rois: [ROI] { roi2DPointsArray as! [ROI] }
@@SHOWS@@
}

extension VRController {
@@POINTS@@
}

/// The surface window, whose lists are Swift arrays.
@MainActor final class SRController: NSObject {
    var viewer2DStorage: ViewerController?, srView: VRView? = VRView()
    var roi2DPointsArray: [ROI] = [], sliceNumber2DPointsArray: [Int] = []
    var x2DPointsArray: [Float] = [], y2DPointsArray: [Float] = [], z2DPointsArray: [Float] = []
    init(_ viewer: ViewerController?) { viewer2DStorage = viewer }
@@RECORD@@
}

extension SRController {
@@SURFACE@@
}

@main @MainActor struct Probe {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL:", message); failed = true }
    }

    // One volume of 60 x 80 x 40 voxels of 0.5 x 0.5 x 2 mm, cut in two planes.
    static let axial = (0..<40).map { DCMPix(SIMD3(-15, -20, Double($0) * 2), [1, 0, 0, 0, 1, 0, 0, 0, 1],
                                             size: (60, 80), spacing: (0.5, 0.5), interval: 2) }
    /// `count` coronal images from the front, the head at the top.
    static func coronal(_ count: Int) -> [DCMPix] {
        (0..<count).map { DCMPix(SIMD3(-15, -20 + Double($0) * 0.5, 78), [1, 0, 0, 0, 0, -1, 0, 1, 0],
                                 size: (60, 40), spacing: (0.5, 2), interval: 0.5) }
    }

    static func window(on viewer: ViewerController) -> VRController { VRController(viewer, viewer.images) }

    static func mark(_ voxel: [Int], in window: VRController) {
        let v = window.vrView!
        v.under = (voxel, [-15 + 0.5 * Float(voxel[0]), -20 + 0.5 * Float(voxel[1]), 2 * Float(voxel[2])])
        v.throw3DPointOnSurface(0, 0)
    }

    /// The slice a ROI of `viewer` is on, and its place in the patient.
    static func found(_ roi: ROI, in viewer: ViewerController) -> (slice: Int, place: SIMD3<Float>)? {
        for slice in 0..<viewer.rois.count where (viewer.rois[slice] as! NSMutableArray).contains(roi) {
            var d = [Float](repeating: 0, count: 3)
            (viewer.images[slice] as! DCMPix).convertX(Float(roi.rect.origin.x), pixY: Float(roi.rect.origin.y), toDICOMCoords: &d, pixelCenter: true)
            return (slice, SIMD3(d[0], d[1], d[2]))
        }
        return nil
    }

    static func countROIs(_ viewer: ViewerController) -> Int { viewer.rois.reduce(0) { $0 + ($1 as! NSMutableArray).count } }

    static func otherPlane() {
        let viewer = ViewerController(axial), vr = window(on: viewer)
        mark([20, 60, 10], in: vr)
        check(vr.slices == [10] && vr.rois.first?.rect.origin == NSPoint(x: 20, y: 60) && vr.rois.first.flatMap { found($0, in: viewer)?.slice } == 10,
              "on the window's own series the ROI is not at the voxel of the point: \\(vr.slices)")

        // The viewer shows the coronal plane of the same volume.
        viewer.show(coronal(80))
        vr.remove3DPointROI(vr.rois.first)
        mark([20, 60, 10], in: vr)
        if let roi = vr.rois.first, let (slice, place) = found(roi, in: viewer) {
            let off = place - SIMD3<Float>(-5, 10, 20)
            check(slice == 60 && vr.slices == [60], "the point is on coronal image \\(slice), recorded on \\(vr.slices), not 60")
            check(abs(off.x) <= 0.25 && abs(off.y) <= 0.25 && abs(off.z) <= 1, "the ROI is \\(off) mm from the 3D point")
            check(roi.pixelSpacingX == 0.5, "the ROI has the spacing of another image")
        } else {
            check(false, "a point marked over the coronal plane has no ROI")
        }
        check(vr.vrView!.spheres.count == vr.rois.count, "\\(vr.vrView!.spheres.count) spheres, \\(vr.rois.count) ROIs")

        // Twenty images from the front: y from -20 to -10.5 mm.
        for (voxel, inside) in [([20, 60, 10], false), ([20, 60, 30], false), ([20, 4, 30], true)] {
            let viewer = ViewerController(axial), vr = window(on: viewer)
            viewer.show(coronal(20))
            mark(voxel, in: vr)
            let counts = [vr.vrView!.spheres.count, vr.rois.count, vr.slices.count, countROIs(viewer)]
            check(counts == Array(repeating: inside ? 1 : 0, count: 4),
                  "a point \\(inside ? "in" : "outside") the viewer's images: spheres, ROIs, slices, ROIs of the viewer \\(counts)")
        }

        // Without a viewer the point is the window's alone.
        let alone = VRController(nil, NSMutableArray(array: axial))
        mark([20, 60, 10], in: alone)
        check(alone.vrView!.spheres.count == 1, "a point of a window without a viewer is not shown")
    }

    static func select(_ roi: ROI, in window: VRController) {
        window.add3DPoint(Notification(name: Notification.Name("ROISelected"), object: roi))
    }

    static func put(_ roi: ROI, on slice: Int, of viewer: ViewerController) {
        viewer.view.roiSet(roi)
        (viewer.rois[slice] as! NSMutableArray).add(roi)
    }

    /// Every point of the window on the slice its ROI has in the viewer, at its place.
    static func checkSlices(_ window: VRController, _ viewer: ViewerController, count: Int, _ when: String) {
        let where2D = window.rois.map { found($0, in: viewer) }
        check(window.slices.count == count && window.slices == where2D.map { $0?.slice ?? -1 },
              "\\(when): recorded on slices \\(window.slices), the ROIs are on \\(where2D.map { $0?.slice ?? -1 })")
        check(window.vrView!.spheres.map(\\.place) == where2D.map { $0?.place ?? .zero },
              "\\(when): the spheres are at \\(window.vrView!.spheres.map(\\.place))")
    }

    static func pointsFromTheViewer() {
        let viewer = ViewerController(axial), vr = window(on: viewer)
        func point() -> ROI { let roi = ROI(type: .t2DPoint, 0.5, 0.5, .zero)!; roi.rect.origin = NSPoint(x: 30, y: 40); return roi }
        let oval = ROI(type: .tOval, 0.5, 0.5, .zero)!
        // Imported on three slices with another one on screen, then any ROI selected.
        viewer.view.curImage = 20
        for slice in [5, 12, 30] { put(point(), on: slice, of: viewer) }
        put(oval, on: 20, of: viewer)
        select(oval, in: vr)
        checkSlices(vr, viewer, count: 3, "imported")

        // An undo puts copies in place of the ROIs.
        viewer.rois = ViewerController.empty(viewer.images.count)
        for slice in [5, 12, 30] { put(point(), on: slice, of: viewer) }
        select(oval, in: vr)
        checkSlices(vr, viewer, count: 3, "after an undo")

        // One of them selected while another slice is on screen.
        select(vr.rois[1], in: vr)
        checkSlices(vr, viewer, count: 3, "a point selected")

        // Deleted in 3D: gone from the viewer, and not back at the next selection.
        func delete(_ index: Int) { let p = vr.vrView!.spheres[index].place; vr.remove2DPoint(p.x, p.y, p.z) }
        delete(0)
        select(oval, in: vr)
        check(countROIs(viewer) == 2, "a point deleted in 3D leaves \\(countROIs(viewer)) point ROIs in the viewer, not 2")
        checkSlices(vr, viewer, count: 2, "after a deletion")

        // Two points less than a pixel apart: the one deleted is the one chosen.
        let close = point()
        close.rect.origin.x += 0.5
        put(close, on: 12, of: viewer)
        select(oval, in: vr)
        delete(2)
        check(countROIs(viewer) == 2 && found(close, in: viewer) == nil, "the point beside the one deleted in 3D is deleted")
        checkSlices(vr, viewer, count: 2, "after the deletion of one of two close points")

        // An image added before them since they were recorded.
        viewer.rois.insert(NSMutableArray(), at: 0)
        viewer.images.insert(axial[0], at: 0)
        delete(0)
        check(countROIs(viewer) == 1 && vr.vrView!.spheres.count == 1, "a point whose slice moved is deleted in 3D only")

        // The viewer on another plane, its images from the back to the front.
        viewer.show((0..<80).reversed().map { DCMPix(SIMD3(-15, -20 + Double($0) * 0.5, 78), [1, 0, 0, 0, 0, -1, 0, 1, 0],
                                                     size: (60, 40), spacing: (0.5, 2), interval: -0.5) })
        select(oval, in: vr)
        mark([20, 60, 10], in: vr)
        checkSlices(vr, viewer, count: 1, "on a reversed plane")
        delete(0)
        check(countROIs(viewer) == 0 && vr.vrView!.spheres.isEmpty, "a point on a reversed plane is not deleted")
    }

    /// A point ROI of the window's own viewer, then one of another viewer.
    static func otherViewer() {
        let viewer = ViewerController(axial), other = ViewerController(coronal(80))
        let vr = window(on: viewer), sr = SRController(viewer)
        let windows: [(String, VRView, (ROI) -> Void)] = [
            ("volume", vr.vrView!, { select($0, in: vr) }),
            ("surface", sr.srView!, { sr.add3DPoint(Notification(name: Notification.Name("ROISelected"), object: $0)) })]
        for (name, view, tell) in windows {
            viewer.rois = ViewerController.empty(viewer.images.count)
            let own = ROI(type: .t2DPoint, 0.5, 0.5, .zero)!, foreign = ROI(type: .t2DPoint, 0.5, 0.5, .zero)!
            own.rect.origin = NSPoint(x: 30, y: 40)
            foreign.rect.origin = NSPoint(x: 10, y: 10)
            viewer.view.curImage = 12
            put(own, on: 12, of: viewer)
            put(foreign, on: 7, of: other)
            tell(own)
            check(view.spheres.map(\\.place) == [SIMD3<Float>(-0.25, -0.25, 24)], "\\(name): a point of the window's viewer is at \\(view.spheres.map(\\.place))")
            tell(foreign)
            check(view.spheres.count == 1, "\\(name): a point of another viewer is shown, \\(view.spheres.count) points")
            own.rect.origin.x += 10
            own.setColor(RGBColor(red: 65535, green: 0, blue: 0), globally: false)
            tell(own)
            check(view.spheres.count == 1 && view.spheres[0].place.x == 4.75, "\\(name): a point moved in the window's viewer stays at \\(view.spheres.map(\\.place))")
            check(name == "surface" || view.spheres[0].red == 1, "\\(name): a point keeps its former colour")
        }
    }

    static func colours() {
        for (name, r, g, b) in [("green", 0, 1, 0), ("blue", 0, 0, 1), ("cyan", 0, 1, 1), ("black", 0, 0, 0), ("red", 1, 0, 0)] as [(String, Float, Float, Float)] {
            let viewer = ViewerController(axial), vr = window(on: viewer), view = vr.vrView!
            (view.horos_point3DDefaultColorRed, view.horos_point3DDefaultColorGreen, view.horos_point3DDefaultColorBlue) = (r, g, b)
            mark([20, 60, 10], in: vr)
            guard let roi = vr.rois.first else { check(false, "no \\(name) point"); continue }
            check(roi.rgbcolor == RGBColor(red: UInt16(r * 65535), green: UInt16(g * 65535), blue: UInt16(b * 65535)),
                  "the ROI of a \\(name) point has the colour \\(roi.rgbcolor)")
            check(ROI.next == ROI.factory, "the next ROI drawn takes the colour of a \\(name) point")
            ROI.next = ROI.factory
            select(roi, in: vr)
            let sphere = view.spheres.first
            check(view.spheres.count == 1 && [sphere?.red, sphere?.green, sphere?.blue] == [r, g, b],
                  "the \\(name) sphere changes colour when its ROI is selected")
        }
        let vr = window(on: ViewerController(axial))
        var mm: [Float] = [-5, 10, 20]
        vr.add2DPoint(20, 60, 10, &mm)
        check(vr.rois.first?.rgbcolor == ROI.factory, "a point added without a colour does not keep that of a new ROI")
    }

    static func main() {
        otherPlane()
        pointsFromTheViewer()
        otherViewer()
        colours()
        if failed { exit(1) }
    }
}
'''
main = STANDINS
for mark, text in (('@@PLACE@@', member(source('MPRSourcePoint.swift'), 'static func place(_ patient')),
                   ('@@THROW@@', member(source('VRView+Points3D.swift'), 'func throw3DPointOnSurface(')),
                   ('@@SHOWS@@', member(source('VRController+Editing.swift'), 'func horosViewerShowsSeries()')),
                   ('@@POINTS@@', points),
                   ('@@RECORD@@', member(source('SRController.swift'), 'static func patientLocation(')
                    + member(source('SRController.swift'), 'func record2DPoint(')),
                   ('@@SURFACE@@', surface)):
    main = main.replace(mark, text)

# The double click itself is not driven: a view takes the place it posts when the images are the viewer's.
mouse = source('VRView+Mouse.swift')
click = mouse[mouse.index('sliceNumber2DPointsArray?.object(at: selected)'):]
if ('showIn2D(pix[0], pix[1], pix[2], of: controller?.viewer2D()?.pixList())' not in click[:900]
        or 'object: images ?? horos_pixList' not in member(mouse, 'func showIn2D(')):
    sys.exit('FAIL: the double click on a point gives its slice for the images of the window, not for those of its 2D viewer')

with tempfile.TemporaryDirectory(prefix='isix-vr-points-') as tmp:
    code, probe = Path(tmp) / 'Probe.swift', Path(tmp) / 'probe'
    code.write_text(main, encoding='utf-8')
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', str(code), '-o', str(probe)],
                           capture_output=True, text=True, timeout=300)
    if build.returncode:
        sys.exit('the probe did not compile\n' + build.stderr[-4000:])
    run = subprocess.run([str(probe)], capture_output=True, text=True, timeout=60)
    print(run.stdout, end='')
    if run.returncode:
        sys.exit(run.stderr[-1500:] or 1)
print('ok: the points of the VR window and the point ROIs of its viewer stay the same points, in place and in colour')
