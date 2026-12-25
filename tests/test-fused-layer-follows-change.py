#!/usr/bin/env python3
"""The layer of a fused series is the picture its view has now, of the slice it is at.

The view under a fusion draws the other one's image, with its zoom, window and
colours. When only the fused view changed, back from full screen for one,
nothing redrew the view under it: the former picture stayed on screen. And the
fused view could be another one than the user chose: a tile drawn for the first
time restored its presentation, which was announced as a change and made it the
current view of its window; the tile left when the tiling was undone showed its
own slice, and the two series were not put on one place again.

Compiled as they stand: what a change of one of the two does to the other and
the check of the layer (ViewerFusedPair.swift), what every change of a view goes
through (-updateTilingViews, DCMView+Viewer.swift), the first drawing of a tile
(DCMView+Geometry.swift), the tile of the fused series (ViewerFusion.swift), the
current view and the tiling of a window (ViewerSessionGraph+ViewerLife.swift,
SeriesView.swift). The views are doubles that keep what they drew last, and are
drawn again only when they are marked. The former behaviour runs too, and has to
fail at each of the faults.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

SOURCES = Path(__file__).resolve().parents[1] / 'Horos/Sources'


def text(name):
    return (SOURCES / name).read_text(encoding='utf-8')


def method(name, signature):
    source = text(name)
    start = source.index('    ' + signature)
    return source[start:source.index('\n    }\n', start) + 7]


def section(name, title):
    source = text(name)
    start = source.index('    // MARK: - ' + title + '\n')
    return source[start:source.index('\n    // MARK: - ', start + 1)]


# A slice shown without a message, and the end of full screen, tell the pair.
follow_up = text('ViewerLesionFollowUp.swift')
for shown in ('viewer.imageView()?.setIndex(index)', 'viewer.imageView()?.setIndex(location.slice)'):
    after = follow_up[follow_up.index(shown):]
    assert 'ViewerFusedPair.place(with:viewer,leads:true)' in after[:after.index('\n        }\n') if '(index)' in shown else 400], shown
assert 'ViewerFusedPair.checkLayers(of: viewer)' in method('FullScreenSession.swift', 'func toggle() {')

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

pair = section('ViewerFusedPair.swift', 'A change of one of the two') + '\n' + ''.join(
    method('ViewerFusedPair.swift', signature) for signature in
    ('func checkLayer() {', 'private static func bases(under overlay: DCMView)', 'private static func isAlone('))
hook = 'if self.is2DViewer() { ViewerFusedPair.followChange(of: self) }'
told = method('DCMView+Viewer.swift', 'public dynamic func updateTilingViews() {')
assert hook in told
told = told.replace(hook, 'if !former { ViewerFusedPair.followChange(of: self) }')
first = method('DCMView+Geometry.swift', 'public dynamic func updatePresentationStateFromSeries() {')
assert 'guard self.is2DViewer(), let viewer' in first
first = first.replace('guard self.is2DViewer(), let viewer', 'guard !former, let viewer')
life = method('ViewerSessionGraph+ViewerLife.swift', 'func currentImageViewDidChange(to view: DCMView?)') + \
    method('ViewerSessionGraph+ViewerLife.swift', 'func imageTilingDidChange()').replace(
        'ViewerFusedPair.place(with: viewer)', 'if !former { ViewerFusedPair.place(with: viewer) }')
assert 'if !former' in life
tiling = method('SeriesView.swift', 'public func setImageViewMatrix(forRows rows: Int32, columns: Int32, rescale: Bool)').replace('public ', '')

PROBE = r'''
import AppKit

let former = CommandLine.arguments.contains("former")
var failures: Int32 = 0
func check(_ condition: Bool, _ message: String) {
    if !condition { failures += 1; FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8)) }
}

enum FusedPairSync { static func drawsLayer(distance: Float, sliceInterval: Float) -> Bool { distance <= 2 * sliceInterval } }
enum ViewerPreferences { static let copySettings = "COPYSETTINGS" }
final class TemporaryPreferenceHolds {
    static let standard = TemporaryPreferenceHolds()
    var owner: AnyObject?
    func isHeld(_ key: String, by owner: AnyObject) -> Bool { self.owner === owner }
}
struct Picture: Equatable { var image: Int, scale: Float, colours: String }
var front: ViewerController?

final class DCMView: NSResponder {
    var tag = 0, rows: Int32 = 1, columns: Int32 = 1, count = 0
    weak var window: Window?, superview: SeriesView?
    var isKeyView = false, copysettingsinseries = true, eraserFlag = false, horos_COPYSETTINGSINSERIES = true
    var horos_syncOnLocationImpossible = false, horos_avoidRecursiveSync: Int32 = 0, blending: DCMView?
    var blendingMode = 0, blendingFactor: Float = 0
    var picture = Picture(image: 0, scale: 1, colours: "grey")
    var needsDisplay = true, wasDrawn = false, layer: Picture?
    var horos_firstTimeDisplay: Bool { wasDrawn }
    /// The zoom saved with the series, given back at the first drawing.
    var saved: Float?
    init(frame: NSRect, imageRows: Int32, imageColumns: Int32) { rows = imageRows; columns = imageColumns; super.init() }
    required init?(coder: NSCoder) { nil }
    func setCOPYSETTINGSINSERIESdirectly(_ v: Bool) {}
    func setRows(_ r: Int32, columns c: Int32) { rows = r; columns = c }
    func setBlendingFactor(_ f: Float) { blendingFactor = f }
    func removeFromSuperview() { window = nil }
    func prepareToRelease() {}
    func refreshFusedPixelUnderMouse() {}
    func syncSliceInterval() -> Float { 5 }
    func setSyncOnLocationImpossible(_ v: Bool) { horos_syncOnLocationImpossible = v }
    func is2DViewer() -> Bool { true }
    var viewer: ViewerController? { window?.windowController }
    func windowController() -> Any? { viewer }
    var horos_curImage: Int { picture.image }
    /// What the setters of the view do.
    func change(_ body: (inout Picture) -> Void) {
        let before = picture
        body(&picture)
        if picture != before { updateTilingViews(); needsDisplay = true }
    }
    func setIndex(_ i: Int) { change { $0.image = min(max(i, 0), count - 1) } }
    override func becomeFirstResponder() -> Bool {
        for view in viewer?.views ?? [] { view.isKeyView = false }
        isKeyView = true
        updateTilingViews()
        tell()
        return true
    }
    /// The message to the other windows, which the current or key view of each hears.
    func tell() { for other in shared.aliveViewers where other !== viewer { other.horos_imageView?.hearSync(of: self, posted: true) } }
    func hearSync(of other: DCMView) { hearSync(of: other, posted: false) }
    func hearSync(of other: DCMView, posted: Bool) {
        horos_avoidRecursiveSync += 1
        if blending === other || other.blending === self {
            if other.blending === self || front === other.viewer { setIndex(other.picture.image) }
            ViewerFusedPair(self, hearing: other)?.checkLayer()
        }
        horos_avoidRecursiveSync -= 1
    }
    @objc(setImageParamatersFromView:) func setImageParamatersFrom(_ other: DCMView!) {
        guard other !== self else { return }
        change { $0 = Picture(image: min(max(other.picture.image + tag - other.tag, 0), count - 1), scale: other.picture.scale, colours: other.picture.colours) }
        blending = other.blending
    }
    /// The flips are written whatever they were, and announced.
    func updatePresentationState(fromSeriesOnlyImageLevel onlyImage: Bool) {
        if wasDrawn, let saved { picture.scale = saved }
        updateTilingViews()
    }
    func draw() {
        if !wasDrawn { wasDrawn = true; updatePresentationStateFromSeries() }
        needsDisplay = false
        layer = horos_syncOnLocationImpossible ? nil : blending?.picture
    }
TOLD
FIRST}
struct Messages {
    let viewer: ViewerController
    func viewerUpdateTilingViewsValue() -> Bool { viewer.updating }
    func viewerSetUpdateTilingViewsValue(_ v: Bool) { viewer.updating = v }
}
func viewerMessages(_ controller: Any?) -> Messages? { (controller as? ViewerController).map(Messages.init) }
extension Notification.Name { static let OsirixDCMUpdateCurrentImage = Notification.Name("current") }
func inputPost(_ name: Notification.Name, object: DCMView, userInfo: NSDictionary) {
    object.viewer?.sessionGraph.currentImageViewDidChange(to: object)
    for view in object.viewer?.views ?? [] { view.setImageParamatersFrom(object) }
}

@objc protocol SeriesViewTilingController { @objc(setUpdateTilingViewsValue:) func setUpdateTilingViewsValue(_ v: Bool) }
final class Window: NSObject {
    weak var windowController: ViewerController?
    var isVisible = true
    func orderOut(_ sender: Any?) { isVisible = false }
    /// The application is in the background: no window becomes the main one, and none is told of it.
    func makeKeyAndOrderFront(_ sender: Any?) { isVisible = true }
    var first: NSResponder?
    func makeFirstResponder(_ responder: NSResponder?) { if responder !== first { first = responder; _ = responder?.becomeFirstResponder() } }
}
final class SeriesView: NSObject {
    var imageRowsValue: Int32 = 1, imageColumnsValue: Int32 = 1, imageViewsStorage: NSMutableArray? = NSMutableArray()
    var window: Window?, bounds = NSRect.zero, needsDisplay = false, listType: CChar = 0, dcmPixList: NSObject?, dcmFilesList: NSObject?, dcmRoiList: NSObject?
    func imageViews() -> NSMutableArray! { imageViewsStorage }
    func addSubview(_ view: DCMView) { view.window = window; view.superview = self; view.count = 12; imageViewsStorage?.add(view) }
    func resizeSubviews(withOldSize size: NSSize) {}
    func dcmViewSetPixels(_ v: DCMView, _ p: NSObject?, files: NSObject?, rois: NSObject?, firstImage: Int, level: CChar, reset: Bool) {}
    func setBlendingFactor(_ value: Float) { for case let view as DCMView in imageViewsStorage ?? [] { view.setBlendingFactor(value) } }
    func setBlendingMode(_ value: Int32) { for case let view as DCMView in imageViewsStorage ?? [] { view.blendingMode = Int(value) } }
TILING}
struct Kept { weak var value: ViewerController?; func holds(_ v: ViewerController) -> Bool { value === v } }
final class ViewerRegistry { var aliveViewers: [ViewerController] = [] }
let shared = ViewerRegistry()
enum ViewerBoneRemoval { static func updateButton(in viewer: ViewerController) {} }
final class ViewerSyncState { func moveLock(from former: DCMView?, to view: DCMView?) {} }
final class ProcessGraph { let viewerSync = ViewerSyncState() }
final class ViewerSessionGraph {
    let processGraph = ProcessGraph(), registry = shared, viewer: ViewerController?
    init(_ viewer: ViewerController) { self.viewer = viewer }
LIFE}
final class ViewerFusion {
    let viewer: ViewerController, registry = shared
    init(_ viewer: ViewerController) { self.viewer = viewer }
TILE
}
final class ViewerController: NSObject {
    let window: Window? = Window()
    var horos_imageView: DCMView?, horos_seriesView: SeriesView?, _blendingController = Kept(), updating = false, horos_windowWillClose = false
    var sessionGraph: ViewerSessionGraph! { ViewerSessionGraph(self) }
    var fusion: ViewerFusion { ViewerFusion(self) }
    var views: [DCMView] { horos_seriesView?.imageViews() as? [DCMView] ?? [] }
    func imageView() -> DCMView? { horos_imageView }
    func updateTilingViewsValue() -> Bool { updating }
    @objc(setUpdateTilingViewsValue:) func setUpdateTilingViewsValue(_ v: Bool) { updating = v }
    override init() {
        super.init()
        window?.windowController = self
        let series = SeriesView(), view = DCMView(frame: .zero, imageRows: 1, imageColumns: 1)
        series.window = window; series.addSubview(view)
        (horos_seriesView, horos_imageView, view.isKeyView, window!.first) = (series, view, true, view)
        shared.aliveViewers.append(self)
    }
    func tile(_ rows: Int32, _ columns: Int32) {
        horos_seriesView?.setImageViewMatrix(forRows: rows, columns: columns, rescale: true)
        horos_imageView?.updateTilingViews()
    }
}
struct ViewerFusedPair {
    enum Receiver { case base, overlay }
    let base: DCMView, overlay: DCMView
    init?(_ view: DCMView, hearing other: DCMView?) {
        guard let other else { return nil }
        if view.blending === other { (base, overlay) = (view, other) } else if other.blending === view { (base, overlay) = (other, view) } else { return nil }
    }
    let follows = true, comparesPlanes = true
    var isOverlayAlone: Bool { overlay.viewer.map { Self.isAlone($0) } ?? false }
    var distance: Float { Float(abs(base.picture.image - overlay.picture.image) * 5) }
    static func settleFlips(of view: DCMView) {}
PAIR}

/// The CT with the PET over it, both at image 5 and drawn.
func pair() -> (ct: ViewerController, pet: ViewerController) {
    shared.aliveViewers = []
    let ct = ViewerController(), pet = ViewerController()
    ct._blendingController.value = pet
    ct.horos_imageView!.blending = pet.horos_imageView
    front = pet
    kept = [ct, pet]
    for viewer in [ct, pet] { viewer.horos_imageView!.picture.image = 5 }
    show()
    return (ct, pet)
}
var kept: [ViewerController] = []
/// The run loop draws what was marked, in visible windows.
func show() { for _ in 0..<3 { for viewer in shared.aliveViewers where viewer.window!.isVisible { for view in viewer.views where view.needsDisplay { view.draw() } } } }
func drawn(_ ct: ViewerController, _ pet: ViewerController, _ message: String) {
    show()
    let under = ct.horos_imageView!
    check(under.layer == pet.horos_imageView!.picture, "\(message): the CT draws \(under.layer.map { "\($0)" } ?? "no PET") and the PET is \(pet.horos_imageView!.picture)")
    check(under.layer?.image == under.picture.image, "\(message): the PET of slice \(under.layer?.image ?? -1) is over slice \(under.picture.image)")
}

// Only the fused view changes: its zoom, its colours.
do {
    let (ct, pet) = pair()
    drawn(ct, pet, "fused")
    pet.horos_imageView!.change { $0.scale = 4 }; drawn(ct, pet, "another zoom of the PET")
    pet.updating = true; pet.horos_imageView!.change { $0.scale = 2 }; pet.updating = false
    drawn(ct, pet, "a zoom made by the application")
    pet.horos_imageView!.change { $0.colours = "hot" }; drawn(ct, pet, "other colours of the PET")
}
// Full screen, the PET has a framing of its own: no layer until it is back.
do {
    let (ct, pet) = pair()
    TemporaryPreferenceHolds.standard.owner = pet
    pet.horos_imageView!.change { $0.scale = 9 }; show()
    check(ct.horos_imageView!.layer == nil, "full screen: the PET is drawn over the CT at the size of the screen")
    pet.horos_imageView!.change { $0.scale = 1 }
    TemporaryPreferenceHolds.standard.owner = nil
    if !former { ViewerFusedPair.checkLayers(of: pet) }
    drawn(ct, pet, "back from full screen")
}
// The tiles of the PET are drawn for the first time: the one in use stays.
do {
    let (ct, pet) = pair()
    pet.tile(2, 2); show()
    check(pet.horos_imageView === pet.views[0], "tiled: a tile nobody chose is the current view")
    drawn(ct, pet, "the PET tiled")
    check(pet.views.map(\.picture.image) == [5, 6, 7, 8], "tiled: the tiles show \(pet.views.map(\.picture.image))")
    pet.tile(1, 1); drawn(ct, pet, "the tiling undone")
    // With another tile chosen, which the CT followed.
    pet.tile(2, 2); show(); pet.window!.makeFirstResponder(pet.views[3]); drawn(ct, pet, "another tile chosen")
    check(ct.horos_imageView!.picture.image == 8, "the CT did not follow the tile chosen")
    front = ct
    pet.tile(1, 1); drawn(ct, pet, "the tiling undone after another tile was chosen")
}
// Tiled before anything is drawn, and another tile drawn first: the zoom saved with the series is not lost to the one in use.
do {
    let (_, pet) = pair()
    pet.tile(2, 2)
    for view in pet.views { (view.wasDrawn, view.saved, view.picture.scale, view.needsDisplay) = (false, 3, 1, true) }
    pet.views[2].draw()
    check(pet.views[2].picture.scale == 3, "a tile drawn before the one in use took its zoom: \(pet.views[2].picture.scale)")
    pet.views[0].draw(); show()
    check(pet.views.allSatisfy { $0.picture.scale == 3 } && pet.horos_imageView === pet.views[0], "the tiles are at \(pet.views.map(\.picture.scale))")
}
// The same in the window of the CT.
do {
    let (ct, pet) = pair()
    front = ct
    ct.tile(2, 2); drawn(ct, pet, "the CT tiled")
    ct.window!.makeFirstResponder(ct.views[2]); show(); front = pet
    ct.tile(1, 1); drawn(ct, pet, "the tiling of the CT undone")
}
// A slice shown without a message: the layer goes, and comes back once the pair is on one place.
do {
    let (ct, pet) = pair()
    ct.horos_imageView!.setIndex(9); show()
    check(ct.horos_imageView!.layer == nil, "a jump of the CT keeps the PET of another slice")
    if !former { ViewerFusedPair.place(with: ct, leads: true) }
    drawn(ct, pet, "after a jump of the CT")
    pet.horos_imageView!.setIndex(2)
    if !former { ViewerFusedPair.place(with: pet, leads: true) }
    drawn(ct, pet, "after a jump of the PET")
    check(ct.horos_imageView!.picture.image == 2, "the CT did not go where the PET is")
}
exit(failures == 0 ? 0 : 1)
'''
for name, code in (('TOLD', told), ('FIRST', first), ('TILING', tiling), ('LIFE', life), ('TILE', section('ViewerFusion.swift', 'The tile of the fused series')),
                   ('PAIR', pair)):
    PROBE = PROBE.replace('\n' + name + ('\n' if name in ('TOLD', 'TILE') else '}'), '\n' + code + ('\n' if name in ('TOLD', 'TILE') else '}'), 1)

FORMER = ('another zoom of the PET: the CT draws', 'a zoom made by the application: the CT draws', 'full screen: the PET is drawn over the CT',
          'tiled: a tile nobody chose is the current view', 'the PET tiled: the CT draws no PET',
          'the tiling undone after another tile was chosen: the PET of slice', 'a jump of the CT keeps the PET of another slice')

with tempfile.TemporaryDirectory() as work:
    source, binary = Path(work) / 'main.swift', Path(work) / 'probe'
    source.write_text(PROBE, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(source), '-o', str(binary)], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe does not build:\n' + built.stderr[-5000:])
    ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
    if ran.returncode:
        sys.exit(ran.stderr or f'FAIL: the probe stopped with {ran.returncode}')
    control = subprocess.run([str(binary), 'former'], capture_output=True, text=True, timeout=60)
    missing = [fault for fault in FORMER if fault not in control.stderr]
    if control.returncode != 1 or missing:
        sys.exit('FAIL: the former behaviour passes: ' + '; '.join(missing) + '\n' + control.stderr)
print('PASS: the view under a fusion draws the fused one as it is now, on its slice, after a zoom, full screen, the tiling and a jump')
