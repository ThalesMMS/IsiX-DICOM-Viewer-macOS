"""The controllers and the views of the orthogonal MPR and of its PET-CT window, driven without the app.

`run(main, revision)` compiles the application's own OrthogonalMPRController,
OrthogonalMPRPETCTController, OrthogonalReslice and ReconstructionPlaneROIs, the
members of OrthogonalMPRView, OrthogonalMPRViewer and OrthogonalMPRPETCTViewer
named below and the rules of IsiXImaging they use, over stand-ins of DCMView,
DCMPix, ROI and the 2D viewer, with the Swift statements `main`, and runs it.
Answers what the program printed: a line for each failed check.

The stand-in of DCMView does what the application's does with the lists, the
index, the window and the pan it is given, in that order; that of the 2D viewer
counts the windows it is given and keeps the last one with the series, which a
view reset reads.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
SOURCES = root / 'Horos/Sources'
RULES = ('ViewerReconstruction/PlaneMeasurementShelf', 'ViewerReconstruction/OrthogonalCrossing', 'ViewerReconstruction/OrthogonalThickSlab', 'ViewerReconstruction/SlabThicknessText',
         'ViewerReconstruction/ThickSlabSliderScale', 'ViewerPipeline/StackFusionScale', 'ViewGeometry/ThickSlabSpan', 'ViewGeometry/PlaneGeometry', 'Geometry/ImagePlaneCoordinates',
         'ViewerFusion/CommonSliceRange')
VIEW_TRANSFORM = 'ViewGeometry/ViewTransform+Viewport'  # the rule of a slab's thickness and location alone
ROI_RULES = ('ROIUndoQueuePolicy', 'ROIWindowUndo')

# Each file keeps helpers of its own, private, under the same names.
# The members taken from the classes that are not compiled whole.
VIEW = ('private var _crossPositionX: Float', 'private var _crossPositionY: Float', 'private var _controller: OrthogonalMPRController?',
        'private var thickSlabX: Int', 'private var thickSlabY: Int', 'private var _displayResliceAxes: Int', 'private var savedScaleValue: Float',
        'var slabRows: ClosedRange<Int>?', 'private let planeROIs', 'let planeROIs', 'var drawnROIs', 'func planeROIState(', 'func putBack(',
        'private var shownPlane', 'private var mirroredROIs', 'private var ownROILists',
        '@objc(setPixList:::)', '@objc(setPixList::)', '@objc(pixList)', '@objc(setCurRoiList:)', 'func showROIs(', 'func deletePlaneROIs(',
        '@objc(setController:)', 'override dynamic func controller()', '@objc(setCrossPosition::)', '@objc(setCrossPosition::withNotification:)',
        '@objc(setCrossPositionX:)', '@objc(setCrossPositionY:)', 'override dynamic func setCLUT(', 'override dynamic func setWLWW(',
        '@objc(adjustWLWW::)', 'override dynamic func getWLWW(', 'override var scaleValue: Float', '@objc(adjustScaleValue:)',
        '@objc(crossPositionX)', '@objc(crossPositionY)', 'override dynamic func blendingPropagate()', '@objc(setThickSlabXY::)',
        'override dynamic func setIndexWithReset(', '@objc(roiRemovedFromArray:)',
        '@objc(toggleDisplayResliceAxes)', '@objc(displayResliceAxes:)', '@objc(saveScaleValue)', '@objc(restoreScaleValue)',
        'private var _curWLWWMenu', 'private var _curCLUTMenu', 'private var _curOpacityMenu', 'dynamic func setCurWLWWMenu(', 'dynamic func setCurCLUTMenu(',
        'dynamic func setCurOpacityMenu(', '@objc(addROI:)', 'private func pointOnOriginalView(', 'override dynamic func roiChange(')
VIEW_HELPERS = ('private func objIsEqualTo(', 'private func cLong(_ x: Double)', 'private func cLong(_ x: Float)', 'private func sendSetArrayPix(', 'private func sendSetPixels(')
MPR_VIEWER = ('let volumeEdits', '@objc(curMovieIndex)', '@objc(setMovieIndex:)', 'override dynamic func add(toUndoQueue', '@IBAction public override dynamic func undo(',
              '@IBAction public override dynamic func redo(', '@IBAction @objc(roiDeleteAll:)')
PETCT_VIEWER = ('let volumeEdits', 'private var keyOrthogonalView', '@IBAction public override dynamic func showWindow(', '@objc(curMovieIndex)', 'override dynamic func viewer()', 'private var fistCTSlice', '@objc(initPixList:)', '@objc(setWLWW:::)', 'func showInFusedRow(', '@objc(blendingPropagateOriginal:)',
                '@objc(blendingPropagateX:)', '@objc(blendingPropagateY:)', 'private func resliceFromView(', '@objc(resliceFromOriginal:::)',
                '@objc(resliceFromX:::)', '@objc(resliceFromY:::)', '@IBAction @objc(resetImage:)', '@objc(setMovieIndex:)', 'private func viewOf(',
                'private func pixDCM(', 'private var viewerOfKeyROIs', 'private var roiUndoOfKeyRow', 'override dynamic func add(toUndoQueue', '@IBAction public override dynamic func undo(',
                '@IBAction public override dynamic func redo(', 'private func stepROIs(')
NAMES = ('static func rois(', 'static func namesInUse(', 'private static func roisHeld(')
PETCT_HELPERS = ('private func objIsEqual(', 'private func arrayWithObjects(', 'private func cAbs(')


def source(path, revision=None):
    if revision:
        shown = subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path.relative_to(root)}'], capture_output=True)
        return shown.stdout.decode('utf-8', 'replace') if shown.returncode == 0 else ''
    return path.read_text(encoding='utf-8', errors='replace')


def member(text, start):
    """The declaration that starts at `start`, attributes included, or '' where the source has none."""
    at = re.search(r'^[ ]*(?:public )?' + re.escape(start), text, re.M)
    if not at:
        return ''
    begin, index, depth = at.start(), at.end(), 0
    if start.startswith('@objc('):
        index = re.compile(r'\b(?:func|var|init)\b').search(text, index).end()
    stored = re.search(r'\b(?:var|let)\b', start) and '{' not in text[index:text.index('\n', index)]
    if stored:
        return text[begin:text.index('\n', index)] + '\n'
    while True:
        character = text[index]
        depth += {'{': 1, '}': -1}.get(character, 0)
        index += 1
        if character == '}' and depth == 0:
            return text[begin:index] + '\n'


def members(name, starts, revision):
    text = source(SOURCES / f'{name}.swift', revision)
    return '\n'.join(member(text, start) for start in starts)


def source_of_export(name, revision):
    """The statements of the export that give the exporter its source file."""
    text = source(SOURCES / f'{name}.swift', revision)
    return '\n'.join(re.findall(r'^ *(?:let curController = |exportDCM\?\.setSourceFile\().*$', text, re.M))


def observers(name, revision):
    """The statements with which the window asks to be told of the edits of its volume."""
    return '\n'.join(re.findall(r'^.*selector: #selector\(volumeDataChanged\(_:\)\).*$', source(SOURCES / f'{name}.swift', revision), re.M))


def plain(text):
    """Everything is one module here: no imports, and nothing public."""
    text = re.sub(r'(?m)^import IsiX\w+\n', '', text)
    return re.sub(r'\bpublic (?=[a-z@])', '', re.sub(r'\bprivate\(set\) ', '', text))


STANDINS = r'''
import Cocoa

// MARK: - The application around the window

@objc enum ToolMode: Int16 { case tWL = 0, tMesure = 5, tCross = 8, tOval = 9, tAngle = 12, tROI = 6, tText = 13, tArrow = 14, tDynAngle = 21, tAxis = 22,
                             tTAGT = 29, tCPolygon = 11, tOPolygon = 10, tPencil = 15, t2DPoint = 19, tPlain = 20, tLayerROI = 24 }
let eSagittalPos: Int32 = 0, eSagittalNeg: Int32 = 1, eCoronalPos: Int32 = 2, eCoronalNeg: Int32 = 3, eAxialPos: Int32 = 4, eAxialNeg: Int32 = 5
let ROI_sleep: Int = 0, ROI_selected: Int = 2
extension NSNotification.Name {
    static let OsirixChangeWLWW = NSNotification.Name("OsirixChangeWLWW"), OsirixROIRemovedFromArray = NSNotification.Name("OsirixROIRemovedFromArray")
    static let OsirixRemoveROI = NSNotification.Name("OsirixRemoveROI"), OsirixUpdateVolumeData = NSNotification.Name("updateVolumeData")
}
protocol PreferenceStore {}
struct NoPreferences: PreferenceStore {}
struct PreferencesSource { static let process = PreferencesSource(); let preferences: any PreferenceStore = NoPreferences() }
enum ImagePresetPreferences { case opacityTables, colourTables }
struct Table { var red: [Int] = [], green: [Int] = [], blue: [Int] = [] }
enum ReconstructionPreferences {
    static func preset(_ name: String?, of kind: ImagePresetPreferences, in store: any PreferenceStore) -> Table? { nil }
    static func levels(_ values: [Int]) -> [UInt8] { [UInt8](repeating: 0, count: 256) }
    static func pointTexts(_ table: Table) -> [String] { [] }
}
enum OpacityTransferView { static func tableWith4096Entries(_ points: NSArray) -> NSData { NSData() } }
enum AnyLanguage { static func says(_ text: String?, _ english: String) -> Bool { text == english } }
@MainActor final class IsiXPluginHost {
    final class MPR { var changes = 0; func changed(_ controller: NSWindowController?) { changes += 1 } }
    static let shared = IsiXPluginHost()
    let mpr = MPR()
}
@MainActor final class PatientCrosshairController {
    static let shared = PatientCrosshairController()
    func clear(owner: AnyObject) {}
}
enum SettingsPropagation {
    static func pan(_ origin: CGPoint, delta: CGPoint, scale: Float) -> CGPoint {
        CGPoint(x: origin.x + delta.x * CGFloat(scale), y: origin.y - delta.y * CGFloat(scale))
    }
}
/// One line of a brush of the original image, on a row of the reformatted one.
func HorosCopyMPRBrushLine(_ destination: UnsafeMutablePointer<UInt8>!, _ width: Int32, _ height: Int32, _ row: Int, _ source: UnsafeMutablePointer<UInt8>!,
                           _ w: Int32, _ h: Int32, _ left: Int32, _ top: Int32, _ index: Int, _ column: Bool) {
    guard row >= 0, row < Int(height) else { return }
    for i in 0..<Int(column ? h : w) {
        let x = Int(column ? top : left) + i
        let value = column ? source[i * Int(w) + index - Int(left)] : source[(index - Int(top)) * Int(w) + i]
        if x >= 0 && x < Int(width) { destination[row * Int(width) + x] = value }
    }
}

// MARK: - Images

final class DCMPix: NSObject, NSCopying {
    var fImage: UnsafeMutablePointer<Float>!
    @objc var pwidth = 0, pheight = 0, isRGB = false
    var bytes: UnsafeMutablePointer<Float>?
    var pixelSpacingX = 1.0, pixelSpacingY = 1.0, pixelRatio = 1.0, sliceInterval = 0.0, sliceLocation = 0.0, sliceThickness = 1.0
    var originX = 0.0, originY = 0.0, originZ = 0.0, cosines: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    var wl: Float = 0, ww: Float = 0, savedWL: Float = 0, savedWW: Float = 0
    var stack: Int16 = 0, stackMode: Int16 = 0, stackDirection: Int16 = 0, pixPos = 0, seriesList: NSArray?

    var frameofReferenceUID: String?, modalityString: String?, displayInverted = false, anatomicalOrientation: Any?
    var tot = 0, frameNo = 0, id = 0
    unowned(unsafe) var array: NSArray?

    override init() {}
    init!(data: UnsafeMutableRawPointer?, _ bits: Int16, _ width: Int, _ height: Int, _ sx: Float, _ sy: Float, _ ox: Float, _ oy: Float, _ oz: Float, _ volume: Bool) {
        super.init()
        pwidth = width; pheight = height
        bytes = .allocate(capacity: width * height)
        fImage = bytes
    }
    deinit { bytes?.deallocate() }
    func copy(with zone: NSZone?) -> Any {
        let c = DCMPix()
        c.fImage = fImage; c.pwidth = pwidth; c.pheight = pheight
        c.pixelSpacingX = pixelSpacingX; c.pixelSpacingY = pixelSpacingY; c.pixelRatio = pixelRatio
        c.sliceInterval = sliceInterval; c.sliceLocation = sliceLocation; c.sliceThickness = sliceThickness
        c.originX = originX; c.originY = originY; c.originZ = originZ; c.cosines = cosines
        c.wl = wl; c.ww = ww; c.savedWL = savedWL; c.savedWW = savedWW
        return c
    }
    @objc(setTransferFunction:) func takeTransferFunction(_ table: NSData?) { transferFunctionTaken = table }
    var transferFunctionTaken: NSData?
    var hasEditedPixels = false
    func pixelsWereEdited() { hasEditedPixels = true }
    @objc(setArrayPix::) func setArrayPix(_ array: NSArray?, _ i: Int) { self.array = array }
    func setFusion(_ mode: Int16, _ stacks: Int16, _ direction: Int16) {
        if stacks >= 0 { stack = stacks }
        if mode >= 0 { stackMode = mode }
    }
    func changeWLWW(_ level: Float, _ width: Float) { wl = level; ww = width }
    func copySUVfrom(_ pix: DCMPix!) {}
    func takeAnnotations(from source: DCMPix?, placed: Bool) {}
    static func orientationOfVolume(_ list: NSMutableArray?, first: DCMPix) -> Any? { nil }
    func orientationDouble(_ o: UnsafeMutablePointer<Double>!) { for i in 0..<9 { o[i] = cosines[i] } }
    func orientation(_ o: UnsafeMutablePointer<Float>!) { for i in 0..<9 { o[i] = Float(cosines[i]) } }
    func setOrientation(_ o: UnsafeMutablePointer<Float>!) {
        for i in 0..<6 { cosines[i] = Double(o[i]) }
        for i in 0..<3 { cosines[6 + i] = cosines[(i + 1) % 3] * cosines[3 + (i + 2) % 3] - cosines[(i + 2) % 3] * cosines[3 + (i + 1) % 3] }
    }
    func setOrigin(_ o: UnsafeMutablePointer<Float>!) { originX = Double(o[0]); originY = Double(o[1]); originZ = Double(o[2]) }
    func computeSliceLocation() { sliceLocation = originX * cosines[6] + originY * cosines[7] + originZ * cosines[8] }
    func convertX(_ x: Float, pixY y: Float, toDICOMCoords p: UnsafeMutablePointer<Float>!, pixelCenter: Bool) {
        let made = cosines.withUnsafeBufferPointer {
            ImagePlaneCoordinates.patientPoint(x: x, y: y, pixelCenter: pixelCenter, originX: originX, originY: originY, originZ: originZ,
                                               orientation: $0.baseAddress!, spacingX: pixelSpacingX, spacingY: pixelSpacingY)
        }
        for i in 0..<3 { p[i] = made[i] }
    }
    func convertDICOMCoords(_ p: UnsafeMutablePointer<Float>!, toSliceCoords s: UnsafeMutablePointer<Float>!, pixelCenter: Bool) {}
    func at(_ x: Int, _ y: Int) -> Float { fImage[y * pwidth + x] }
    static func originCorrected(accordingToOrientation pix: DCMPix!) -> NSPoint {
        pix.cosines.withUnsafeBufferPointer {
            ImagePlaneCoordinates.correctedOrigin(originX: pix.originX, originY: pix.originY, originZ: pix.originZ, orientation: $0.baseAddress!)
        }
    }
    static func originDeltaBetween(_ a: DCMPix!, and b: DCMPix!) -> NSPoint {
        guard let a, let b else { return .zero }
        return a.cosines.withUnsafeBufferPointer { oa in
            b.cosines.withUnsafeBufferPointer { ob in
                func plane(_ p: DCMPix, _ o: UnsafePointer<Double>) -> ImagePlaneCoordinates.Plane {
                    .init(originX: p.originX, originY: p.originY, originZ: p.originZ, spacingX: p.pixelSpacingX, spacingY: p.pixelSpacingY,
                          width: p.pwidth, height: p.pheight, orientation: o)
                }
                return ImagePlaneCoordinates.originDelta(destination: plane(a, oa.baseAddress!), sender: plane(b, ob.baseAddress!), senderRatio: b.pixelRatio)
            }
        }
    }
}

final class MyPoint: NSObject {
    var point: NSPoint
    init(_ x: Double, _ y: Double) { point = NSPoint(x: x, y: y) }
    var x: Float { Float(point.x) }
    var y: Float { Float(point.y) }
}

struct RGB { var red: UInt16 = 0 }
final class ROI: NSObject {
    var type: ToolMode, points: NSMutableArray! = NSMutableArray(), roImode = 0, locked = false, hidden = false, isSpline = false
    var rect = NSRect.zero { didSet { if type == .t2DPoint { points = [MyPoint(rect.origin.x, rect.origin.y)] } } }
    var pixelSpacingX: Double, pixelSpacingY: Double, imageOrigin: NSPoint, pix: DCMPix!, recomputed = 0
    var name: String! = "", parent: ROI?, thickness: Float = 1, rgbcolor = RGB(), opacity: Float = 1
    weak var curView: DCMView?
    var textureBuffer: UnsafeMutablePointer<UInt8>!, textureWidth: Int32 = 0, textureHeight: Int32 = 0
    var textureUpLeftCornerX: Int32 = 0, textureUpLeftCornerY: Int32 = 0
    init(type: ToolMode, _ sx: Float, _ sy: Float, _ origin: NSPoint) {
        self.type = type; pixelSpacingX = Double(sx); pixelSpacingY = Double(sy); imageOrigin = origin
    }
    deinit { free(textureBuffer) }
    func setTexture(_ t: UnsafeMutablePointer<UInt8>!, width: Int32, height: Int32) { textureBuffer = t; textureWidth = width; textureHeight = height }
    func reduceTextureIfPossible() {}
    // What an undo step keeps of it.
    var persistentID: UUID?, isUnlistedCopy = false
    func undoCopy() -> ROI? {
        let copy = ROI(type: type, Float(pixelSpacingX), Float(pixelSpacingY), imageOrigin)
        for case let p as MyPoint in points { copy.points.add(MyPoint(p.point.x, p.point.y)) }
        (copy.name, copy.locked, copy.pixelSpacingX, copy.pixelSpacingY) = (name, locked, pixelSpacingX, pixelSpacingY)
        return copy
    }
    var editSignature: Int {
        var hasher = Hasher()
        hasher.combine(type.rawValue); hasher.combine(name); hasher.combine(locked)
        for case let p as MyPoint in points { hasher.combine(p.point.x); hasher.combine(p.point.y) }
        return hasher.finalize()
    }
    static func releasingAnnounced(_ body: () -> Void) { body() }
    func valid() -> Bool { true }
    func recompute() { recomputed += 1 }
    func moveImageOrigin(by offset: NSPoint) { imageOrigin.x += offset.x; imageOrigin.y += offset.y }
    func setOriginAndSpacing(_ x: Float, _ y: Float, _ origin: NSPoint, _ notify: Bool, _ check: Bool) {
        for case let p as MyPoint in points {
            p.point = NSPoint(x: (p.point.x * pixelSpacingX + imageOrigin.x - origin.x) / Double(x), y: (p.point.y * pixelSpacingY + imageOrigin.y - origin.y) / Double(y))
        }
        pixelSpacingX = Double(x); pixelSpacingY = Double(y); imageOrigin = origin
    }
}

// MARK: - The view

struct Window { var level: Float = 0, width: Float = 0 }
/// The file of an image: its path is its time and its slice.
final class File: NSObject {
    let viewer: ViewerController
    @objc let completePath: String
    init(_ viewer: ViewerController, _ time: Int, _ slice: Int) { self.viewer = viewer; completePath = "\(time)/\(slice)" }
}
/// What an exported image takes the attributes it does not write itself from.
final class Exporter { var source: String?; func setSourceFile(_ path: String?) { source = path } }

class DCMView: NSView {
    var horos_dcmPixList: NSMutableArray!, horos_dcmFilesList: NSArray!, horos_dcmRoiList: NSMutableArray!, horos_curRoiList: NSMutableArray!
    var horos_curROI: ROI!, horos_drawingROI = false, horos_blending: DCMView?, horos_blendingFactor: Float = 0, horos_flippedData = false
    var horos_scaleValue: Float = 1, horos_curImage: Int32 = -1, windowLevelState = Window(), currentTool = ToolMode.tWL
    /// Asked of the sender of a flip by message.
    @objc dynamic var xFlipped = false, yFlipped = false
    var curDCM: DCMPix!, rotation: Float = 0, blendingMode = 0, stored = NSPoint.zero, redrawn = 0
    var origin: NSPoint {
        get { stored }
        set { if horos_curImage >= 0 && curDCM != nil { stored = NSPoint(x: CGFloat(Float(newValue.x)), y: CGFloat(Float(newValue.y))) } }
    }
    override var needsDisplay: Bool { get { super.needsDisplay } set { redrawn += 1; super.needsDisplay = newValue } }
    override init(frame: NSRect) { super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    var scaleValue: Float { get { horos_scaleValue } set { horos_scaleValue = newValue } }
    var pixelSpacing: Double { curDCM?.pixelSpacingX ?? 0 }
    var pixelSpacingX: Double { curDCM?.pixelSpacingX ?? 0 }
    var pixelSpacingY: Double { curDCM?.pixelSpacingY ?? 0 }
    var dcmPixList: NSMutableArray! { horos_dcmPixList }
    var curImage: Int { Int(horos_curImage) }
    var curWL: Float { windowLevelState.level }
    var curWW: Float { windowLevelState.width }
    var flippedData: Bool { horos_flippedData }
    var blending: DCMView! { get { horos_blending } set { horos_blending = newValue } }
    var blendingFactor: Float { horos_blendingFactor }
    var curRoiList: NSMutableArray! { horos_curRoiList }
    var dcmRoiList: NSMutableArray! { horos_dcmRoiList }
    func roiSet(_ roi: ROI!) { roi?.curView = self }
    func loadTextures() {}
    func horosPlanarForgetSlab() { slabsForgotten += 1 }
    var slabsForgotten = 0
    func setBlendingFactor(_ f: Float) { horos_blendingFactor = f }
    func setScaleValueCentered(_ x: Float) {
        guard x != horos_scaleValue else { return }
        if horos_scaleValue != 0 { origin = NSPoint(x: stored.x * CGFloat(x / horos_scaleValue), y: stored.y * CGFloat(x / horos_scaleValue)) }
        horos_scaleValue = x
    }
    @objc dynamic func controller() -> OrthogonalMPRController! { nil }
    @objc(setCLUT:::) dynamic func setCLUT(_ r: UnsafeMutablePointer<UInt8>!, _ g: UnsafeMutablePointer<UInt8>!, _ b: UnsafeMutablePointer<UInt8>!) {}
    @objc(getWLWW::) dynamic func getWLWW(_ wl: UnsafeMutablePointer<Float>!, _ ww: UnsafeMutablePointer<Float>!) {}
    @objc(setWLWW::) dynamic func setWLWW(_ wl: Float, _ ww: Float) {}
    @objc dynamic func blendingPropagate() {}
    override var acceptsFirstResponder: Bool { true }
    @objc(roiChange:) dynamic func roiChange(_ note: Notification!) {}
    @objc dynamic func updateImage() {
        var wl: Float = 0, ww: Float = 0
        getWLWW(&wl, &ww)
        if ww != 0 { setWLWW(wl, ww) }
    }
    @objc dynamic func scaleToFit() { scaleValue = 1; stored = .zero }
    @objc(setPixels:files:rois:firstImage:level:reset:)
    dynamic func setPixels(_ pixels: NSMutableArray!, files: NSArray!, rois: NSMutableArray!, firstImage: Int, level: CChar, reset: Bool) {
        curDCM = nil
        horos_dcmPixList = pixels
        horos_dcmFilesList = files
        horos_flippedData = false
        horos_dcmRoiList = rois
        if reset { setIndexWithReset(firstImage, true) }
        needsDisplay = true
    }
    private func show(_ index: Int) -> Bool {
        guard let list = horos_dcmPixList, list.count > 0, index >= 0 else { curDCM = nil; horos_curImage = -1; return false }
        horos_curImage = Int32(min(index, list.count - 1))
        curDCM = list.object(at: Int(horos_curImage)) as? DCMPix
        horos_curRoiList = Int(horos_curImage) < (horos_dcmRoiList?.count ?? 0) ? horos_dcmRoiList.object(at: Int(horos_curImage)) as? NSMutableArray : NSMutableArray()
        for case let r as ROI in horos_curRoiList { r.curView = self; r.recompute() }
        if let current = horos_curROI, horos_curRoiList.indexOfObjectIdentical(to: current) == NSNotFound { horos_curROI = nil }
        return true
    }
    /// Shows the image in the window the view has.
    @objc(setIndex:) dynamic func setIndex(_ index: Int) {
        if show(index), windowLevelState.width != curDCM.ww || windowLevelState.level != curDCM.wl {
            curDCM.changeWLWW(windowLevelState.level, windowLevelState.width)
        }
        needsDisplay = true
    }
    /// Shows the image as the series was last shown: in the window the 2D viewer left with it.
    @objc(setIndexWithReset::) dynamic func setIndexWithReset(_ index: Int, _ sizeToFit: Bool) {
        guard show(index) else { return }
        windowLevelState = Window(level: curDCM.wl, width: curDCM.ww)
        stored = .zero
        horos_scaleValue = 1
        // The turn and the flips saved with the series: none.
        (rotation, xFlipped, yFlipped) = (0, false, false)
        if let kept = (horos_dcmFilesList?.firstObject as? File)?.viewer.window {
            windowLevelState = kept
            setWLWW(kept.level, kept.width)
        }
        if sizeToFit { scaleToFit() }
    }
    func setFusion(_ mode: Int16, _ stacks: Int16) {
        for case let pix as DCMPix in horos_dcmPixList ?? [] { pix.setFusion(mode, stacks, 0) }
    }
}

// Where the slab a view shows lies, for the exports of its picture.
enum ViewTransform {
@@THICK_SLAB@@
}
enum ViewerThickSlab { static func fusedThickness(in view: DCMView) -> Float? { nil } }
private func objcObject<T: AnyObject>(_ object: Any, _ type: T.Type) -> T { object as! T }
func horosPlaneOrigin(_ pix: DCMPix) -> SIMD3<Float> { SIMD3(Float(pix.originX), Float(pix.originY), Float(pix.originZ)) }
@@SYNCED_SLAB@@
extension DCMView {
@@SLAB_THICKNESS@@
}

class OrthogonalMPRView: DCMView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(self, selector: NSSelectorFromString("roiRemovedFromArray:"), name: .OsirixROIRemovedFromArray, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
@@VIEW@@
}
final class OrthogonalMPRPETCTView: OrthogonalMPRView {
    func superSetBlendingFactor(_ f: Float) { super.setBlendingFactor(f) }
    override func setBlendingFactor(_ f: Float) { controller()?.setBlendingFactor(f) }
}

// MARK: - The windows

/// The 2D viewer of a series: its images by time, the window it was last given and how many times it was.
final class ViewerController: NSObject {
    var times: [NSMutableArray], rois: [NSMutableArray], window: Window?, windowsGiven = 0
    init(_ times: [[DCMPix]]) {
        self.times = times.map { NSMutableArray(array: $0) }
        rois = times.map { NSMutableArray(array: $0.map { _ in NSMutableArray() }) }
        window = Window(level: times[0][0].wl, width: times[0][0].ww)
    }
    lazy var view: DCMView = { let v = DCMView(frame: .zero); v.horos_dcmRoiList = rois[0]; return v }()
    func imageView() -> DCMView! { view }
    /// The viewer fused over this one.
    var fused: ViewerController?
    func blending() -> ViewerController? { fused }
    var orientation = eAxialPos
    func orientationVector() -> Int32 { orientation }
    func pixList() -> NSMutableArray! { times[0] }
    // A time is wrapped into those there are: a series of one time answers with it for any.
    func pixList(_ i: Int) -> NSMutableArray! { times[i % times.count] }
    func fileList() -> NSMutableArray! { fileList(0) }
    func fileList(_ i: Int) -> NSMutableArray! { NSMutableArray(array: (0..<pixList(i).count).map { File(self, i % times.count, $0) }) }
    func roiList(_ i: Int) -> NSMutableArray! { rois[i % rois.count] }
    func setWL(_ wl: Float, ww: Float) { windowsGiven += 1; window = Window(level: wl, width: ww) }
    func setCurWLWWMenu(_ name: String!) {}
    /// What the undo was asked, and the ROIs of each time and slice before each edit: put back in the lists themselves.
    var undoAsked: [String] = [], undone: [Step] = [], redone: [Step] = [], isEditing = false
    struct Step { let lists: [[[Any]]], recorded = ProcessInfo.processInfo.systemUptime }
    var listed: [[[Any]]] {
        get { rois.map { $0.map { Array($0 as! NSMutableArray) } } }
        set { for (lists, kept) in zip(rois, newValue) { for (list, rois) in zip(lists, kept) { (list as! NSMutableArray).setArray(rois) } } }
    }
    func add(toUndoQueue what: String!) { undoAsked.append("add \(what!)"); undone.append(Step(lists: listed)) }
    func undo(_ sender: Any!) { undoAsked.append("undo"); if let state = undone.popLast() { redone.append(Step(lists: listed)); listed = state.lists } }
    func roiDeleteAll(_ sender: Any!) {
        add(toUndoQueue: "roi")
        for lists in rois { for case let list as NSMutableArray in lists { for case let roi as ROI in Array(list) where !roi.locked { list.remove(roi) } } }
    }
    func redo(_ sender: Any!) { undoAsked.append("redo"); if let state = redone.popLast() { undone.append(Step(lists: listed)); listed = state.lists } }
    /// Which ROIs are where.
    static func places(_ lists: [[[Any]]]) -> [[[ObjectIdentifier]]] { lists.map { $0.map { $0.map { ObjectIdentifier($0 as AnyObject) } } } }
}
/// The queue of the 2D viewer, over the steps above.
@MainActor enum ViewerUndoQueue {
    enum Direction { case undo, redo }
    static func policy(in preferences: any PreferenceStore) -> ROIUndoQueuePolicy { ROIUndoQueuePolicy(size: 20, recordsROIs: true) }
    static func gestureBegan(in viewer: ViewerController, drawing roi: ROI?) {
        gestureEnded(in: viewer, drawing: roi)
        viewer.add(toUndoQueue: "roi")
        viewer.isEditing = true
    }
    static func gestureEnded(in viewer: ViewerController, drawing roi: ROI?) {
        guard viewer.isEditing, let step = viewer.undone.last else { return }
        viewer.isEditing = false
        if ViewerController.places(step.lists) == ViewerController.places(viewer.listed) { viewer.undone.removeLast() }
    }
    static func lastRecorded(_ direction: Direction, in viewer: ViewerController) -> TimeInterval? {
        (direction == .undo ? viewer.undone : viewer.redone).last?.recorded
    }
}
@MainActor enum ViewerROIEdits {
    static func post(_ name: NSNotification.Name, _ roi: Any?) { NotificationCenter.default.post(name: name, object: roi) }
}
@MainActor enum NSSound {
    static var beeps = 0
    static func beep() { beeps += 1 }
}
/// The base of the windows, whose undo does nothing.
class OSIWindowController: NSWindowController {
    var horos_windowWillClose = false
    @objc dynamic func viewer() -> ViewerController! { nil }
    @objc(addToUndoQueue:) dynamic func add(toUndoQueue what: String!) {}
    @objc(undo:) dynamic func undo(_ sender: Any!) {}
    @objc(redo:) dynamic func redo(_ sender: Any!) {}
}

@MainActor func threeViews<V: OrthogonalMPRView>(_ controller: OrthogonalMPRController, _ make: (NSRect) -> V) -> [V] {
    let views = (0..<3).map { _ in make(NSRect(x: 0, y: 0, width: 300, height: 300)) }
    for (view, name) in zip(views, ["setOriginalView:", "setXReslicedView:", "setYReslicedView:"]) { _ = controller.perform(NSSelectorFromString(name), with: view) }
    return views
}

final class OrthogonalMPRViewer: OSIWindowController {
    static func synchronizeViewer(_ window: Any?) {}
    override func viewer() -> ViewerController! { viewerIvar }
    var controller: OrthogonalMPRController! = OrthogonalMPRController()
    let viewerIvar: ViewerController?
    var views: [OrthogonalMPRView] = []
    var _curMovieIndex: Int16 = 0, _maxMovieIndex: Int16, moviePosSlider: NSSlider?
    init(_ viewer: ViewerController) {
        viewerIvar = viewer
        _maxMovieIndex = Int16(viewer.times.count)
        super.init(window: nil)
@@MPR_OBSERVERS@@
        views = threeViews(controller) { OrthogonalMPRView(frame: $0) }
        controller.horosReinit(pixList: viewer.pixList(0) as? [Any], files: viewer.fileList(0) as? [Any], viewerController: viewer, blendingController: nil, viewer: self)
        controller.showViews(nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    func publishPatientCrosshair() -> Bool { true }
    let exportDCM: Exporter? = Exporter()
    var exported: DCMView?
    func keyView() -> DCMView! { exported }
    /// The file the export of `view` gives as its source.
    func sourceOfExport(_ view: OrthogonalMPRView) -> String? {
        exported = view
@@MPR_SOURCE@@
        return exportDCM?.source
    }
    func slabDidChange() {}
    @objc func syncOriginPosition() -> UnsafeMutablePointer<Float>! { nil }
    static func getDICOMCoords(_ viewer: Any?, _ location: UnsafeMutablePointer<Float>!) {}
    static func positionChange(_ viewer: Any?, _ position: [Any]?) {}
    @objc(blendingPropagateOriginal:) func blendingPropagateOriginal(_ sender: OrthogonalMPRView!) { controller.blendingPropagateOriginal(sender) }
    @objc(blendingPropagateX:) func blendingPropagateX(_ sender: OrthogonalMPRView!) { controller.blendingPropagateX(sender) }
    @objc(blendingPropagateY:) func blendingPropagateY(_ sender: OrthogonalMPRView!) { controller.blendingPropagateY(sender) }
@@MPR_VIEWER@@
}

/// The endoscopy window: its three 2D views, on the pixels of the 2D viewer.
final class EndoscopyViewer: NSWindowController {
    var mprController: OrthogonalMPRController! = OrthogonalMPRController(), views: [OrthogonalMPRView] = []
    init(_ viewer: ViewerController) {
        super.init(window: nil)
        views = threeViews(mprController) { OrthogonalMPRView(frame: $0) }
        mprController.horosReinit(pixList: viewer.pixList(0) as? [Any], files: viewer.fileList(0) as? [Any], viewerController: viewer, blendingController: nil, viewer: self)
        mprController.showViews(nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    func setCameraRepresentation() {}
    @objc func syncOriginPosition() -> UnsafeMutablePointer<Float>! { nil }
    @objc(blendingPropagateOriginal:) func blendingPropagateOriginal(_ sender: OrthogonalMPRView!) { mprController.blendingPropagateOriginal(sender) }
    @objc(blendingPropagateX:) func blendingPropagateX(_ sender: OrthogonalMPRView!) { mprController.blendingPropagateX(sender) }
    @objc(blendingPropagateY:) func blendingPropagateY(_ sender: OrthogonalMPRView!) { mprController.blendingPropagateY(sender) }
}

final class OrthogonalMPRPETCTViewer: OSIWindowController {
    /// The first responder of the window.
    var key: DCMView?
    func keyView() -> DCMView! { key }
    var CTController: OrthogonalMPRPETCTController! = OrthogonalMPRPETCTController()
    var PETCTController: OrthogonalMPRPETCTController! = OrthogonalMPRPETCTController()
    var PETController: OrthogonalMPRPETCTController! = OrthogonalMPRPETCTController()
    let viewerIvar: ViewerController?, blendingViewerController: ViewerController?
    var pixListStorage: NSMutableArray?, filesList: NSArray?, views: [OrthogonalMPRPETCTView] = []
    var _curMovieIndex: Int16 = 0, _maxMovieIndex: Int16, moviePosSlider: NSSlider?, curWLWWMenuIvar: String? = "Other"
    init(_ ct: ViewerController, _ pet: ViewerController) {
        viewerIvar = ct
        blendingViewerController = pet
        ct.fused = pet
        _maxMovieIndex = Int16(ct.times.count)
        pixListStorage = ct.pixList()
        filesList = ct.fileList()
        super.init(window: nil)
@@PETCT_OBSERVERS@@
        views = [CTController, PETCTController, PETController].flatMap { threeViews($0!) { OrthogonalMPRPETCTView(frame: $0) } }
        initPixList(NSData())
        key = CTController.originalView()
        showWindow(nil)
        key = nil
    }
    required init?(coder: NSCoder) { fatalError() }
    func adjustHeightSplitView() {}
    func adjustWidthSplitView() {}
    func moveBlendingFactorSlider(_ f: Float) {}
    let exportDCM: Exporter? = Exporter()
    /// The file the export of `curView` gives as its source.
    func sourceOfExport(_ curView: DCMView?) -> String? {
@@PETCT_SOURCE@@
        return exportDCM?.source
    }
    func fullWindowPlan(_ index: Int32, _ sender: Any!) {}
    func fullWindowModality(_ index: Int32, _ sender: Any!) {}
    func fullWindowView(_ index: Int32, _ sender: Any!) {}
    func flipVerticalOriginal(_ sender: Any!) {}
    func flipVerticalX(_ sender: Any!) {}
    func flipVerticalY(_ sender: Any!) {}
    func flipHorizontalOriginal(_ sender: Any!) {}
    func flipHorizontalX(_ sender: Any!) {}
    func flipHorizontalY(_ sender: Any!) {}
    @objc func syncOriginPosition() -> UnsafeMutablePointer<Float>! { nil }
@@PETCT_VIEWER@@
}

/// The windows of the 3D MPR and of the curved MPR, which the names of new ROIs also ask.
final class PlaneView: DCMView { let planeROIs = ReconstructionPlaneROIs() }
final class MPRController: NSWindowController { var mprView1: PlaneView?, mprView2: PlaneView?, mprView3: PlaneView? }
final class CPRController: NSWindowController {
    var mprView1: PlaneView?, mprView2: PlaneView?, mprView3: PlaneView?, topTransverseView: PlaneView?, middleTransverseView: PlaneView?, bottomTransverseView: PlaneView?
}
@MainActor enum ViewROIEditing {
@@NAMES@@
}

// MARK: - The checks

/// A stack of transverse slices of `size` pixels of `spacing` mm around x and y zero, in the window 40/350, the first at
/// `first` mm; a voxel is worth `offset`, its slice in hundreds, its row in tens and its column.
func makeStack(first: Double, interval: Double, count: Int, size: Int = 10, spacing: Double = 1, offset: Float = 0) -> [DCMPix] {
    (0..<count).map { z in
        let pix = DCMPix(data: nil, 32, size, size, 1, 1, 0, 0, 0, false)!
        for i in 0..<size * size { pix.fImage[i] = offset + Float(z * 100 + (i / size) * 10 + i % size) }
        pix.pixelSpacingX = spacing; pix.pixelSpacingY = spacing
        pix.originX = -Double(size - 1) / 2 * spacing; pix.originY = pix.originX
        pix.originZ = first + Double(z) * interval
        pix.sliceLocation = pix.originZ; pix.sliceInterval = interval; pix.sliceThickness = abs(interval)
        pix.wl = 40; pix.ww = 350
        return pix
    }
}
@MainActor var failures = 0
@MainActor func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL:", message); failures += 1 }
}
'''


def run(main, revision=None):
    controller = source(SOURCES / 'OrthogonalMPRController.swift', revision)
    # The contextual menu is AppKit's and the preferences': none of it is driven here.
    menu, after = controller.index('    @objc(contextualMenu)\n'), controller.index('    @objc(flipVertical:)\n')
    controller = (controller[:menu] + '    @objc(contextualMenu) dynamic func contextualMenu() -> NSMenu! { NSMenu() }\n\n'
                  + controller[after:controller.index('extension OrthogonalMPRController: NSMenuDelegate')])
    files = {'Controller': controller}
    for name in ('OrthogonalVolumeEdits', 'OrthogonalMPRPETCTController', 'OrthogonalReslice', 'ResliceCacheLayout', 'ReconstructionPlaneROIs', 'ReconstructionROIUndo', 'ROIName'):
        files[name] = source(SOURCES / f'{name}.swift', revision)
    imaging = root / 'Modules/IsiXImaging/Sources'
    for rule in RULES:
        files[Path(rule).name] = source(imaging / f'{rule}.swift', revision)
    for rule in ROI_RULES:
        files[rule] = source(root / f'Modules/IsiXROI/Sources/{rule}.swift', revision)
    view = members('OrthogonalMPRView', VIEW, revision)
    if 'func deletePlaneROIs(' not in view:  # a revision whose views keep no ROIs has none to delete
        view += '    func deletePlaneROIs() {}\n'
    standins = STANDINS.replace('@@VIEW@@', view) \
        .replace('@@NAMES@@', members('ViewROIEditing', NAMES, revision)) \
        .replace('@@MPR_SOURCE@@', source_of_export('OrthogonalMPRViewer', revision)) \
        .replace('@@PETCT_SOURCE@@', source_of_export('OrthogonalMPRPETCTViewer', revision)) \
        .replace('@@THICK_SLAB@@', member(source(imaging / f'{VIEW_TRANSFORM}.swift', revision), 'static func thickSlab(')) \
        .replace('@@SYNCED_SLAB@@', members('DCMView+WindowLevel', ('@MainActor struct SyncedSlab',), revision)) \
        .replace('@@SLAB_THICKNESS@@', members('DCMView+WindowLevel+Coordinates', ('@objc(getThickSlabThickness:location:)',), revision)) \
        .replace('@@MPR_OBSERVERS@@', observers('OrthogonalMPRViewer', revision)) \
        .replace('@@PETCT_OBSERVERS@@', observers('OrthogonalMPRPETCTViewer', revision)) \
        .replace('@@MPR_VIEWER@@', members('OrthogonalMPRViewer', MPR_VIEWER, revision)) \
        .replace('@@PETCT_VIEWER@@', members('OrthogonalMPRPETCTViewer', PETCT_VIEWER, revision))
    helpers = members('OrthogonalMPRView', VIEW_HELPERS, revision)
    helpers += members('OrthogonalMPRPETCTViewer', PETCT_HELPERS, revision) + members('MainActorCallbacks', ('func onMainRunLoop(',), revision)
    files['StandIns'] = standins + helpers
    files['main'] = '@main @MainActor struct Probe {\n    static func main() {\n' + main + '\n        exit(failures == 0 ? 0 : 1)\n    }\n}\n'
    with tempfile.TemporaryDirectory(prefix='orthogonal-mpr-') as folder:
        folder = Path(folder)
        for name, text in files.items():
            (folder / f'{name}.swift').write_text('import Cocoa\nimport simd\n' + plain(text), encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-module-name', 'Probe', '-o', str(folder / 'probe'),
                                *map(str, sorted(folder.glob('*.swift')))], capture_output=True, text=True)
        if built.returncode:
            return 'FAIL: the probe does not compile:\n' + '\n'.join(line for line in built.stderr.splitlines() if line.startswith("/") and "error:" in line)[:6000]
        ran = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=120)
        if ran.returncode not in (0, 1):
            return f'{ran.stdout}FAIL: the probe ended with {ran.returncode}: {ran.stderr[-2000:]}'
        return ran.stdout
