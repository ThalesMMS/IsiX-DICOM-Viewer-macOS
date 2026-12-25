#!/usr/bin/env python3
"""The layer of a fused series keeps the size and the place of the image it is
drawn over when the application frames the two windows.

The layer is drawn with the scale and the pan of its own view. The fit on
opening, the tiling, a window that is resized and what a series saved frame
each window by itself: a PET whose content is wider than that of its CT was
drawn over it at 80% of its size, until a zoom made in one of the two went on
to the other.

Runs, as they stand, the framing of the pair (ViewerFusedPair.swift), what
applies it and hands the settings on (ViewerSettingsPropagator.swift), the
view's -scaleToFit and -reshape and its change of screen (DCMView+Geometry.swift)
and Reset Image (ViewerWindowLevel.swift), with IsiXImaging's
SettingsPropagation, over doubles of the view and of its viewer. The place in
the patient that each of the two draws at a point of the window has to be one.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
import isix_modules  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]


def text(name):
    return (ROOT / 'Horos/Sources' / name).read_text(encoding='utf-8')


def method(source, signature):
    start = source.index(signature)
    return source[start:source.index('\n    }\n', start) + 7]


def section(source, title):
    start = source.index('    // MARK: - ' + title + '\n')
    return source[start:source.index('\n    // MARK: - ', start + 1)]


geometry, load, opener = text('DCMView+Geometry.swift'), text('ViewerSeriesLoad.swift'), text('ViewerOpener.swift')
framing = section(text('ViewerFusedPair.swift'), 'The framing') + '\n' + method(text('ViewerFusedPair.swift'), '    private static func isAlone(')
propagator = text('ViewerSettingsPropagator.swift')
hand_on = method(propagator, '    func propagateSettings() {')
apply = ''.join(method(propagator, '    ' + signature) for signature in (
    'func reframed(_ view: DCMView) {', 'private func seeZoomPan(', 'func backingScale(of viewer: ViewerController)', 'private func plan(for other',
    'func propagateSettings(to other: ViewerController) {', 'private func fusesApart(', 'func frameFused(', 'private func fusion(with other', 'func shiftOfFused('))
# The volume renderings, which follow, are no part of it.
apply += hand_on[:hand_on.index('        // VR Viewers')] + '    }\n'
reset = method(text('ViewerWindowLevel.swift'), '    func resetImage() {')
view_code = ''.join(method(geometry, '    ' + signature) for signature in (
    'public dynamic func scaleToFit() {', 'public dynamic func horosReshape() {', 'final func followBackingScale(_ factor: Double) {'))

# Where the application frames the windows: after the fit on opening, the tiling, a saved framing and a workspace.
finish = method(load, '    func finishOpeningScaleToFit() {')
assert finish.rstrip().endswith('shareOpeningScale()\n        ViewerFusedPair.frame(with: viewer, fresh: true, baseLeads: true)\n    }')
assert 'ViewerFusedPair.frame(with: load.viewer, fresh: true, baseLeads: true)' in method(load, '    private func shareOpeningScale() {')
assert 'ViewerFusedPair.frameAlong(with: self, fresh: false)' in method(
    geometry, '    public dynamic func updatePresentationState(fromSeriesOnlyImageLevel onlyImage: Bool, scale: Bool, offset: Bool)')
tiled = opener.index('v.imageView()?.setOriginX(0, y: 0)')
assert 'ViewerFusedPair.frame(with: v, fresh: true, baseLeads: true)' in opener[tiled:opener.index('self.showViewers(makeKey: true)', tiled)]
restored = opener.index('for restore in transformsAfterTiling { restore() }')
tiled_rows = method(text('ViewerController+Presentation.swift'), '    func setImageRows(_ rows: Int32, columns: Int32, rescale: Bool) {')
tiled = [line for line in tiled_rows.splitlines(True) if 'ViewerFusedPair.' in line]
assert len(tiled) == 1 and tiled_rows.index('setImageViewMatrix(') < tiled_rows.index('ViewerFusedPair.')
TILED = tiled[0].replace('with: self', 'with: viewer')
assert 'ViewerFusedPair.frame(with: viewer, fresh: false)' in method(text('FullScreenSession.swift'), '    func toggle() {')
assert 'ViewerFusedPair.frame(with: v, fresh: false, baseLeads: true, takesShown: true)' in opener[restored:opener.index('closeWaitWindow()', restored)]

# What frames one view alone and does not hand its settings on.
assert 'self.propagateIfMain()' in method(geometry, '    @IBAction public dynamic func realSize(_ sender: Any!) {')
assert 'self.followBackingScale(factor)' in method(text('DCMView+Drawing.swift'), '    open override func draw(_ r: NSRect) {')
for name, framed in (('ViewerPresentationState.swift', 'turn(view, as: presentation)'), ('ViewerMasksPanel.swift', 'view.setOriginX(origin.x, y: origin.y)'),
                     ('ViewerLesionFollowUp.swift', 'view.setOriginX(origin.x,y:origin.y)')):
    after = text(name).split(framed)[1][:120]
    assert 'ViewerFusedPair.frame(with' in after, name + ' frames an image and leaves the series fused with it'

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

PROGRAM = r'''
import AppKit

@MainActor func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition { FileHandle.standardError.write(Data("FAIL: \(message) (line \(line))\n".utf8)); exit(1) }
}

enum ViewerPreferences { static let alwaysScaleToFit = "AlwaysScaleToFit", copySettings = "COPYSETTINGS" }
/// The viewer that is full screen, which keeps the propagation of settings off.
@MainActor final class TemporaryPreferenceHolds {
    static let standard = TemporaryPreferenceHolds()
    var owner: AnyObject?
    func isHeld(_ key: String, by owner: AnyObject) -> Bool { key == ViewerPreferences.copySettings && self.owner === owner }
}
@MainActor enum PreferencesSource {
    struct Preferences {
        var alwaysFits = false
        subscript(key: String) -> Bool { key == ViewerPreferences.alwaysScaleToFit && alwaysFits }
    }
    struct Source { var preferences = Preferences() }
    static var process = Source()
}
@MainActor enum ViewerWindowCommands { static let changingTitles = false }
struct ImagePresentationStore {
    init(series: AnyObject?, image: AnyObject?) {}
    func storeFitted(offset: NSPoint) {}
    func storeResized(by: Float) {}
}
@MainActor final class DCMPix: NSObject {
    let pwidth: Int, pheight: Int, pixelRatio = 1.0, shutterEnabled = false, shutterRect = NSRect.zero
    let spacing: Double, centre: CGPoint
    var isCalibrated = true, savedWL: Float = 0, savedWW: Float = 0
    init(width: Int, spacing: Double, centre: CGPoint) { (pwidth, pheight, self.spacing, self.centre) = (width, width, spacing, centre) }
    func imageObj() -> AnyObject? { nil }
}
@MainActor class Window: NSObject { var isMainWindow = false, isKeyWindow = false, isVisible = true, backingScaleFactor: CGFloat = 1 }
@MainActor final class NSFullScreenWindow: Window {}

@MainActor final class DCMView: NSObject {
    var viewport = ViewportState(scale: 1), blending: DCMView?, viewer: ViewerController?
    var horos_dcmPixList: NSArray? = [], horos_curImage = 0, horos_COPYSETTINGSINSERIES = true, horos_firstTimeDisplay = true
    var horos_previousViewSize = NSSize.zero, horos_scaleToFitNoReentry = false, needsDisplay = false, imageKeepsPresentation = false
    var frame = NSRect.zero, curDCM: DCMPix?, horos_previousScalingFactor: Float = 0
    func shouldPropagate() -> Bool { true }
    func refreshFusedPixelUnderMouse() {}
    func setWLWW(_ level: Float, _ width: Float) {}
    var window: Window? { viewer?.window }
    func windowController() -> Any? { viewer }
    func is2DViewer() -> Bool { true }
    var horos_scaleValue: Float { viewport.scale }
    var scaleValue: Float { get { viewport.scale } set { viewport.scale = ViewportState.boundedScale(newValue) ?? viewport.scale } }
    var horos_origin: NSPoint { viewport.origin }
    var origin: NSPoint { get { viewport.origin } set { viewport.origin = newValue } }
    var rotation: Float { get { viewport.rotation } set { viewport.rotation = newValue } }
    func scaleToFit(for pix: DCMPix?) -> Float { Float(min(frame.width, frame.height)) / Float(pix?.pwidth ?? 1) }
    func fitOrigin(scale: Float) -> NSPoint { .zero }
    func saveOffset() {}
VIEWCODE
    /// The window takes another size, as the tiling and the user give it.
    func resize(to side: CGFloat) {
        horos_previousViewSize = frame.size
        frame.size = NSSize(width: side, height: side)
        horosReshape()
    }
    /// The place in the patient, in millimetres, that the drawing of the layer
    /// (PlanarPresentation) gives a point of the window under the image, with
    /// this view's scale and pan.
    func place(at point: CGPoint) -> CGPoint {
        let pix = curDCM!, size = CGSize(width: 850, height: 850)
        let pixel = PlanarPresentation.fusedImagePixel(backing: CGPoint(x: point.x + 425, y: point.y + 425), frame: size, xFlipped: viewport.xFlipped, yFlipped: viewport.yFlipped,
                                                       scale: scaleValue, rotation: rotation, origin: origin, image: (width: pix.pwidth, height: pix.pheight, pixelRatio: 1))
        return CGPoint(x: pix.centre.x + (Double(pixel.x) - Double(pix.pwidth) / 2) * pix.spacing,
                       y: pix.centre.y + (Double(pixel.y) - Double(pix.pheight) / 2) * pix.spacing)
    }
}

/// The viewer it is not retained by.
@MainActor final class Held { weak var viewer: ViewerController?; func holds(_ v: ViewerController) -> Bool { viewer === v } }
@MainActor final class Registry {
    var aliveViewers: [ViewerController] = []
    var displayedViewers: [ViewerController] { aliveViewers.filter { !($0.window is NSFullScreenWindow) } }
}
struct DicomImage { func completePath() -> String? { nil } }
func viewerIsEqualToString(_ a: String?, _ b: String?) -> Bool { a == b }
/// What the settings last saw of each view (ViewerSyncState).
@MainActor final class Sync {
    static let shared = Sync()
    var seen: [ObjectIdentifier: SettingsPropagation.ZoomPan] = [:]
    func zoomPan(of view: DCMView) -> SettingsPropagation.ZoomPan? { seen[ObjectIdentifier(view)] }
    func setZoomPan(_ zoomPan: SettingsPropagation.ZoomPan, of view: DCMView) { seen[ObjectIdentifier(view)] = zoomPan }
    /// The pans of the views as the series of two studies were locked; none while they are not.
    var locks: [ObjectIdentifier: CGPoint] = [:]
    var shifts: [[ObjectIdentifier]: CGPoint] = [:]
    func fusedShift(of overlay: ViewerController, over base: ViewerController) -> CGPoint? { shifts[[ObjectIdentifier(base), ObjectIdentifier(overlay)]] }
    func setFusedShift(_ shift: CGPoint, of overlay: ViewerController, over base: ViewerController) { shifts[[ObjectIdentifier(base), ObjectIdentifier(overlay)]] = shift }
}
@MainActor struct Graph { let registry: Registry }
@MainActor final class ViewerController: NSObject {
    static let registry = Registry()
    let view: DCMView, _blendingController = Held(), modality: String
    var window: Window? = Window(), horos_windowWillClose = false, study = "1.2"
    init(_ view: DCMView, modality: String) {
        self.view = view; self.modality = modality
        super.init(); view.viewer = self; Self.registry.aliveViewers.append(self)
    }
    func imageView() -> DCMView? { view }
    func imageViews() -> NSArray { [view] }
    func maxMovieIndex() -> Int32 { 1 }
    func pixList(_ i: Int) -> NSArray? { nil }
    func setUpdateTilingViewsValue(_ v: Bool) {}
    func propagateSettings() { settingsPropagator.propagateSettings() }
    func blending() -> ViewerController? { _blendingController.viewer }
    func setMovieIndex(_ i: Int16) {}
    func refresh() {}
    func horos_fileList(at i: Int) -> NSArray? { nil }
    func updateTilingViews() {}
    func selectFirstTilingView() {}
    var horos_seriesView: ViewerController? { self }
    var horos_imageView: ViewerController? { self }
    var sessionGraph: Graph { Graph(registry: Self.registry) }
    var settingsPropagator: ViewerSettingsPropagator { ViewerSettingsPropagator(viewer: self) }
}

@MainActor final class ViewerSettingsPropagator {
    static var preferences = SettingsPropagation.Preferences(propagates: true, copiesWindowLevel: true, copiesZoom: true, copiesPan: true,
                                                             copiesRotation: true, alwaysPropagatesZoom: false, parallelPlaneTolerance: 0.01)
    let viewer: ViewerController
    let sync = Sync.shared, registry = ViewerController.registry
    init(viewer: ViewerController) { self.viewer = viewer }
    var propagationPreferences: SettingsPropagation.Preferences { Self.preferences }
    static func reframed(_ view: DCMView) { view.viewer!.settingsPropagator.reframed(view) }
    private func snapshot(_ viewer: ViewerController) -> SettingsPropagation.Viewer {
        let view = viewer.view, pix = view.curDCM!, side = Double(pix.pwidth) * pix.spacing, seen = sync.zoomPan(of: view)
        var shown = SettingsPropagation.Viewer(
            windowLevel: nil, viewport: view.viewport, pixelSpacing: pix.isCalibrated ? pix.spacing : 0,
            image: .init(rect: CGRect(x: pix.centre.x - side / 2, y: pix.centre.y - side / 2, width: side, height: side), hasOrigin: true),
            isRGB: false, suvConverted: false, modality: viewer.modality, subtraction: false, colourTable: nil,
            orientation: [1, 0, 0, 0, 1, 0, 0, 0, 1], keepsSettingsInSeries: false, studyInstanceUID: viewer.study, movieIndex: 0, maxMovieIndex: 0,
            seriesLockPan: sync.locks[ObjectIdentifier(view)], zoomPanOffset: seen?.offset ?? .zero)
        shown.backingScale = backingScale(of: viewer) ?? 1
        return shown
    }
    func propagation(to other: ViewerController, preferences: SettingsPropagation.Preferences) -> SettingsPropagation {
        // The way between the centres in pixels of this image, as DCMPix's originDeltaBetween:And: gives it.
        let mine = viewer.view.curDCM!, its = other.view.curDCM!
        let delta = CGPoint(x: (its.centre.x - mine.centre.x) / mine.spacing, y: (its.centre.y - mine.centre.y) / mine.spacing)
        return SettingsPropagation(source: snapshot(viewer), target: snapshot(other), registered: false, navigatorShown: false,
                                   originDelta: delta, preferences: preferences)
    }
APPLY}

@MainActor struct ViewerFusedPair {
    static func checkLayers(of viewer: ViewerController) {}
FRAMING
}
@MainActor struct ResetCommand {
    let viewer: ViewerController
RESET}

/// What -setImageRows:columns:rescale: does once the tiles are laid out.
@MainActor struct TiledViewer {
    let horos_imageView: DCMView?, viewer: ViewerController
    func tilesChanged() {
TILED    }
}

/// The viewers of the last pair: the CT and the PET.
@MainActor enum Kept { static var viewers: [ViewerController] = [] }
@MainActor func pair(fused: Bool = true, beside others: [ViewerController] = []) -> (ct: DCMView, pet: DCMView) {
    ViewerController.registry.aliveViewers = others
    if others.isEmpty { (Sync.shared.seen, Sync.shared.shifts) = ([:], [:]) }
    let ct = DCMView(), pet = DCMView()
    // 500 and 684 mm of field of view, with centres apart.
    ct.curDCM = DCMPix(width: 512, spacing: 500.0 / 512, centre: .zero)
    pet.curDCM = DCMPix(width: 168, spacing: 4.07, centre: CGPoint(x: 12, y: -20))
    let under = ViewerController(ct, modality: "CT"), over = ViewerController(pet, modality: "PT")
    Kept.viewers = [under, over]
    for view in [ct, pet] { view.frame.size = NSSize(width: 850, height: 850); view.horos_previousViewSize = view.frame.size }
    if fused {
        under._blendingController.viewer = over; ct.blending = pet
        // As the fusion ends its work.
        ViewerFusedPair.frame(with: under, fresh: false)
    }
    return (ct, pet)
}
@MainActor func together(_ ct: DCMView, _ pet: DCMView, _ message: String, line: Int = #line) {
    for point in [CGPoint.zero, CGPoint(x: 180, y: -90), CGPoint(x: -300, y: 240)] {
        let a = ct.place(at: point), b = pet.place(at: point)
        check(abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01, "\(message): at \(point) the CT shows \(a) and the PET \(b)", line: line)
    }
}
/// The opening fit: each to the content of its own series.
@MainActor func openingFit(_ ct: DCMView, _ pet: DCMView) {
    (ct.scaleValue, ct.origin) = (1.7843, NSPoint(x: 0, y: 45.2026))
    (pet.scaleValue, pet.origin) = (6.0062, NSPoint(x: 0, y: 36.0373))
}

// Opened together: the PET takes the framing of the CT, whichever is fitted last and in the main window.
for main in 0...2 {
    let (ct, pet) = pair()
    Kept.viewers[0].window!.isMainWindow = main == 1; Kept.viewers[1].window!.isMainWindow = main == 2
    openingFit(ct, pet)
    let last = Kept.viewers[main == 1 ? 0 : 1]
    ViewerFusedPair.frame(with: last, fresh: true, baseLeads: true)
    together(ct, pet, "opened together")
    check(ct.scaleValue == 1.7843 && abs(pet.scaleValue - 7.4362) < 0.001, "the CT gives the scale: \(ct.scaleValue) and \(pet.scaleValue)")

    // The windows take other sizes after the fusion, one after the other, or one alone.
    ct.resize(to: 600); together(ct, pet, "the CT made smaller")
    pet.resize(to: 600); together(ct, pet, "then the PET")
    pet.resize(to: 1100); together(ct, pet, "the PET alone made larger")
    ct.resize(to: 1700); together(ct, pet, "the CT alone made larger")
    // Fitted, by the tiling or a command to every window; turned.
    ct.scaleToFit(); together(ct, pet, "the CT fitted")
    pet.scaleToFit(); together(ct, pet, "the PET fitted")
    check(abs((main == 2 ? pet : ct).scaleValue - (main == 2 ? 1100.0 / 168 : 1700.0 / 512)) < 0.001, "the main window keeps its own fit")
    ct.rotation = 90; pet.rotation = 90; ct.resize(to: 500); together(ct, pet, "turned")
}

// Always fitted to the window.
PreferencesSource.process.preferences.alwaysFits = true
do {
    let (ct, pet) = pair()
    ct.resize(to: 640); pet.resize(to: 640); together(ct, pet, "always fitted")
}
PreferencesSource.process.preferences.alwaysFits = false

// The zoom kept to each viewer: the layer follows all the same.
ViewerSettingsPropagator.preferences.copiesZoom = false
do {
    let (ct, pet) = pair()
    openingFit(ct, pet)
    ViewerFusedPair.frame(with: Kept.viewers[1], fresh: true, baseLeads: true); together(ct, pet, "opened, with the zoom kept")
    (ct.scaleValue, ct.origin) = (3, NSPoint(x: 40, y: -15))
    ViewerFusedPair.frame(with: Kept.viewers[0], fresh: false); together(ct, pet, "zoomed, with the zoom kept")
}
ViewerSettingsPropagator.preferences.copiesZoom = true

// The PET alone, full screen: it fills the screen, and the CT waits as it was, until the PET is back in its window.
do {
    let (ct, pet) = pair()
    ct.scaleToFit()
    let before = (ct.viewport, pet.viewport)
    TemporaryPreferenceHolds.standard.owner = Kept.viewers[1]
    pet.resize(to: 1700); pet.scaleToFit()
    check(abs(pet.scaleValue - 1700.0 / 168) < 0.001 && ct.viewport == before.0, "full screen, the PET has the framing of the CT")
    pet.resize(to: 850); TemporaryPreferenceHolds.standard.owner = nil
    ViewerFusedPair.frame(with: Kept.viewers[1], fresh: false)
    together(ct, pet, "back from full screen"); check(ct.viewport == before.0, "the CT moved")
}

// The CT full screen gives its framing, whichever window is the main one; the tiles of a PET, laid out hidden, keep its own.
do {
    let (ct, pet) = pair()
    ct.scaleToFit(); Kept.viewers[1].window!.isMainWindow = true; Kept.viewers[0].window = NSFullScreenWindow()
    ct.resize(to: 1700); together(ct, pet, "the CT full screen")
    check(abs(ct.scaleValue - 1700.0 / 512) < 0.001, "full screen, the CT has the framing of the PET")
    Kept.viewers[0].window = Window(); ct.resize(to: 850); ct.scaleToFit()
    let whole = pet.scaleValue, window = Kept.viewers[1].window!
    (window.isMainWindow, window.isVisible) = (false, false)
    pet.resize(to: 425)
    (window.isMainWindow, window.isVisible) = (true, true)
    ViewerFusedPair.frameAlong(with: pet, fresh: false)
    together(ct, pet, "the PET in tiles"); check(abs(pet.scaleValue - whole / 2) < 0.001, "the tiles of the PET lost their field of view")
}

// One of the two tiled, hidden meanwhile, with the application in front: AppKit says both windows are the main one.
// The one tiled keeps its field of view, the other takes its zoom, and both come back.
for tiled in 0...1 {
    let (ct, pet) = pair()
    openingFit(ct, pet)
    ViewerFusedPair.frame(with: Kept.viewers[0], fresh: true, baseLeads: true)
    let before = (ct.viewport, pet.viewport), view = tiled == 0 ? ct : pet, window = Kept.viewers[tiled].window!
    for side in [425, 850] {
        Kept.viewers[1 - tiled].window!.isMainWindow = true
        (window.isMainWindow, window.isVisible) = (false, false)
        view.resize(to: CGFloat(side))
        (window.isMainWindow, window.isVisible) = (true, true)
        TiledViewer(horos_imageView: view, viewer: Kept.viewers[tiled]).tilesChanged()
        together(ct, pet, "\(tiled == 0 ? "the CT" : "the PET") in tiles of \(side)")
        let whole = tiled == 0 ? before.0.scale : before.1.scale
        check(abs(view.scaleValue - whole * Float(side) / 850) < 0.001, "the tiles are cropped: \(view.scaleValue) and not \(whole * Float(side) / 850)")
    }
    check(abs(ct.scaleValue - before.0.scale) < 0.001 && hypot(ct.origin.x - before.0.origin.x, ct.origin.y - before.0.origin.y) < 0.01, "the CT did not come back")
    // Anything else that asks then goes by the window that has the keyboard.
    window.isKeyWindow = true
    view.scaleToFit(); together(ct, pet, "fitted in the key window")
    check(abs(view.scaleValue - 850 / Float(view.curDCM!.pwidth)) < 0.001, "the fit of the key window was undone")
}

/// A zoom of `view` by `factor` that keeps the point `click` of the window where it is, handed on.
@MainActor func zoom(_ view: DCMView, by factor: Float, at click: CGPoint = CGPoint(x: 120, y: -70)) {
    view.scaleValue *= factor
    let f = CGFloat(factor)
    view.origin = NSPoint(x: view.origin.x * f + click.x * (1 - f), y: view.origin.y * f - click.y * (1 - f))
    view.viewer!.propagateSettings()
}
@MainActor func shift(_ ct: DCMView, _ pet: DCMView) -> CGPoint {
    let a = ct.place(at: .zero), b = pet.place(at: .zero)
    return CGPoint(x: b.x - a.x, y: b.y - a.y)
}
@MainActor func keeps(_ before: CGPoint, _ ct: DCMView, _ pet: DCMView, _ message: String, line: Int = #line) {
    let now = shift(ct, pet)
    check(abs(now.x - before.x) < 0.02 && abs(now.y - before.y) < 0.02, "\(message): the shift was \(before) mm and is \(now)", line: line)
    check(abs(Double(ct.scaleValue) / ct.curDCM!.spacing - Double(pet.scaleValue) / pet.curDCM!.spacing) < 0.001, "\(message): the sizes differ", line: line)
}

// A zoom in either window, the main one or not, goes to the other, whatever the preferences keep to each viewer.
for (zoomKept, panKept, off) in [(false, false, false), (true, false, false), (false, true, false), (true, true, false), (false, false, true)] {
    (ViewerSettingsPropagator.preferences.copiesZoom, ViewerSettingsPropagator.preferences.copiesPan) = (!zoomKept, !panKept)
    ViewerSettingsPropagator.preferences.propagates = !off
    let what = "zoom kept \(zoomKept), pan kept \(panKept), nothing going on \(off)"
    for (zoomed, main) in [(0, 0), (0, 1), (1, 0), (1, 1)] {
        let (ct, pet) = pair()
        ct.scaleToFit(); together(ct, pet, "fitted, \(what)")
        Kept.viewers[main].window!.isMainWindow = true
        let view = zoomed == 0 ? ct : pet, wanted = view.scaleValue * 1.5
        zoom(view, by: 1.5)
        check(abs(view.scaleValue - wanted) < 0.001, "the zoom made in a window was undone, \(what), main \(main)")
        together(ct, pet, "zoomed in \(zoomed), \(what), main \(main)")
        zoom(view, by: 0.7, at: CGPoint(x: -200, y: 33)); together(ct, pet, "zoomed again, \(what), main \(main)")
    }
}
(ViewerSettingsPropagator.preferences.copiesZoom, ViewerSettingsPropagator.preferences.copiesPan) = (true, true)
ViewerSettingsPropagator.preferences.propagates = true

/// A pan made by hand in the window of `view`.
@MainActor func pan(_ view: DCMView, _ x: Double, _ y: Double) { view.origin = NSPoint(x: view.origin.x + x, y: view.origin.y + y); view.viewer!.propagateSettings() }

// Two studies the user agreed to fuse, one put over the other by hand: a zoom keeps them so, and so does a window resized.
for zoomed in 0...1 {
    let (ct, pet) = pair()
    Kept.viewers[1].study = "1.3"; Kept.viewers[zoomed].window!.isMainWindow = true
    ct.scaleToFit(); pet.scaleToFit(); ct.viewer!.propagateSettings()
    pan(pet, 31, -18)
    let byHand = shift(ct, pet)
    zoom(zoomed == 0 ? ct : pet, by: 2); keeps(byHand, ct, pet, "two studies, zoomed in \(zoomed)")
    ct.resize(to: 640); pet.resize(to: 640); keeps(byHand, ct, pet, "two studies, resized")
}

// Two studies put over each other by hand, then locked: the lock keeps them so, and so does taking it off.
do {
    let (ct, pet) = pair()
    Kept.viewers[1].study = "1.3"; Kept.viewers[1].window!.isMainWindow = true
    ViewerFusedPair.frame(with: Kept.viewers[0], fresh: true, starts: true)
    ct.viewer!.propagateSettings(); pet.origin.x += 40; pet.viewer!.propagateSettings()
    let byHand = shift(ct, pet)
    check(abs(byHand.x) > 10, "the shift by hand is \(byHand) mm")
    for view in [ct, pet] { Sync.shared.locks[ObjectIdentifier(view)] = SettingsPropagation.imagePan(view.origin, scale: view.scaleValue) }
    ct.origin.y += 25; ct.viewer!.propagateSettings(); keeps(byHand, ct, pet, "locked, the CT panned")
    Sync.shared.locks = [:]
    ct.viewer!.propagateSettings(); keeps(byHand, ct, pet, "the lock taken off")
    zoom(ct, by: 1.5); keeps(byHand, ct, pet, "the lock taken off, zoomed")
}

// Two exams side by side, each with its fusion: the zoom goes from one to the other, and each fusion stays one picture.
for (zoomKept, order) in [(false, 0), (false, 1), (true, 0)] {
    ViewerSettingsPropagator.preferences.copiesZoom = !zoomKept
    let (ct, pet) = pair(), first = Kept.viewers
    let (ct2, pet2) = pair(beside: first), second = Kept.viewers
    for viewer in second { viewer.study = "1.3" }
    if order == 1 { ViewerController.registry.aliveViewers.reverse() }
    first[0].window!.isMainWindow = true
    openingFit(ct, pet); openingFit(ct2, pet2)
    for viewer in [first[0], second[0]] { ViewerFusedPair.frame(with: viewer, fresh: true, baseLeads: true) }
    let alone = ct2.scaleValue
    zoom(ct, by: 2); together(ct, pet, "the exam zoomed"); together(ct2, pet2, "the exam beside it")
    check(abs(ct2.scaleValue - alone * (zoomKept ? 1 : 2)) < 0.001, "the exam beside it is at \(ct2.scaleValue)")
    pet.origin.x += 25; first[1].propagateSettings(); together(ct, pet, "the exam panned"); together(ct2, pet2, "beside the exam panned")
}
ViewerSettingsPropagator.preferences.copiesZoom = true

// Two images under one PET, with the zoom kept: the one zoomed is not taken back by the other.
ViewerSettingsPropagator.preferences.copiesZoom = false
do {
    let (ct, pet) = pair(), viewers = Kept.viewers, mr = DCMView()
    mr.curDCM = DCMPix(width: 256, spacing: 1.2, centre: CGPoint(x: -6, y: 9)); mr.frame.size = ct.frame.size; mr.horos_previousViewSize = mr.frame.size
    let third = ViewerController(mr, modality: "MR")
    third._blendingController.viewer = viewers[1]; mr.blending = pet
    ct.scaleToFit(); together(ct, pet, "fitted"); together(mr, pet, "the MR fitted")
    let wanted = ct.scaleValue * 2
    zoom(ct, by: 2); together(ct, pet, "zoomed, with an MR"); together(mr, pet, "the MR of the same PET")
    check(abs(ct.scaleValue - wanted) < 0.001, "the MR took the zoom of the CT back")
}
ViewerSettingsPropagator.preferences.copiesZoom = true

// A viewer beside the pair that hands its settings on, scrolled or playing, does not have the pair drawn again.
do {
    let (ct, pet) = pair(), mr = DCMView()
    mr.curDCM = DCMPix(width: 256, spacing: 1.2, centre: .zero); mr.frame.size = ct.frame.size
    let third = ViewerController(mr, modality: "MR")
    ct.scaleToFit(); third.propagateSettings()
    for view in [ct, pet, mr] { view.needsDisplay = false }
    for _ in 0..<3 { third.propagateSettings() }
    check(!ct.needsDisplay && !pet.needsDisplay, "a viewer beside the pair draws it again at each image")
    pet.scaleToFit(); check(ct.needsDisplay, "a fit of the PET leaves the CT with the former picture")
}

// A series without a pixel spacing: with nothing going on, the user gives it its size by hand.
ViewerSettingsPropagator.preferences.propagates = false
do {
    let (ct, pet) = pair()
    pet.curDCM!.isCalibrated = false
    pet.scaleValue = 5; Kept.viewers[1].propagateSettings(); ct.scaleValue = 2; Kept.viewers[0].propagateSettings()
    check(pet.scaleValue == 5 && ct.scaleValue == 2, "the size given by hand was undone: \(ct.scaleValue) and \(pet.scaleValue)")
}
ViewerSettingsPropagator.preferences.propagates = true

// Each of the two windows goes to a screen twice as dense, and is drawn there.
for moved in 0...1 {
    let (ct, pet) = pair()
    for view in [ct, pet] { view.followBackingScale(1) }
    ct.scaleToFit()
    let scale = ct.scaleValue
    Kept.viewers[moved].window!.backingScaleFactor = 2; Kept.viewers[moved].window!.isMainWindow = true
    (moved == 0 ? ct : pet).followBackingScale(2)
    together(ct, pet, "window \(moved) on another screen")
    check(ct.scaleValue == (moved == 0 ? scale * 2 : scale), "the CT is at \(ct.scaleValue)")
}
// Full screen on the denser one, the CT is what the PET is drawn in the pixels of.
do {
    let (ct, pet) = pair()
    for view in [ct, pet] { view.followBackingScale(1) }
    let screen = NSFullScreenWindow(); screen.backingScaleFactor = 2; Kept.viewers[0].window = screen
    ct.followBackingScale(2); ct.resize(to: 1700); together(ct, pet, "full screen on a denser screen")
}

// Reset Image of a turned pair.
do {
    let (ct, pet) = pair()
    ct.scaleToFit(); ct.rotation = 90; ct.viewer!.propagateSettings(); together(ct, pet, "turned by hand")
    ResetCommand(viewer: Kept.viewers[0]).resetImage()
    check(ct.rotation == 0 && pet.rotation == 0, "reset, the PET is still turned"); together(ct, pet, "reset")
}

// Two studies fused by the user: they start on one place of the patient whatever the framing of each window. The image
// underneath then carries the series over it, whatever moves it, and only a pan in that one's own window shifts the two.
// The same within a study with the pan kept to each viewer, which is about windows side by side.
for (study, panKept, zoomKept, off) in [("1.3", false, false, false), ("1.3", true, false, false), ("1.3", false, true, false), ("1.3", false, false, true), ("1.2", true, false, false), ("1.2", false, false, true)] {
    (ViewerSettingsPropagator.preferences.copiesPan, ViewerSettingsPropagator.preferences.copiesZoom, ViewerSettingsPropagator.preferences.propagates) = (!panKept, !zoomKept, !off)
    for (main, turn, xFlipped, yFlipped) in [(0, Float(0), false, false), (1, 0, false, false), (0, 90, true, false), (1, 35, false, true), (0, 180, true, true)] {
        let what = "study \(study), pan kept \(panKept), zoom kept \(zoomKept), off \(off), main \(main), turned \(turn)"
        let (ct, pet) = pair()
        Kept.viewers[1].study = study; Kept.viewers[main].window!.isMainWindow = true
        openingFit(ct, pet); (ct.origin.x, pet.origin.x) = (-30, 65)
        for view in [ct, pet] { (view.viewport.xFlipped, view.viewport.yFlipped, view.rotation) = (xFlipped, yFlipped, turn) }
        ViewerFusedPair.frame(with: Kept.viewers[0], fresh: true, starts: true)
        together(ct, pet, "fused, \(what)")
        func carried(_ message: String, _ change: () -> Void) {
            let before = (ct.place(at: .zero), shift(ct, pet))
            change()
            keeps(before.1, ct, pet, "\(message), \(what)")
            check(ct.place(at: .zero) != before.0, "\(message) moved nothing, \(what)")
        }
        for _ in 0..<2 {
            carried("a pan of the CT") { pan(ct, 120, -75) }
            carried("a zoom of the CT") { zoom(ct, by: 1.4) }
            carried("a zoom of the PET") { zoom(pet, by: 0.8, at: CGPoint(x: -90, y: 50)) }
            carried("a jump of the CT") { ct.origin = NSPoint(x: -88, y: 41); ViewerFusedPair.frame(with: Kept.viewers[0], fresh: false, leads: true) }
            carried("a jump of the PET") { pet.origin = NSPoint(x: 200, y: -60); ViewerFusedPair.frame(with: Kept.viewers[1], fresh: false, leads: true) }
            carried("a turn of the CT") { ct.rotation += 20; pan(ct, 9, 0) }
            carried("the CT resized") { ct.resize(to: ct.frame.width * 0.9); pan(ct, 5, 5) }
            carried("the PET resized") { pet.resize(to: pet.frame.width * 1.1); pan(ct, 5, 5) }
            carried("a fit") { pan(ct, 60, 60); ct.scaleToFit() }
            // His own adjustment, in the window of the PET, and as long as he does not make another.
            let (image, former) = (ct.viewport, shift(ct, pet)), by = 25.0
            pan(pet, by, -by)
            check(ct.viewport == image, "the shift made by hand moved the CT, \(what)")
            let now = shift(ct, pet), millimetres = hypot(by, by) * pet.curDCM!.spacing / Double(pet.scaleValue)
            check(abs(hypot(now.x - former.x, now.y - former.y) - millimetres) < 0.02, "a pan of the PET is \(former), then \(now), \(what)")
        }
        // A workspace puts each of the two where it was: what is between them is the shift.
        pet.origin.x += 33; let restored = shift(ct, pet)
        ViewerFusedPair.frame(with: Kept.viewers[0], fresh: false, baseLeads: true, takesShown: true); keeps(restored, ct, pet, "restored, \(what)")
        carried("a pan after it was restored") { pan(ct, -70, 20) }
        // Asked for again, it starts in place.
        ViewerFusedPair.frame(with: Kept.viewers[0], fresh: true, starts: true); together(ct, pet, "fused again, \(what)")
    }
}
(ViewerSettingsPropagator.preferences.copiesPan, ViewerSettingsPropagator.preferences.copiesZoom, ViewerSettingsPropagator.preferences.propagates) = (true, true, true)

// Within a study the pan goes on between the two by default, from either window.
do {
    let (ct, pet) = pair()
    ct.scaleToFit(); let place = ct.place(at: .zero)
    pan(pet, 40, 10); together(ct, pet, "the PET panned")
    check(ct.place(at: .zero) != place, "a pan of the PET leaves the CT")
}

// Two windows that are not fused keep each its framing, and so does one that closes.
do {
    let (ct, pet) = pair(fused: false)
    openingFit(ct, pet)
    ct.resize(to: 425); ViewerFusedPair.frame(with: Kept.viewers[1], fresh: true, baseLeads: true)
    check(pet.scaleValue == 6.0062, "a series that is not fused was framed as another")
    let (one, over) = pair()
    openingFit(one, over); Kept.viewers[0].horos_windowWillClose = true
    ViewerFusedPair.frame(with: Kept.viewers[1], fresh: true, baseLeads: true)
    check(over.scaleValue == 6.0062, "a window that closes framed another")
}
'''.replace('VIEWCODE', view_code).replace('APPLY', apply).replace('RESET', reset).replace('FRAMING', framing).replace('TILED    }', TILED + '    }')

with tempfile.TemporaryDirectory() as work:
    try:
        probe = isix_modules.module_driver('IsiXImaging', PROGRAM, Path(work) / 'probe', ['-suppress-warnings'])
    except subprocess.CalledProcessError as error:
        sys.exit('FAIL: the probe does not build:\n' + (error.stderr or '')[-5000:])
    ran = subprocess.run([str(probe)], capture_output=True, text=True, timeout=60)
    if ran.returncode:
        sys.exit(ran.stderr or f'FAIL: the probe stopped with {ran.returncode}')
print('PASS: the fused series keeps the size and the place of the image under it when the windows are fitted, resized and restored')
