#!/usr/bin/env python3
"""The region growing window grows from the image that was clicked, into the
time point that was computed.

The window's controller, its preview and its computation, with the region
growing and the results of ITKSegmentation3D, run here on a small series with
the application's own sources. The viewer, its images and its ROIs are
stand-ins, and ITK's connected threshold is a flood fill in Swift, so the test
needs no build of the application.

The series has a structure in its first images and another tissue, of another
value, at the same place of the last ones:

- in the whole volume, a click, a scroll to the other tissue and Compute give
  the region that Compute gives without the scroll, and the preview made again
  after the scroll is still that of the click;
- one image grows in the image shown, by its own value, and its preview from there;
- images of several matrices, which are no volume, have the preview of the
  image shown alone, in its own pixels, though the 3D preview is on in the
  preferences, and are not grown as a volume;
- the selector the plug-ins call, and a seed a plug-in puts in the window, grow
  from the image shown, as before;
- the cross is drawn where the region would grow from;
- a result merged with the brushes of its image is one undo step, that of the
  computation: the merge records none of its own;
- such a merge, in one image, in the volume or in every time point, leaves the
  locked brushes as they are and says once how many;
- a series replaced or put in another order asks for another click;
- in a new series, a result goes to its own time point, with the outside value
  around it, whether the growing propagates in 4D or not and whichever time
  point the window of the results shows; the time points not computed stay the
  images copied, and a window that no longer has the series' slices is not
  written to;
- the polygons and the brushes of a whole series, and the brush of one image,
  have the origin and the pixel size of the image each is on, which a paste and a .roi file place them by, where the images are
  moved in their own plane (a tilted gantry); in a straight series, those of the
  image shown, as before.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
import harness_defaults  # noqa: E402
import isix_modules  # noqa: E402

root = Path(__file__).resolve().parents[1]
SOURCES = ('ITKVolumeImport.swift', 'ITKSegmentation3DController.swift', 'ITKSegmentation3DController+RegionGrowing.swift',
           'ITKSegmentation3D+RegionGrowing.swift', 'ITKSegmentation3D+Results.swift')

STANDINS = r'''
import Cocoa
import IsiXROI
import IsiXSegmentation

@objc public enum ToolMode: Int16 { case tWL = 0, tCPolygon = 11, tPlain = 20 }
let ROI_selected = 2
struct RGBColor { var red: UInt16 = 0, green: UInt16 = 0, blue: UInt16 = 0 }
extension Notification.Name {
    static let OsirixMouseDown = Notification.Name("down"), OsirixCloseViewer = Notification.Name("close")
    static let HorosDrawObjectsCanvas = Notification.Name("draw"), OsirixAddROI = Notification.Name("add")
    static let OsirixROIChange = Notification.Name("change"), OsirixROISelected = Notification.Name("selected")
    static let OsirixRemoveROI = Notification.Name("remove")
}

public final class DCMPix: NSObject {
    let pwidth: Int, pheight: Int
    let fImage: UnsafeMutablePointer<Float>?
    var pixelSpacingX = 1.0, pixelSpacingY = 1.0, sliceThickness = 1.0, origin = NSPoint.zero
    let originX = 0.0, originY = 0.0, originZ = 0.0, sliceInterval = 1.0
    init(width: Int, height: Int, pixels: UnsafeMutablePointer<Float>) { pwidth = width; pheight = height; fImage = pixels }
    func pixelsWereEdited() {}
    func getPixelValueX(_ x: Int, y: Int) -> Float { fImage![y * pwidth + x] }
    static func originCorrected(accordingToOrientation pix: DCMPix?) -> NSPoint { pix?.origin ?? .zero }
}

final class MyPoint: NSObject {
    let point: NSPoint
    init(point: NSPoint) { self.point = point }
}

public final class ROI: NSObject {
    let type: ToolMode
    /// The pixels of a brush, by their index in the image.
    var painted: Set<Int> = []
    var area: Int { painted.count }
    var pix: DCMPix?, points: NSMutableArray? = NSMutableArray(), name: String!, comments: String?
    var roImode = 0, sliceThickness = 0.0, rgbcolor = RGBColor(), locked = false
    var pixelSpacingX = 0.0, pixelSpacingY = 0.0, imageOrigin = NSPoint.zero
    /// A polygon for `pix`.
    init(of pix: DCMPix) {
        type = .tCPolygon
        super.init()
        takePixels(of: pix)
    }
    init(texture: UnsafeMutablePointer<UInt8>, textWidth: Int32, textHeight: Int32, textName: String, positionX: Int32, positionY: Int32,
         spacingX: Float, spacingY: Float, imageOrigin: NSPoint) {
        type = .tPlain
        painted = Set((0..<Int(textWidth * textHeight)).filter { texture[$0] == 255 })
        name = textName
        pixelSpacingX = Double(spacingX)
        pixelSpacingY = Double(spacingY)
        self.imageOrigin = imageOrigin
    }
    func reduceTextureIfPossible() -> Bool { area == 0 }
    func merge(withTexture other: ROI) { painted.formUnion(other.painted) }
    func editByHand() {}
}

@MainActor final class DCMView: NSObject {
    var curImage = 0, curDCM: DCMPix?, needsDisplay = false, wl: Float = 40, ww: Float = 400
    unowned let viewer: ViewerController
    init(_ viewer: ViewerController) { self.viewer = viewer }
    func setIndex(_ index: Int) { curImage = index; curDCM = viewer.pixList()?[index] as? DCMPix }
    func sendSyncMessage(_ inc: Int) {}
    func roiSet() {}
    func selectAll(_ sender: Any?) { for case let roi as ROI in viewer.rois[viewer.movie][curImage] as! NSMutableArray { roi.roImode = ROI_selected } }
    func getWLWW(_ level: inout Float, _ width: inout Float) { level = wl; width = ww }
    func setWLWW(_ level: Float, _ width: Float) { wl = level; ww = width }
}

/// A viewer over the volumes of its time points.
@MainActor public final class ViewerController: NSObject {
    static let side = 16, slices = 8
    var volumes: [UnsafeMutablePointer<Float>] = [], pixes: [NSMutableArray] = [], rois: [NSMutableArray] = []
    var movie = 0
    var window: NSWindow? { nil }
    private(set) lazy var view = DCMView(self)

    /// Time points whose voxel (x, y, z) has the value `voxel` gives.
    init(movies: Int = 1, voxel: (_ x: Int, _ y: Int, _ z: Int, _ movie: Int) -> Float) {
        super.init()
        for m in 0..<movies {
            let plane = Self.side * Self.side
            let volume = UnsafeMutablePointer<Float>.allocate(capacity: plane * Self.slices)
            for i in 0..<plane * Self.slices { volume[i] = voxel(i % Self.side, i / Self.side % Self.side, i / plane, m) }
            volumes.append(volume)
            pixes.append(NSMutableArray(array: (0..<Self.slices).map { DCMPix(width: Self.side, height: Self.side, pixels: volume + $0 * plane) }))
            rois.append(NSMutableArray(array: (0..<Self.slices).map { _ in NSMutableArray() }))
        }
        view.setIndex(0)
    }
    /// One time point of square images of `sides`, one right after the other in its volume.
    init(sides: [Int], voxel: (_ x: Int, _ y: Int, _ z: Int) -> Float) {
        super.init()
        let volume = UnsafeMutablePointer<Float>.allocate(capacity: sides.reduce(0) { $0 + $1 * $1 }), images = NSMutableArray()
        var place = volume
        for (z, side) in sides.enumerated() {
            for i in 0..<side * side { place[i] = voxel(i % side, i / side, z) }
            images.add(DCMPix(width: side, height: side, pixels: place))
            place += side * side
        }
        (volumes, pixes, rois) = ([volume], [images], [NSMutableArray(array: sides.map { _ in NSMutableArray() })])
        view.setIndex(0)
    }
    func pixList() -> NSMutableArray! { pixes[movie] }
    func pixList(_ i: Int) -> NSMutableArray! { pixes[i] }
    func roiList() -> NSMutableArray! { rois[movie] }
    func volumePtr() -> UnsafeMutablePointer<Float>! { volumes[movie] }
    func imageView() -> DCMView! { view }
    func maxMovieIndex() -> Int16 { Int16(pixes.count) }
    func curMovieIndex() -> Int16 { Int16(movie) }
    func setMovieIndex(_ i: Int16) { movie = Int(i); view.setIndex(view.curImage) }
    var undoSteps = 0, merges = 0
    func add(toUndoQueue: String) { undoSteps += 1 }
    var volumic = true, spatialOrders = 0
    func putSlicesInSpatialOrder() { spatialOrders += 1 }
    func isDataVolumicIn4D(_ all: Bool) -> Bool { volumic }
    func isDataVolumicIn4D(_ all: Bool, checkEverythingLoaded: Bool, tryToCorrect: Bool) -> Bool { volumic }
    func needsDisplayUpdate() {}
    func adjustSlider() {}
    /// As the application.
    func mergeBrushROI(_ sender: Any?, rois: [Any]?, roiList: NSMutableArray?) {
        merges += 1
        ViewerBrushROIs.merge(rois ?? []) { roiList?.remove($0) }
    }
    var horos_curMovieIndex: Int { movie }
    var horos_imageView: DCMView? { view }
    func selectedROIs() -> NSMutableArray! {
        NSMutableArray(array: (rois[movie][view.curImage] as! NSMutableArray).filter { ($0 as! ROI).roImode == ROI_selected })
    }
    /// As the application, for the image shown.
    func horosMakeROI(_ type: ToolMode) -> ROI? { view.curDCM.map { ROI(of: $0) } }
    static var opened: [ViewerController] = []  // a window keeps its viewer
    func horosDuplicatedViewerWindow() -> ViewerController? {
        Self.opened.append(ViewerController(movies: pixes.count) { x, y, z, m in volumes[m][(z * Self.side + y) * Self.side + x] })
        return Self.opened.last
    }
    func voxels(movie: Int) -> [Float] { Array(UnsafeBufferPointer(start: volumes[movie], count: Self.side * Self.side * Self.slices)) }

    /// The pixels of the ROIs named `name` in each image of time point `movie`.
    func areas(_ name: String, movie: Int = 0) -> [Int] {
        rois[movie].map { slice in (slice as! NSMutableArray).compactMap { $0 as? ROI }.filter { $0.name == name }.reduce(0) { $0 + $1.area } }
    }
}

@MainActor struct ViewerROISlices {
    let lists: NSMutableArray
    init?(_ viewer: ViewerController, movie: Int) { lists = viewer.rois[movie] }
    func list(at index: Int) -> NSMutableArray? { lists[index] as? NSMutableArray }
}

@MainActor enum ViewerROIEdits {
    static func post(_ name: Notification.Name, _ object: Any?) {}
    static func remove(from viewer: ViewerController, movie: Int, where matches: (ROI) -> Bool) {
        for case let slice as NSMutableArray in viewer.rois[movie] {
            for case let roi as ROI in Array(slice) where matches(roi) { slice.remove(roi) }
        }
    }
}

@MainActor enum HorosAlertPanel {
    static var messages: [String] = []
    static func runInformational(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        messages.append(message)
        return 1
    }
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        messages.append(message)
        return 1
    }
}

@MainActor enum SegmentationSeedPoint {
    static var crosses = 0
    static func texts(viewer: ViewerController, x: Int32, y: Int32) -> (pixel: String, world: String, value: String) { ("\(x) \(y)", "", "") }
    static func drawCross(at point: NSPoint, userInfo: [AnyHashable: Any]?, backingScaleFactor: CGFloat) { crosses += 1 }
    static func intValue(_ value: Any?) -> Int32 { (value as? NSNumber)?.int32Value ?? 0 }
}

struct ProcessGraph {
    nonisolated(unsafe) static let store = UserDefaults(suiteName: harnessDomainName("org.horos.test.region-growing"))!
    var preferences: UserDefaults { Self.store }
}
struct PreferencesSource {
    let processGraph = ProcessGraph()
    static let process = PreferencesSource()
}

final class HorosFormView: NSObject {
    let fields: [NSTextFieldCell]
    init(_ values: [String]) { fields = values.map { NSTextFieldCell(textCell: $0) } }
    var numberOfRows: Int { fields.count }
    func cell(atRow row: Int, column: Int) -> NSTextFieldCell? { fields[row] }
}
extension NSWindowController {
    func loadWindowReadingCatalog() -> Bool { true }  // no nib: the test connects the outlets
}
extension ITKSegmentation3DController {
    var selectedAlgorithm: RegionGrowingAlgorithm { .interval }
    func fillAlgorithmPopup() {}
    func changeAlgorithm(_ sender: Any!) { preview(sender) }
}

final class WaitRendering {
    init(_ message: String) {}
    func showWindow(_ sender: Any?) {}
    func setString(_ message: String) {}
    func close() {}
}

// The adapters: ITK's connected threshold as a flood fill, and VTK's outline as a box.
public final class IsiXITKVolume: NSObject {
    let voxels: UnsafeMutablePointer<Float>, width: Int, height: Int, depth: Int
    init(voxels: UnsafeMutablePointer<Float>, width: Int, height: Int, depth: Int, origin: [Double], spacing: [Double], owner: Any?) throws {
        (self.voxels, self.width, self.height, self.depth) = (voxels, width, height, depth)
    }
}
final class IsiXITKMask {
    let width: Int, height: Int, bytes: UnsafeMutablePointer<UInt8>
    init(_ volume: IsiXITKVolume) {
        width = volume.width
        height = volume.height
        bytes = .allocate(capacity: width * height * volume.depth)
        bytes.initialize(repeating: 0, count: width * height * volume.depth)
    }
}
struct IsiXITKRegionGrowingParameters {
    enum Filter { case connectedThreshold, neighborhoodConnected, confidenceConnected }
    var filter = Filter.connectedThreshold, lower: Float = 0, upper: Float = 0, radius: Int32 = 0, multiplier: Float = 0, iterations: Int32 = 0
}
enum IsiXITKRegionGrowing {
    static func grow(_ volume: IsiXITKVolume, seedX x: Int, y: Int, z: Int, parameters: IsiXITKRegionGrowingParameters) throws -> IsiXITKMask {
        let mask = IsiXITKMask(volume)
        var pending = [(x, y, z)]
        while let (x, y, z) = pending.popLast() {
            guard (0..<volume.width).contains(x), (0..<volume.height).contains(y), (0..<volume.depth).contains(z) else { continue }
            let i = (z * volume.height + y) * volume.width + x
            guard mask.bytes[i] == 0, volume.voxels[i] >= parameters.lower, volume.voxels[i] <= parameters.upper else { continue }
            mask.bytes[i] = 255
            pending += [(x - 1, y, z), (x + 1, y, z), (x, y - 1, z), (x, y + 1, z), (x, y, z - 1), (x, y, z + 1)]
        }
        return mask
    }
}
struct IsiXVTKContour {
    enum Tracer { case contourFilter }
    /// The box of the mask, in the order of VTK's points: 0, 2, 3, 1 around it.
    var points: [(x: Int, y: Int)] = []
    var lineCount: Int { points.count }
    var pointCount: Int { points.count }
    func x(at index: Int) -> Double { Double(points[index].x) - 0.5 }
    func y(at index: Int) -> Double { Double(points[index].y) - 0.5 }
    static func trace(_ map: UnsafeMutablePointer<UInt8>, width: Int, height: Int, tracer: Tracer, largestRegion: Bool) throws -> IsiXVTKContour {
        let painted = (0..<width * height).filter { map[$0] != 0 }, xs = painted.map { $0 % width }, ys = painted.map { $0 / width }
        guard let l = xs.min(), let r = xs.max(), let t = ys.min(), let b = ys.max() else { return .init() }
        return .init(points: [(l, t), (l, b + 1), (r + 1, t), (r + 1, b + 1)])
    }
}
public final class ITKSegmentation3D: NSObject {
    let volume: IsiXITKVolume
    @MainActor weak var preview: RegionGrowingPreview<ROI>?
    init?(_ pix: NSMutableArray?, _ voxels: UnsafeMutablePointer<Float>?, _ slice: Int) {
        guard let volume = ITKVolumeImport.volume(pix: pix, voxels: voxels, slice: slice, resampleData: false) else { return nil }
        self.volume = volume
    }
}
'''

DRIVER = r'''
import Cocoa
import IsiXPreferences
import IsiXSegmentation

func expect(_ ok: Bool, _ reason: String) { if !ok { FileHandle.standardError.write(Data("FAIL: \(reason)\n".utf8)); exit(1) } }
@MainActor func matrix(_ cell: NSCell, selected: Int) -> NSMatrix {
    let matrix = NSMatrix(frame: .zero, mode: .radioModeMatrix, prototype: cell, numberOfRows: 2, numberOfColumns: 1)
    for (tag, cell) in matrix.cells.enumerated() { cell.tag = tag }
    matrix.selectCell(withTag: selected)
    return matrix
}
let preferences = ProcessGraph.store
preferences.set(true, for: VolumeRenderingPreferences.previewGrowingRegion)
preferences.set(true, for: VolumeRenderingPreferences.preview3DGrowingRegion)

/// The window of `viewer`: whole volume or one image, regions as ROIs or in a new series.
@MainActor func panel(_ viewer: ViewerController, wholeVolume: Bool, newSeries: Bool = false) -> ITKSegmentation3DController {
    let controller = ITKSegmentation3DController(viewer: viewer)
    controller.growingMode = matrix(NSButtonCell(), selected: wholeVolume ? 1 : 0)
    controller.outputResult = matrix(NSButtonCell(), selected: newSeries ? 1 : 0)
    controller.params = HorosFormView(["50"])
    controller.newNameField = NSTextField(string: "Grown")
    // The inside is the series' own, the outside -7.
    controller.pixelsSet = matrix(NSButtonCell(), selected: 1)
    controller.pixelsValue = matrix(NSTextFieldCell(), selected: 0)
    controller.pixelsValue?.cell(withTag: 1)?.floatValue = -7
    return controller
}
@MainActor func click(_ controller: ITKSegmentation3DController, _ viewer: ViewerController, x: Int, y: Int) {
    controller.mouseViewerDown(NSNotification(name: .OsirixMouseDown, object: viewer, userInfo: ["X": x, "Y": y]))
}
@MainActor func crossIsDrawn(_ controller: ITKSegmentation3DController, _ viewer: ViewerController) -> Bool {
    let before = SegmentationSeedPoint.crosses
    controller.drawStartingPoint(Notification(name: .HorosDrawObjectsCanvas, object: viewer.view))
    return SegmentationSeedPoint.crosses > before
}

// A structure of 100 in images 0 to 3 and another tissue of 500 in 5 to 7, both 4 x 4 at (3, 3).
@MainActor func series() -> ViewerController {
    let viewer = ViewerController { x, y, z, _ in (3...6).contains(x) && (3...6).contains(y) && z != 4 ? (z < 4 ? 100 : 500) : 0 }
    viewer.view.setIndex(2)
    return viewer
}
let structure = [16, 16, 16, 16, 0, 0, 0, 0], tissue = [0, 0, 0, 0, 0, 16, 16, 16]
let previewName = ITKSegmentation3DController.previewName

// Images of several matrices, a larger localizer at each end: the preference of the 3D preview stays on, and only the
// image shown has one, grown in its own pixels. The whole of them is not grown as a volume.
do {
    let viewer = ViewerController(sides: [24, 16, 16, 16, 24]) { x, y, z in
        (1...3).contains(z) ? ((3...6).contains(x) && (3...6).contains(y) ? 100 : 0) : 100
    }
    viewer.volumic = false
    let controller = panel(viewer, wholeVolume: false)
    for shown in 1...4 {
        viewer.view.setIndex(shown)
        click(controller, viewer, x: 4, y: 5)
        let expected = (0..<5).map { $0 != shown ? 0 : shown == 4 ? 24 * 24 : 16 }
        expect(viewer.areas(previewName) == expected, "image \(shown) of a mixed series: the preview is \(viewer.areas(previewName))")
    }
    controller.compute(nil)
    expect(viewer.areas("Grown") == [0, 0, 0, 0, 24 * 24], "the last image of a mixed series grew \(viewer.areas("Grown"))")
    controller.growingMode?.selectCell(withTag: 1)
    controller.newNameField?.stringValue = "Whole"
    controller.compute(nil)
    expect(viewer.areas("Whole") == [0, 0, 0, 0, 0], "a mixed series grew as a volume: \(viewer.areas("Whole"))")
}

// Without a scroll, then with one between the click and Compute.
for scroll in [2, 6, 4] {
    let viewer = series(), controller = panel(viewer, wholeVolume: true)
    click(controller, viewer, x: 4, y: 5)
    expect(viewer.areas(previewName) == structure, "the preview of the click is \(viewer.areas(previewName))")
    expect(viewer.spatialOrders == 1, "the slices of a sorted series are not put along their normal at the click")
    viewer.view.setIndex(scroll)
    controller.preview(nil)
    expect(viewer.areas(previewName) == structure, "the preview made again at image \(scroll) is \(viewer.areas(previewName))")
    expect(crossIsDrawn(controller, viewer) == (scroll == 2), "the cross at image \(scroll) of a seed clicked on image 2")
    controller.compute(nil)
    expect(viewer.areas("Grown") == structure && viewer.areas(previewName).allSatisfy { $0 == 0 },
           "computed at image \(scroll), the region is \(viewer.areas("Grown"))")
    expect(controller.startingPoint() == NSPoint(x: 4, y: 5), "the starting point plug-ins read")
}

// One image: the one shown, by its own value.
do {
    let viewer = series(), controller = panel(viewer, wholeVolume: false)
    click(controller, viewer, x: 4, y: 5)
    viewer.view.setIndex(6)
    expect(crossIsDrawn(controller, viewer), "one image grows wherever it is shown")
    // The 3D preview, on here, starts where Compute does.
    controller.preview(nil)
    expect(viewer.areas(previewName) == tissue, "the preview of one image, made again at image 6, is \(viewer.areas(previewName))")
    controller.compute(nil)
    expect(viewer.areas("Grown") == [0, 0, 0, 0, 0, 0, 16, 0], "one image grew \(viewer.areas("Grown"))")
}

// Merged with the brushes of the image: one undo step, that of the computation.
preferences.set(true, for: VolumeRenderingPreferences.mergeWithExistingROIs)
do {
    let viewer = series(), controller = panel(viewer, wholeVolume: false)
    click(controller, viewer, x: 4, y: 5)
    viewer.undoSteps = 0
    controller.compute(nil)
    expect(viewer.merges == 1 && viewer.undoSteps == 1, "a merged result makes \(viewer.merges) merges and \(viewer.undoSteps) undo steps")
}

// With brushes of other names in the images, one locked and one not: the locked ones stay as they are, the others are
// merged, and the user is told once how many stayed, of one image, of the volume and of every time point.
for (whole, movies) in [(false, 1), (true, 1), (true, 2)] {
    let viewer = ViewerController(movies: movies) { x, y, z, _ in (3...6).contains(x) && (3...6).contains(y) && z < 4 ? 100 : 0 }
    viewer.view.setIndex(2)
    @MainActor func brush(_ name: String, _ index: Int, _ slice: Int, _ movie: Int, locked: Bool) -> ROI {
        var texture = [UInt8](repeating: 0, count: 256)
        texture[index] = 255
        let roi = ROI(texture: &texture, textWidth: 16, textHeight: 16, textName: name, positionX: 0, positionY: 0, spacingX: 1, spacingY: 1, imageOrigin: .zero)
        roi.locked = locked
        (viewer.rois[movie][slice] as! NSMutableArray).add(roi)
        return roi
    }
    var reviewed: [(roi: ROI, list: NSMutableArray)] = []
    for movie in 0..<movies {
        for slice in [1, 2] {
            // A pixel of the region, and one beside it.
            reviewed.append((brush("Reviewed", 5 * 16 + 4, slice, movie, locked: true), viewer.rois[movie][slice] as! NSMutableArray))
            _ = brush("Free", 200, slice, movie, locked: false)
        }
        // Alone on an image without the region: no merge leaves it out.
        reviewed.append((brush("Reviewed", 0, 7, movie, locked: true), viewer.rois[movie][7] as! NSMutableArray))
    }
    preferences.set(movies > 1, for: VolumeRenderingPreferences.growingRegionPropagateIn4D)
    let controller = panel(viewer, wholeVolume: whole)
    click(controller, viewer, x: 4, y: 5)
    HorosAlertPanel.messages = []
    controller.compute(nil)
    let what = "\(whole ? "volume" : "one image"), \(movies) time points"
    expect(reviewed.allSatisfy { $0.list.contains($0.roi) && $0.roi.locked && $0.roi.name == "Reviewed" && $0.roi.area == 1 },
           "\(what): a locked brush was merged or changed")
    for movie in 0..<movies {
        expect(viewer.areas("Grown", movie: movie) == (whole ? [16, 17, 17, 16, 0, 0, 0, 0] : [0, 0, 17, 0, 0, 0, 0, 0]),
               "\(what): the result merged with the free brushes is \(viewer.areas("Grown", movie: movie))")
        expect(viewer.areas("Free", movie: movie) == (whole ? [0, 0, 0, 0, 0, 0, 0, 0] : [0, 1, 0, 0, 0, 0, 0, 0]),
               "\(what): the free brushes left are \(viewer.areas("Free", movie: movie))")
    }
    expect(HorosAlertPanel.messages == ["Locked ROIs, not merged: \(whole ? 2 * movies : 1). Unlock them to merge them."],
           "\(what): the user is told \(HorosAlertPanel.messages)")
}
preferences.set(false, for: VolumeRenderingPreferences.growingRegionPropagateIn4D)
preferences.set(false, for: VolumeRenderingPreferences.mergeWithExistingROIs)

// The selector of the plug-ins, and a seed a plug-in puts in the window: the image shown.
do {
    let viewer = series()
    viewer.view.setIndex(6)
    ITKSegmentation3D(viewer.pixList(), viewer.volumePtr(), -1)!
        .regionGrowing3D(viewer, nil, -1, NSPoint(x: 4, y: 5), 0, [50], false, 0, false, 0, .tWL, 1, "Plug-in", false)
    expect(viewer.areas("Plug-in") == tissue, "the plug-ins' selector grew \(viewer.areas("Plug-in"))")

    let controller = panel(viewer, wholeVolume: true)
    viewer.view.setIndex(2)
    click(controller, viewer, x: 4, y: 5)
    controller.seed = NSPoint(x: 5, y: 5)
    viewer.view.setIndex(6)
    controller.compute(nil)
    expect(viewer.areas("Grown") == tissue, "a seed set by a plug-in grew \(viewer.areas("Grown"))")
}

// Another series in the window, or its images in another order: another click.
for replaced in [true, false] {
    let viewer = series(), controller = panel(viewer, wholeVolume: true)
    controller.startingPointPixelPosition = NSTextField(string: "")
    click(controller, viewer, x: 4, y: 5)
    if replaced { viewer.pixes = series().pixes } else { viewer.pixes = [NSMutableArray(array: viewer.pixes[0].reversed())] }
    expect(!crossIsDrawn(controller, viewer), "the cross of another series")
    HorosAlertPanel.messages = []
    controller.compute(nil)
    expect(HorosAlertPanel.messages == ["Select a starting point by clicking in the image."] && viewer.areas("Grown").allSatisfy { $0 == 0 },
           "a seed of another series: \(HorosAlertPanel.messages), \(viewer.areas("Grown"))")
    expect(controller.startingPoint() == .zero && controller.startingPointPixelPosition?.stringValue == "", "the seed is forgotten")
}

// Two time points: a structure around (4, 5) in each, of another size and value, and a second one at (11, 11) in both.
@MainActor func inFirst(_ i: Int, _ movie: Int) -> Bool {
    let x = i % 16, y = i / 16 % 16, z = i / 256
    return (3...6).contains(x) && (movie == 0 ? 3...6 : 3...9).contains(y) && z < 4
}
@MainActor func inSecond(_ i: Int) -> Bool { i % 16 >= 10 && i / 16 % 16 >= 10 }
@MainActor func beating() -> ViewerController {
    let viewer = ViewerController(movies: 2) { x, y, z, m in
        let i = (z * 16 + y) * 16 + x
        return inFirst(i, m) ? (m == 0 ? 100 : 300) : inSecond(i) ? 600 : 1
    }
    viewer.view.setIndex(2)
    return viewer
}
/// Time point `movie` of the results: the source's voxels where `holds`, -7 elsewhere.
@MainActor func expectResult(_ controller: ITKSegmentation3DController, _ source: ViewerController, movie: Int, _ what: String,
                             holds: (Int) -> Bool) {
    let result = controller.resultsViewer!.voxels(movie: movie), images = source.voxels(movie: movie)
    let wrong = result.indices.filter { result[$0] != (holds($0) ? images[$0] : -7) }
    expect(wrong.isEmpty, "\(what): \(wrong.count) voxels of time point \(movie) are not its own result")
}

// Propagated in 4D: each time point its own region.
preferences.set(true, for: VolumeRenderingPreferences.growingRegionPropagateIn4D)
do {
    let viewer = beating(), controller = panel(viewer, wholeVolume: true, newSeries: true)
    click(controller, viewer, x: 4, y: 5)
    controller.compute(nil)
    for movie in 0..<2 { expectResult(controller, viewer, movie: movie, "propagated") { inFirst($0, movie) } }
    expect(viewer.movie == 0 && controller.resultsViewer?.movie == 0, "the time points shown after a propagated computation")
}
preferences.set(false, for: VolumeRenderingPreferences.growingRegionPropagateIn4D)
do {
    // The second time point alone: the first stays the images copied.
    let viewer = beating()
    viewer.setMovieIndex(1)
    let controller = panel(viewer, wholeVolume: true, newSeries: true)
    click(controller, viewer, x: 4, y: 5)
    controller.compute(nil)
    let results = controller.resultsViewer!
    expectResult(controller, viewer, movie: 1, "one time point") { inFirst($0, 1) }
    expect(results.voxels(movie: 0) == viewer.voxels(movie: 0), "a time point that was not computed changed")
    expect(results.movie == 1, "the results do not show the time point computed")

    // The window of the results on another time point: the next result still goes to the one computed, with the first.
    results.setMovieIndex(0)
    click(controller, viewer, x: 11, y: 11)
    controller.compute(nil)
    expect(controller.resultsViewer === results, "the window of the results is used again")
    expectResult(controller, viewer, movie: 1, "computed again") { inFirst($0, 1) || inSecond($0) }
    expect(results.voxels(movie: 0) == viewer.voxels(movie: 0), "a result went to the time point the window showed")

    // The other time point, later: its own outside value and region.
    viewer.setMovieIndex(0)
    click(controller, viewer, x: 4, y: 5)
    controller.compute(nil)
    expectResult(controller, viewer, movie: 0, "the other time point") { inFirst($0, 0) }
    expectResult(controller, viewer, movie: 1, "after the other time point") { inFirst($0, 1) || inSecond($0) }

    // One image of a time point.
    controller.growingMode?.selectCell(withTag: 0)
    viewer.view.setIndex(1)
    click(controller, viewer, x: 11, y: 11)
    controller.compute(nil)
    expectResult(controller, viewer, movie: 0, "one image") { inFirst($0, 0) || (inSecond($0) && $0 / 256 == 1) }

    // The window of the results lost a slice, or a time point: another window.
    for cut in [{ results.pixes[1].removeLastObject() }, { controller.resultsViewer!.pixes.removeLast() }] {
        let before = controller.resultsViewer
        cut()
        controller.compute(nil)
        expect(controller.resultsViewer !== before, "a window without the series' slices was written to")
        expectResult(controller, viewer, movie: 0, "in another window") { inSecond($0) && $0 / 256 == 1 }
    }
}
// A series of one time point.
do {
    let viewer = series(), controller = panel(viewer, wholeVolume: true, newSeries: true)
    click(controller, viewer, x: 4, y: 5)
    controller.compute(nil)
    expectResult(controller, viewer, movie: 0, "one time point in all") { viewer.voxels(movie: 0)[$0] == 100 }
}
// Polygons over the whole series: each made for its own image, wherever the viewer is.
for tilted in [true, false] {
    let viewer = series(), images = viewer.pixes[0].map { $0 as! DCMPix }
    if tilted {
        for (i, image) in images.enumerated() { image.origin = NSPoint(x: -40, y: -120 + 1.5 * Double(i)) }
        images[1].pixelSpacingX = 0.75
    }
    ITKSegmentation3D(viewer.pixList(), viewer.volumePtr(), -1)!
        .regionGrowing3D(viewer, nil, -1, NSPoint(x: 4, y: 5), 0, [50], false, 0, false, 0, .tCPolygon, 1, "Polygon", false)
    let made = viewer.rois[0].map { ($0 as! NSMutableArray).map { $0 as! ROI } }
    expect(made.map(\.count) == [1, 1, 1, 1, 0, 0, 0, 0], "the polygons are \(made.map(\.count))")
    for (i, image) in images.prefix(4).enumerated() {
        let roi = made[i][0]
        expect(roi.name == "Polygon" && (roi.points as! [MyPoint]).map(\.point) == [NSPoint(x: 3, y: 3), NSPoint(x: 7, y: 3), NSPoint(x: 7, y: 7), NSPoint(x: 3, y: 7)],
               "the polygon of image \(i) is not around the region")
        expect(roi.pix === image && roi.imageOrigin == image.origin && roi.pixelSpacingX == image.pixelSpacingX && roi.pixelSpacingY == image.pixelSpacingY,
               "tilted \(tilted): the polygon of image \(i) has the origin \(roi.imageOrigin) and the pixel size \(roi.pixelSpacingX), not those of its image")
    }
}
// Brushes over the whole series, whose images are shown one after the other, and in one image that is not the one shown.
for (tilted, slice) in [(true, -1), (false, -1), (true, 3)] {
    let viewer = series(), images = viewer.pixes[0].map { $0 as! DCMPix }
    if tilted {
        for (i, image) in images.enumerated() { image.origin = NSPoint(x: -40, y: -120 + 1.5 * Double(i)) }
        images[1].pixelSpacingX = 0.75
        images[3].pixelSpacingY = 0.5
    }
    ITKSegmentation3D(viewer.pixList(), viewer.volumePtr(), slice)!
        .regionGrowing3D(viewer, nil, slice, NSPoint(x: 4, y: 5), 0, [50], false, 0, false, 0, .tWL, 1, "Brush", false)
    let made = viewer.rois[0].map { ($0 as! NSMutableArray).map { $0 as! ROI } }
    expect(made.map(\.count) == (slice == -1 ? [1, 1, 1, 1, 0, 0, 0, 0] : [0, 0, 0, 1, 0, 0, 0, 0]), "the brushes are \(made.map(\.count))")
    for (image, rois) in zip(images, made) {
        for roi in rois {
            expect(roi.pix === image && roi.imageOrigin == image.origin && roi.pixelSpacingX == image.pixelSpacingX && roi.pixelSpacingY == image.pixelSpacingY,
                   "tilted \(tilted), slice \(slice): a brush of \(image.origin) has the origin \(roi.imageOrigin) and the pixel size \(roi.pixelSpacingX) x \(roi.pixelSpacingY), not those of its image")
        }
    }
}
print("PASS: the whole volume grows from the image clicked, one image and the plug-ins' selector from the image shown, "
      + "a series that changed asks for another click, each result of a new series is in its own time point, and each polygon and brush is made for its image")
'''

with tempfile.TemporaryDirectory(prefix='horos-region-growing-') as folder:
    work = Path(folder)
    brush = (root / 'Horos/Sources/ROI+Brush.swift').read_text(encoding='utf-8')
    start = brush.index('    final func takePixels(')
    taken = brush[start:brush.index('\n    }\n', start) + len('\n    }\n')]
    brushes = (root / 'Horos/Sources/ViewerBrushROIs.swift').read_text(encoding='utf-8')
    merging = ''.join(brushes[start:brushes.index('\n    }\n', start) + len('\n    }\n')] for start in (
        brushes.index('    static func ' + name) for name in ('merge(', 'mergeUnlocked(', 'mergeSelected(', 'tellNotMerged(')))
    (work / 'Standins.swift').write_text(STANDINS + 'extension ROI {\n' + taken + '}\n@MainActor enum ViewerBrushROIs {\n' + merging + '}\n')
    (work / 'main.swift').write_text(harness_defaults.DOMAINS + DRIVER)
    modules = isix_modules.module_flags('IsiXROI', work / 'modules') + isix_modules.module_flags('IsiXSegmentation', work / 'modules') + isix_modules.module_flags('IsiXPreferences', work / 'modules')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-module-name', 'Harness', *modules,
                            *[str(root / 'Horos/Sources' / name) for name in SOURCES], str(work / 'Standins.swift'), str(work / 'main.swift'),
                            '-o', str(work / 'test')], capture_output=True, text=True)
    if built.returncode:
        raise SystemExit('FAIL: the probe did not build:\n' + '\n'.join(line for line in built.stderr.splitlines() if 'error:' in line)[-5000:])
    result = subprocess.run([str(work / 'test')], capture_output=True, text=True, timeout=120)
    print(result.stdout, end='')
    if result.returncode:
        raise SystemExit(result.stderr[-3000:])
