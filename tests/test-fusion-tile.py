#!/usr/bin/env python3
"""A fused series in a tiled window: the viewer under it draws the current tile.

A 2D viewer draws the series fused over it through one image view of the fused
viewer, chosen as the fusion starts. In a tiled window only the current view
follows the synchronization; the others show the image of their place in the
tiling. A click on another tile left the first viewer with the former one, and
the PET over the CT was one or more slices away, with nothing to say so. Going
back to one image per window left it with a view taken out of the window, which
follows nothing.

Compiled as they stand: the fusion's part for the tile of the fused series
(ViewerFusion.swift), what a viewer does when its current view or its tiling
changes (ViewerSessionGraph+ViewerLife.swift) and the change of the tiling
(SeriesView.swift). The viewers, their views and the synchronization between
them are doubles which keep the rules of DCMView: the current or key view alone
follows, the other tiles show the images beside it, a view too far from the
other's plane is said to be out of its reach only by the view it is fused with.

The negative control runs too: with nobody told of the new view, the probe must
find the PET some slices away.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)


def method(name, signature):
    text = (SOURCES / name).read_text(encoding='utf-8')
    start = text.index(signature)
    return '    ' + text[start:text.index('\n    }\n', start) + 7]


fusion = (SOURCES / 'ViewerFusion.swift').read_text(encoding='utf-8')
start = fusion.index('    // MARK: - The tile of the fused series\n')
tile = fusion[start:fusion.index('\n    // MARK: - ', start + 1)]
life = method('ViewerSessionGraph+ViewerLife.swift', 'func currentImageViewDidChange(to view: DCMView?)') + \
    method('ViewerSessionGraph+ViewerLife.swift', 'func imageTilingDidChange()')
tiling = method('SeriesView.swift', 'public func setImageViewMatrix(forRows rows: Int32, columns: Int32, rescale: Bool)').replace('public ', '')

PROBE = r'''
import CoreGraphics
import Foundation

let former = CommandLine.arguments.contains("former")
var failures: Int32 = 0
func check(_ condition: Bool, _ message: String) {
    if !condition { failures += 1; FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8)) }
}

class NSResponder: NSObject {}
final class DCMPixes {}
@objc protocol SeriesViewTilingController { @objc(setUpdateTilingViewsValue:) func setUpdateTilingViewsValue(_ v: Bool) }

final class Window: NSObject {
    weak var windowController: ViewerController?
    var isVisible = true
    func orderOut(_ sender: Any?) { isVisible = false }
    func makeKeyAndOrderFront(_ sender: Any?) { isVisible = true }
    func makeFirstResponder(_ responder: NSResponder?) { (responder as? DCMView)?.becomeFirstResponder() }
}

/// An image view: image i of its series lies at the plane i.
final class DCMView: NSResponder {
    var tag = 0, rows: Int32 = 1, columns: Int32 = 1, images = 0, curImage = 0
    weak var window: Window?
    var isKeyView = false, copysettingsinseries = true, syncImpossible = false, eraserFlag = false
    var blending: DCMView?
    var blendingMode = 0 { didSet { blending?.alpha = "\(blendingMode) \(blendingFactor)" } }
    private(set) var blendingFactor: Float = 0
    var alpha = "none", factorsSet = 0
    init(frame: NSRect, imageRows: Int32, imageColumns: Int32) { rows = imageRows; columns = imageColumns }
    func setCOPYSETTINGSINSERIESdirectly(_ v: Bool) { copysettingsinseries = v }
    func setRows(_ r: Int32, columns c: Int32) { rows = r; columns = c }
    func setBlendingFactor(_ f: Float) { blendingFactor = f; factorsSet += 1; blending?.alpha = "\(blendingMode) \(f)" }
    func removeFromSuperview() { window = nil }
    func prepareToRelease() {}
    var viewer: ViewerController? { window?.windowController }

    func becomeFirstResponder() {
        for case let view as DCMView in viewer?.horos_seriesView?.imageViews() ?? [] { view.isKeyView = false }
        isKeyView = true
        updateTilingViews()
    }
    /// The notification of the current image, which the viewer and the other tiles take.
    func updateTilingViews() {
        guard let viewer, window?.isVisible == true, !viewer.updating else { return }
        viewer.updating = true
        viewer.sessionGraph.currentImageViewDidChange(to: self)
        for case let view as DCMView in viewer.horos_seriesView?.imageViews() ?? [] { view.setImageParamatersFrom(self) }
        viewer.updating = false
    }
    @objc(setImageParamatersFromView:) func setImageParamatersFrom(_ other: DCMView!) {
        if other !== self { curImage = other.curImage + tag - other.tag }
    }
    /// The sync message of `other`, on the plane `plane`.
    func sync(from other: DCMView, plane: Int) {
        if window != nil, isKeyView || viewer?.horos_imageView === self {
            if other === blending || self === other.blending { syncImpossible = false; other.syncImpossible = false }
            if plane > images - 1 + 2, other === blending || self === other.blending { syncImpossible = true; other.syncImpossible = true }
            curImage = min(plane, images - 1)
            updateTilingViews()
        }
    }
}

final class SeriesView: NSObject {
    var imageRowsValue: Int32 = 1, imageColumnsValue: Int32 = 1
    var imageViewsStorage: NSMutableArray? = NSMutableArray()
    var window: Window?, bounds = NSRect.zero, needsDisplay = false
    var dcmPixList: DCMPixes?, dcmFilesList: DCMPixes?, dcmRoiList: DCMPixes?, listType: CChar = 0
    var images = 0
    func imageViews() -> NSMutableArray! { imageViewsStorage }
    func addSubview(_ view: DCMView) { view.window = window; view.images = images; imageViewsStorage?.add(view) }
    func resizeSubviews(withOldSize size: NSSize) {}
    func dcmViewSetPixels(_ v: DCMView, _ p: DCMPixes?, files: DCMPixes?, rois: DCMPixes?, firstImage: Int, level: CChar, reset: Bool) {}
    func setBlendingFactor(_ value: Float) { for case let view as DCMView in imageViewsStorage ?? [] { view.setBlendingFactor(value) } }
    func setBlendingMode(_ value: Int32) { for case let view as DCMView in imageViewsStorage ?? [] { view.blendingMode = Int(value) } }
TILING
}

struct Kept { weak var value: ViewerController?; func holds(_ v: ViewerController) -> Bool { value === v } }
final class ViewerRegistry { var aliveViewers: [ViewerController] = [] }
let registry = ViewerRegistry(), nobody = ViewerRegistry()
enum ViewerBoneRemoval { static func updateButton(in viewer: ViewerController) {} }

final class ViewerController: NSObject {
    let window: Window? = Window()
    var horos_imageView: DCMView?, horos_seriesView: SeriesView?
    var _blendingController = Kept()
    var updating = false
    var sessionGraph: ViewerSessionGraph! { ViewerSessionGraph(self) }
    var fusion: ViewerFusion { ViewerFusion(self, former ? nobody : registry) }
    @objc(setUpdateTilingViewsValue:) func setUpdateTilingViewsValue(_ v: Bool) { updating = v }
    init(images: Int, rows: Int32 = 1, columns: Int32 = 1) {
        super.init()
        window?.windowController = self
        let series = SeriesView()
        series.window = window; series.images = images
        let first = DCMView(frame: .zero, imageRows: 1, imageColumns: 1)
        series.addSubview(first)
        horos_seriesView = series; horos_imageView = first; first.isKeyView = true
        registry.aliveViewers.append(self)
        tile(rows, columns)
    }
    var views: [DCMView] { horos_seriesView?.imageViews() as? [DCMView] ?? [] }
    func tile(_ rows: Int32, _ columns: Int32) {
        horos_seriesView?.setImageViewMatrix(forRows: rows, columns: columns, rescale: true)
        horos_imageView?.updateTilingViews()
    }
    /// As -ActivateBlending: leaves it.
    func fuse(_ other: ViewerController, mode: Int, factor: Float) {
        _blendingController.value = other
        for view in views { view.blending = other.horos_imageView; view.blendingMode = mode; view.setBlendingFactor(factor) }
    }
    /// Shows the plane, and the fused view is told, as sync: does.
    func scroll(to plane: Int) {
        horos_imageView?.curImage = plane
        horos_imageView?.updateTilingViews()
        for other in registry.aliveViewers where other !== self { other.views.forEach { $0.sync(from: horos_imageView!, plane: plane) } }
    }
}

// The lock between studies goes to the new tile: test-viewer-navigation-equivalence.py.
final class ViewerSyncState { func moveLock(from former: DCMView?, to view: DCMView?) {} }
final class ProcessGraph { let viewerSync = ViewerSyncState() }

final class ViewerSessionGraph {
    let processGraph = ProcessGraph()
    let viewer: ViewerController?
    init(_ viewer: ViewerController) { self.viewer = viewer }
LIFE
}
/// The flips of the pair, and its place and picture: test-fused-flips-together.py and test-fused-layer-follows-change.py.
enum ViewerFusedPair {
    static var settled: DCMView?
    static func settleFlips(of view: DCMView) { settled = view }
    static func checkLayers(of viewer: ViewerController) {}
    static func place(with viewer: ViewerController) {}
}
final class ViewerFusion {
    let viewer: ViewerController, registry: ViewerRegistry
    init(_ viewer: ViewerController, _ registry: ViewerRegistry) { self.viewer = viewer; self.registry = registry }
TILE
}

// The PET in 2 x 2 fused over the CT: a click on each tile.
let ct = ViewerController(images: 40), pet = ViewerController(images: 30, rows: 2, columns: 2)
let otherCT = ViewerController(images: 40), otherPET = ViewerController(images: 40)
ct.fuse(pet, mode: 2, factor: 64)
otherCT.fuse(otherPET, mode: 1, factor: -32)
let plain = ViewerController(images: 40)
for index in [0, 3, 1, 2, 0] {
    pet.window?.makeFirstResponder(pet.views[index])
    let drawn = ct.horos_imageView?.blending
    check(drawn === pet.views[index] && drawn === pet.horos_imageView, "after a click on tile \(index + 1) another tile is drawn over the CT")
    check(ViewerFusedPair.settled === pet.views[index], "tile \(index + 1) is not flipped as the CT it is drawn over")
    check(drawn?.alpha == "2 64.0", "tile \(index + 1) is drawn with the opacity \(drawn?.alpha ?? "")")
    for plane in [12, 20] {
        ct.scroll(to: plane)
        check(ct.horos_imageView?.blending?.curImage == plane, "tile \(index + 1): the PET over plane \(plane) of the CT is that of plane \(ct.horos_imageView?.blending?.curImage ?? -1)")
        check(ct.horos_imageView?.syncImpossible == false, "tile \(index + 1): the PET is hidden inside its coverage")
    }
    // Past the end of the PET the layer goes, and comes back.
    ct.scroll(to: 38)
    check(ct.horos_imageView?.syncImpossible == true, "tile \(index + 1): the PET is drawn outside its coverage")
    ct.scroll(to: 15)
    check(ct.horos_imageView?.syncImpossible == false && ct.horos_imageView?.blending?.curImage == 15, "tile \(index + 1): the PET does not come back")
}

// The same view again: the fusion is not set again at each zoom and pan.
let set = ct.horos_imageView?.factorsSet
pet.horos_imageView?.updateTilingViews()
check(ct.horos_imageView?.factorsSet == set, "the fusion is set again although the view is the same")

// Fused with the fourth tile current, then one image per window.
pet.window?.makeFirstResponder(pet.views[3])
ct.fuse(pet, mode: 3, factor: 100)
pet.tile(1, 1)
check(pet.views.count == 1 && pet.horos_imageView === pet.views[0], "the current view of the viewer is one taken out of the window")
check(ct.horos_imageView?.blending === pet.views[0] && pet.views[0].alpha == "3 100.0", "the CT keeps a view taken out of the window")
ct.scroll(to: 22)
check(ct.horos_imageView?.blending?.curImage == 22, "after the tiling is undone, the PET no longer follows the CT")

// The current view stays when it is among those left.
pet.tile(2, 2)
pet.window?.makeFirstResponder(pet.views[1])
pet.tile(1, 2)
check(pet.views.count == 2 && pet.views.contains { $0 === pet.horos_imageView } && ct.horos_imageView?.blending === pet.horos_imageView, "a smaller tiling separated the fusion from the current view")

// Tiles added while the brush erases erase too, and paint while it paints.
let brushed = ViewerController(images: 40)
brushed.views[0].eraserFlag = true
brushed.tile(1, 2)
check(brushed.views.count == 2 && brushed.views.allSatisfy(\.eraserFlag), "a tile added while the brush erases paints")
brushed.views.forEach { $0.eraserFlag = false }
brushed.tile(2, 2)
check(brushed.views.count == 4 && !brushed.views.contains(where: \.eraserFlag), "a tile added while the brush paints erases")

// The other viewers keep what they draw.
check(otherCT.horos_imageView?.blending === otherPET.horos_imageView && otherPET.horos_imageView?.alpha == "1 -32.0", "the fusion of another pair changed")
check(plain.horos_imageView?.blending == nil && pet.horos_imageView?.blending == nil, "a viewer that is not fused draws a fused series")
exit(failures == 0 ? 0 : 1)
'''.replace('TILING\n', tiling + '\n').replace('LIFE\n', life + '\n').replace('TILE\n', tile + '\n')

with tempfile.TemporaryDirectory() as work:
    source, binary = Path(work) / 'main.swift', Path(work) / 'probe'
    source.write_text(PROBE, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(source), '-o', str(binary)],
                           capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the probe does not build:\n' + built.stderr[-4000:])
    ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
    if ran.returncode:
        sys.exit(ran.stderr or 'FAIL: the probe stopped with %d' % ran.returncode)
    control = subprocess.run([str(binary), 'former'], capture_output=True, text=True, timeout=60)
    if control.returncode != 1 or 'the PET over plane 12 of the CT is that of plane 9' not in control.stderr \
            or 'the CT keeps a view taken out of the window' not in control.stderr:
        sys.exit('FAIL: the control found nothing in the former fusion:\n' + control.stderr)
print('PASS: a fused series is drawn from the current tile of its window, with the factor and mode of the fusion, also after the tiling shrinks')
