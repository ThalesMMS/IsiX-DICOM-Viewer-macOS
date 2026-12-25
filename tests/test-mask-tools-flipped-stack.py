#!/usr/bin/env python3
"""The tools of the Masks panel outlive the flip of the viewer's stack.

A 3D window opened on a descending series turns the stack of its viewer end for
end. Each tool that works on a mask then finds the image of each slice by its
position:

* the aorta profile stays open through a recalibration, and its section is
  drawn with the pixels of its own slices;
* the nodule review has its source, a click selects the nodule under it, and a
  plug-in is given the reviewed targets on the images the viewer now has them;
* the review of the regions starts and reads the pixels in the order of the
  mask, also when the stack is turned while it reads;
* the muscle review opens on the slice shown, has its image, and lays the
  reviewed layer where the mask it comes from lies;
* the spine points are suggested on their image, and stay on it;
* the volumes of the ventricles are in the panel;
* the masks stay in the lesion follow-up, whose jump goes to their slice.

Before the flip, and once the stack is turned back, each gives the same. Another
plane still ends each of them.

The actual methods of the tools run here, with the segmentation module, over a
synthetic stack. How a review is found in the segmentation read again on the
other end is tested in PulmonaryCandidateTests (IsiXSegmentation).
"""
import subprocess
import tempfile
from pathlib import Path

import private_tmpdir  # noqa: F401
from isix_modules import module_flags

SOURCES = Path(__file__).resolve().parents[1] / 'Horos/Sources'


def block(name, signature, indent=4):
    """The declaration that starts with `signature`, to its closing brace."""
    text, margin = (SOURCES / name).read_text(), ' ' * indent
    start = text.index('\n' + margin + signature) + 1
    first = text[start:text.index('\n', start) + 1]
    if first.rstrip().endswith('}'):
        return first
    end = f'\n{margin}}}\n'
    return text[start:text.index(end, start) + len(end)]


def methods(name, *signatures):
    return ''.join(block(name, signature) for signature in signatures)


swift = r'''
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXImaging
import IsiXSegmentation
import simd

func expect(_ ok: Bool, _ reason: String) {
    if !ok { FileHandle.standardError.write(Data("FAIL: \(reason)\n".utf8)); exit(1) }
}
let width = 12, height = 10, slices = 17, area = width * height
let reviews = URL(fileURLWithPath: CommandLine.arguments[1])

/// The image of slice `tag`; its pixels are 100 + tag.
final class DCMPix {
    let tag: Int, pwidth = width, pheight = height, fImage: UnsafeMutablePointer<Float>?
    var originX = 0.0, originY = 0.0, originZ: Double, cosines = [1.0, 0, 0, 0, 1, 0, 0, 0, 1]
    let pixelSpacingX = 0.8, pixelSpacingY = 1.0, modalityString: String? = "CT", rescaleType: String? = "HU", calculatedUnit: String? = nil
    let isRGB = false, notAbleToLoadImage = false, missingPixelsReason: String? = nil, slope: Float = 1, offset: Float = -1024
    let isOriginDefined = true, frameofReferenceUID: String? = "1.3"
    init(tag: Int) {
        self.tag = tag
        originZ = Double(tag) * -2
        fImage = .allocate(capacity: area)
        fImage?.initialize(repeating: 100 + Float(tag), count: area)
    }
    func orientationDouble(_ values: UnsafeMutablePointer<Double>) { for i in 0..<9 { values[i] = cosines[i] } }
}

final class Window {}
struct NSEvent { let window: Window?, locationInWindow: CGPoint }
@MainActor final class DCMView {
    var curImage = 0, flippedData = false, needsDisplay = false, curWL: Float = 40, curWW: Float = 400
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    unowned let viewer: ViewerController
    init(_ viewer: ViewerController) { self.viewer = viewer }
    var curDCM: DCMPix? { viewer.stack[curImage] as? DCMPix }
    func convert(_ point: CGPoint, from view: DCMView?) -> CGPoint { point }
    func convert(fromNSView2GL point: CGPoint) -> CGPoint { point }
}

@MainActor final class ViewerController {
    let stack = NSMutableArray(array: (0..<slices).map { DCMPix(tag: $0) }), window: Window? = Window()
    let key: MaskVolumeKey
    lazy var view = DCMView(self)
    init(_ key: MaskVolumeKey) { self.key = key }
    func windowWillClose() -> Bool { false }
    func curMovieIndex() -> Int16 { Int16(key.phase) }
    func pixList(_ phase: Int) -> NSMutableArray? { stack }
    func imageView() -> DCMView? { view }
    func setImageIndex(_ index: Int) { view.curImage = view.flippedData ? stack.count - 1 - index : index }
    var shown: Int { view.curDCM!.tag }
    func show(_ tag: Int) { view.curImage = place(tag) }
    func place(_ tag: Int) -> Int { stack.indexOfObject(passingTest: { image, _, _ in (image as? DCMPix)?.tag == tag }) }
    /// What the slice interval does before a 3D window: the stack from its other end, the same image on the screen.
    func turnStack() {
        for i in 0..<stack.count / 2 { stack.exchangeObject(at: i, withObjectAt: stack.count - 1 - i) }
        view.flippedData.toggle()
        view.curImage = stack.count - 1 - view.curImage
    }
    func reslice() { for case let pix as DCMPix in stack { pix.cosines = [1, 0, 0, 0, 0, -1, 0, 1, 0] } }
}

struct IsiXMaskLayer: Equatable {
    struct ID: Equatable { let rawValue: UUID }
    let id: ID, phase: Int, columns = width, rows = height, slices: Int
}
struct IsiXLabelVolume {
    enum Storage { case uint8(Data), uint16(Data) }
    let storage: Storage
    init(columns: Int, rows: Int, slices: Int, storage: Storage) throws { self.storage = storage }
}
struct Draft { let name: String, labels: [MaskLabel], volume: IsiXLabelVolume, phase: Int }

@MainActor final class ViewerMaskLayers {
    weak var viewer: ViewerController?
    var layers = [MaskLayer](), added: (draft: Draft, source: MaskLayer?)?
    let masksHidden = false, globalOpacity = 1.0
    static var current: ViewerMaskLayers?
    static func existing(for viewer: ViewerController) -> ViewerMaskLayers? { current }
    static func pluginLabel(_ label: MaskLabel) -> MaskLabel { label }
    static func reviewFrames(of layer: MaskLayer, in viewer: ViewerController) -> [MaskSourceSlice]? { nil }
    nonisolated static func liverTargets(in layer: MaskLayer, frames: [MaskSourceSlice]) -> [ReviewedMaskTarget] { [] }
    var shownSeriesInstanceUID: String? { viewer?.key.seriesInstanceUID }
    func hostLayer(_ id: UUID) -> MaskLayer? { layers.first { $0.id == id } }
    func shownVolume(at phase: Int) -> MaskVolumeKey? { viewer?.key.at(phase: phase) }
    func layers(_: Void = ()) -> [IsiXMaskLayer] { layers.map { IsiXMaskLayer(id: .init(rawValue: $0.id), phase: $0.key.phase, slices: $0.volume.slices) } }
    func add(_ draft: Draft, of source: MaskLayer? = nil) throws -> IsiXMaskLayer {
        added = (draft, source)
        return layers()[0]
    }
''' + methods('ViewerMaskLayers.swift', 'static func images(of layer', 'struct LaidImages', 'private func laidImages(',
              'private static func orientation(of pix', 'private static func origin(of pix', 'func navigationImages(layer',
              'func maskSamples(layer', 'func shownSlice(of', 'static func samples(of image') + r'''
}
@MainActor final class ViewerMasksPanel {
    let viewer: ViewerController?
    init(_ viewer: ViewerController) { self.viewer = viewer }
}
@MainActor final class Control {
    var isHidden = true, reloads = 0
    func reloadData() { reloads += 1 }
    var stringValue = "", string = "", selected = 0, values = [(Double, Double?)](), isEnabled = true, indexOfSelectedItem = 1
    func selectItem(at index: Int) { selected = index }
    func selectRowIndexes(_ rows: IndexSet, byExtendingSelection: Bool) { selected = rows.first ?? -1 }
    func scrollRowToVisible(_ row: Int) {}
    func removeAllItems() {}
    func addItems(withTitles: [String]) {}
    func show(_ section: Profile.Section, image: Data?, pixels: Int, widthMM: Double) {}
}

// The aorta. A section spans three slices, whose pixels its picture takes.
struct Profile {
    struct Section { let distanceMM = 0.0, longMM = 20.0, equivalentMM = 20.0, needsReview = false, centre = SIMD3(0.0, 0, 0), planes = [2, 3, 4] }
    let sections = [Section()], rejected = Set<Int>(), boundary = AortaProfile.Boundary.unspecified
    let read = Reader()
    final class Reader { var values = [Float?]() }
    func image(at index: Int, side: Int, widthMM: Double, level: Double, window: Double,
               samples: (Int) -> UnsafeBufferPointer<Float>?) -> Data? {
        read.values = sections[index].planes.map { samples($0)?.first }
        return Data()
    }
}
@MainActor final class AortaProfileWindow {
    let panel: ViewerMasksPanel?, layer: MaskLayer, label = 1, review: Profile? = Profile(), selected = 0, unavailable = "unavailable"
    let convention = Control(), chart = Control(), preview = Control(), summary = Control(), status = Control()
    var closed = false
    init(_ panel: ViewerMasksPanel, _ layer: MaskLayer) { self.panel = panel; self.layer = layer }
    func close() { closed = true }
    func number(_ value: Double) -> String { String(value) }
    func row(_ i: Int, in review: Profile) -> [String] { Array(repeating: "", count: 7) }
    func updateButtons() {}
    func recalibrate() { recalibrated(Notification(name: .init("recalibrated"))) }
    func draw() -> [Float?] { present(); return review!.read.values }
''' + methods('ViewerAortaProfile.swift', 'private var source:', '@objc private func recalibrated(', 'private func present(').replace('@objc ', '') + r'''
}

// The nodules, and what a plug-in reads of them.
''' + block('ViewerPulmonaryCandidates.swift', '@MainActor enum ViewerPulmonarySource', 0).replace(
    'static func layerSaved(_ layer: MaskLayer) { PulmonaryReview.layerSaved(layer) }', '') + r'''
@MainActor final class NoduleReview {
    let maskPanel: ViewerMasksPanel?, layer: MaskLayer, table = Control(), status = Control()
    var candidates: [PulmonaryCandidate], splitting: PulmonaryCandidate.ID?, firstSeed: Int?
    init(_ panel: ViewerMasksPanel, _ layer: MaskLayer, _ candidates: [PulmonaryCandidate]) {
        maskPanel = panel
        self.layer = layer
        self.candidates = candidates
    }
    func change(_ perform: (inout PulmonaryReviewSession) throws -> Void) {}
    func showDetails(_ candidate: PulmonaryCandidate) {}
    func click(_ x: Int, _ y: Int) -> Int {
        table.selected = -1
        follow(NSEvent(window: maskPanel?.viewer?.window, locationInWindow: CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)))
        return table.selected
    }
''' + methods('ViewerPulmonaryCandidates.swift', 'private func frames()', 'private func follow(') + r'''
}
@MainActor final class IsiXViewer {
    let id = 1, adapter: IsiXViewerAdapter
    init(_ adapter: IsiXViewerAdapter) { self.adapter = adapter }
    func maskLayers() throws -> [IsiXMaskLayer] { ViewerMaskLayers.current!.layers() }
}
@MainActor final class IsiXPluginHost {
    static let shared = IsiXPluginHost()
    var adapter: AnyObject?
    func viewer(withID id: Int) -> AnyObject? { adapter }
}
@MainActor final class IsiXViewerAdapter {
    let viewer: ViewerController
    init(_ viewer: ViewerController) { self.viewer = viewer }
    func openViewer() throws -> ViewerController { viewer }
''' + methods('IsiXViewerAdapter.swift', 'fileprivate func reviewedMask(') + '}\n' \
    + block('IsiXViewerAdapter.swift', 'struct ReviewedMaskTarget', 0) \
    + block('IsiXViewerAdapter.swift', '@MainActor @objc(IsiXReviewedMaskAccess)', 0)
swift = swift.replace('PulmonaryReviewSession.localFolder', 'reviews') + r'''
@MainActor func targets(_ viewer: IsiXViewer) async throws -> (slices: [Int], isCurrent: () -> Bool)? {
    typealias Check = @MainActor @Sendable () -> Bool
    typealias Read = @MainActor @Sendable () async throws -> (Data, Check)?
    let request: NSMutableDictionary = ["viewer": viewer, "layer": try viewer.maskLayers()[0]]
    ReviewedMaskAccess.request(request)
    guard let read = request["read"] as? Read, let (data, check) = try await read() else { return nil }
    struct Snapshot: Decodable { let targets: [ReviewedMaskTarget] }
    return (try JSONDecoder().decode(Snapshot.self, from: data).targets.map(\.z), check)
}

// The regions of a CT.
@MainActor final class RegionReview {
    enum Study { case lung, liver }
    let study = Study.lung, layers: [MaskLayer], message = Control(), unavailable = "unavailable", store: ViewerMaskLayers
    var job: Task<Void, Never>?, measured: [Data]?
    init(_ store: ViewerMaskLayers, _ layer: MaskLayer) { self.store = store; layers = [layer] }
    var masks: ViewerMaskLayers? { store }
    func measure(_ intensities: [Data]?) { measured = intensities }
    func begin() { start() }
    var firstPixels: [Float]? { measured?.map { $0.withUnsafeBytes { $0.load(as: Float.self) } } }
''' + methods('ViewerMaskRegions.swift', 'private func start()', 'private func calibratedHU()') + r'''
}

// The muscles: the slice the review opens on, the image under it, and the layer it makes.
@MainActor enum RegionReviewWindow {
    static func open(panel: ViewerMasksPanel, study: MaskRegions.Study, layers: [MaskLayer]) {}
}
@MainActor final class MuscleReview {
    let panel: ViewerMasksPanel?, layers: [MaskLayer], profile = MuscleProfile.abdomen, slider: NSSlider, tool = Control()
    var base: MaskLayer { layers[0] }
    var slice: Int { slider.integerValue }
    var slot: Int? = MuscleProfile.abdomen.slot(MaskLabel(value: 1, name: "psoas_major_left", red: 1, green: 0, blue: 0))
    var history = PlaneEditHistory()
    var current: Data? { history.current }
    var status = "", refresh: (() -> Void)?
    var validatedStore: (() -> ViewerMaskLayers?)? = { ViewerMaskLayers.current }
    init(_ panel: ViewerMasksPanel, _ layer: MaskLayer) {
        self.panel = panel
        layers = [layer]
        slider = NSSlider(value: 0, minValue: 0, maxValue: Double(slices - 1), target: nil, action: nil)
OPENING
    }
    func invalidate() {}
    func updateControls() {}
    func paint() {}
    func brush(_ x: Int, _ y: Int) { edit(x, y) }
    func save() { saveRevision() }
''' + methods('ViewerMuscleComposition.swift', 'private func edit(', '@objc private func saveRevision(').replace('@objc ', '') + r'''
}

// The points of a measurement on a sagittal mask, suggested on a slice.
struct Spine {
    struct Target: Equatable { let measurement = "disc", title = "L4–L5" }
    let slice: Int, points = [SIMD2(3.0, 4.0)]
}
@MainActor final class SpineSuggestions {
    static weak var active: SpineSuggestions?
    static let letters = ["A"]
    weak var viewer: ViewerController?
    let measurement = "disc", hasManualPoints = false, message = Control(), point = Control(), layer: MaskLayer
    private var preview: Preview?
    var refused = 0, applied = [Int]()
    init(_ viewer: ViewerController, _ layer: MaskLayer) {
        self.viewer = viewer
        self.layer = layer
        Self.active = self
    }
    private var selected: Choice? { Choice(layerID: layer.id, target: Spine.Target()) }
    private func selection(for layer: MaskLayer) -> SpineLevels.LandmarkSelection { .init(layer: layer, review: nil) }
    func updateControls() {}
    func cancel() { preview = nil }
    func refuse() { refused += 1; preview = nil }
    func suggest(_ slice: Int) {
        guard let (source, _, _) = snapshot(selected!) else { return refuse() }
        show(Spine(slice: slice), from: source)
    }
    /// The slice of the points on the screen, and the image the viewer's stack has them on.
    var place: Int? { preview.flatMap { stackIndex(of: $0) } }
    func accept() {
        guard let preview, let index = stackIndex(of: preview), let viewer, viewer.imageView()?.curImage == index else { return refuse() }
        applied.append(index)
    }
''' + methods('MSKSpineSuggestions.swift', 'private struct Choice', 'private struct Source', 'private struct Preview',
              'private func snapshot(', 'private func stackIndex(of', 'private func show(') + r'''
}

// The volumes the panel shows of a map of the ventricles.
@MainActor final class VentriclesPanel {
    let masks: ViewerMaskLayers, selectedLayer: MaskLayer?, ventricularSummary = Control(), labelsTable = Control()
    var ventricularProfile: VentricularProfile?, ventricularVolumes: VentricularProfile.Measurements?, ventricularTask: Task<Void, Never>?
    init(_ masks: ViewerMaskLayers, _ layer: MaskLayer) { self.masks = masks; selectedLayer = layer }
''' + methods('ViewerMasksPanel.swift', 'static func sideName(', 'static func volumeText(', 'func updateVentricularProfile()',
              'func displayVentricularVolumes(') + r'''
}

// The masks of the lesion follow-up.
struct FollowUpSource { let slice: Int, layerID: UUID? }
@MainActor enum ViewerLesionSources {
''' + methods('ViewerLesionSources.swift', 'static func masks(in') + r'''
}
@MainActor struct Visit {
    let viewer: ViewerController?, masks: [MaskLayer]
''' + block('ViewerLesionFollowUp.swift', '@MainActor func imageIndex(of', 8) + r'''
}

@MainActor func layer(_ name: String, value: Int = 1, type: String? = nil, holds: (Int, Int, Int) -> Bool) throws -> MaskLayer {
    var bytes = Data(count: area * slices)
    for z in 0..<slices { for y in 0..<height { for x in 0..<width where holds(x, y, z) { bytes[(z * height + y) * width + x] = UInt8(value) } } }
    return try MaskLayer(
        name: "synthetic", key: MaskVolumeKey(studyInstanceUID: "1.1", seriesInstanceUID: "2.25.12", frameOfReferenceUID: "1.3", phase: 1),
        volume: MaskLabelVolume(columns: width, rows: height, slices: slices, storage: .uint8(bytes)),
        labels: [MaskLabel(value: value, name: name, red: 1, green: 0, blue: 0,
                           category: type.map { _ in MaskCodedConcept(value: "123037004", scheme: "SCT", meaning: "Anatomical Structure") },
                           type: type.map { MaskCodedConcept(value: $0, scheme: "SCT", meaning: name) })],
        placement: MaskPlacement(orientation: [1, 0, 0, 0, 1, 0], origins: (0..<slices).map { SIMD3(0, 0, Double($0) * -2) },
                                 columnSpacing: 0.8, rowSpacing: 1),
        sliceImages: (0..<slices).map { MaskSliceImage(sopInstanceUID: "2.25.\($0 + 1)", frameNumber: nil) })
}
/// Runs `check` on the stack as it was laid, turned end for end, and turned back.
@MainActor func eachWay(_ viewer: ViewerController, _ check: (String) async throws -> Void) async throws {
    try await check("as laid")
    viewer.turnStack()
    try await check("turned")
    viewer.turnStack()
    try await check("turned back")
}
@MainActor func open(_ layer: MaskLayer) -> (ViewerController, ViewerMaskLayers, ViewerMasksPanel) {
    let viewer = ViewerController(layer.key), masks = ViewerMaskLayers()
    masks.viewer = viewer
    masks.layers = [layer]
    ViewerMaskLayers.current = masks
    return (viewer, masks, ViewerMasksPanel(viewer))
}

@main struct Probe {
    @MainActor static func main() async throws {
        do {
            let aorta = try layer("aorta") { x, y, _ in (4...7).contains(x) && (4...7).contains(y) }
            let (viewer, _, panel) = open(aorta)
            let window = AortaProfileWindow(panel, aorta)
            try await eachWay(viewer) { stack in
                window.recalibrate()
                expect(!window.closed, "aorta, \(stack): a recalibration closed the profile")
                let drawn = window.draw()
                expect(drawn == [102, 103, 104], "aorta, \(stack): the section is drawn with \(drawn)")
            }
            viewer.turnStack()
            viewer.reslice()
            window.recalibrate()
            expect(window.closed, "aorta: another plane left the profile open")
        }
        do {
            func inFirst(_ x: Int, _ y: Int, _ z: Int) -> Bool { (2...4).contains(x) && (2...4).contains(y) && (3...4).contains(z) }
            func inSecond(_ x: Int, _ y: Int, _ z: Int) -> Bool { (6...8).contains(x) && (5...7).contains(y) && (9...11).contains(z) }
            let nodules = try layer("lung_nodule", value: 2) { inFirst($0, $1, $2) || inSecond($0, $1, $2) }
            let (viewer, _, panel) = open(nodules)
            let laid = ViewerPulmonarySource.frames(layer: nodules, viewer: viewer)
            var session = try PulmonaryReviewSession(layer: nodules, frames: laid!)
            var file = try PulmonaryReviewFile(folder: reviews, session: &session)
            for candidate in session.candidates { try session.decide(.keep, on: candidate.id) }
            try file.save(session)
            let review = NoduleReview(panel, nodules, session.candidates)
            let handle = IsiXViewer(IsiXViewerAdapter(viewer))
            IsiXPluginHost.shared.adapter = handle.adapter
            var former: (() -> Bool)?
            try await eachWay(viewer) { stack in
                expect(ViewerPulmonarySource.frames(layer: nodules, viewer: viewer) == laid, "nodules, \(stack): the source is another")
                for (row, slice, x, y) in [(0, 3, 3, 3), (1, 10, 7, 6)] {
                    viewer.show(slice)
                    expect(review.click(x, y) == row, "nodules, \(stack): the click selected row \(review.click(x, y)), not \(row)")
                    expect(review.click(0, 0) == -1, "nodules, \(stack): a click beside the nodule selected one")
                }
                expect(former?() != true, "nodules, \(stack): what a plug-in read of the other order is still current")
                let read = try await targets(handle)
                expect(read?.slices.map { (viewer.stack[$0] as! DCMPix).tag } == [3, 9],
                       "nodules, \(stack): a plug-in is given the targets \(String(describing: read?.slices))")
                expect(read!.isCurrent(), "nodules, \(stack): what a plug-in read is not current")
                former = read!.isCurrent
            }
            viewer.reslice()
            let other = try await targets(handle)
            expect(other == nil && ViewerPulmonarySource.frames(layer: nodules, viewer: viewer) == nil, "nodules: another plane has the source")
        }
        do {
            let lobe = try layer("left upper lobe") { x, _, _ in x > 3 }
            let (viewer, masks, _) = open(lobe)
            let pixels = (0..<slices).map { 100 + Float($0) }
            try await eachWay(viewer) { stack in
                let review = RegionReview(masks, lobe)
                review.begin()
                await review.job?.value
                expect(review.firstPixels == pixels, "regions, \(stack): the density is measured on \(String(describing: review.firstPixels))")
            }
            let review = RegionReview(masks, lobe)
            review.begin()
            for _ in 0..<2 { await Task.yield() }
            viewer.turnStack()
            await review.job?.value
            expect(review.firstPixels == pixels, "regions: the stack turned while it was read gives \(String(describing: review.firstPixels))")
            viewer.reslice()
            let refused = RegionReview(masks, lobe)
            refused.begin()
            expect(refused.job == nil && refused.message.string == refused.unavailable, "regions: another plane is measured")
        }
        do {
            let muscle = try layer("psoas_major_left") { x, y, _ in (4...6).contains(x) && (4...6).contains(y) }
            let (viewer, masks, panel) = open(muscle)
            viewer.show(5)
            try await eachWay(viewer) { stack in
                let review = MuscleReview(panel, muscle)
                expect(viewer.shown == 5 && review.slice == 5, "muscles, \(stack): the review opens on slice \(review.slice)")
                let image = masks.maskSamples(layer: muscle, slice: review.slice, calibrated: true)
                expect(image?.pixels.first == 105, "muscles, \(stack): the slice has the image \(String(describing: image?.image.tag))")
                masks.added = nil
                review.brush(8, 5)
                expect(review.current != nil, "muscles, \(stack): the brush does nothing")
                review.save()
                guard let added = masks.added, case .uint8(let labels) = added.draft.volume.storage else {
                    expect(false, "muscles, \(stack): no layer is made")
                    return
                }
                let changed = Set((0..<labels.count).filter { labels[$0] != muscle.volume.storage.data[$0] }.map { $0 / area })
                expect(changed == [5] && added.source?.id == muscle.id, "muscles, \(stack): the layer changes \(changed) and is laid on \(added.source == nil ? "the stack" : "its source")")
            }
            viewer.reslice()
            expect(masks.maskSamples(layer: muscle, slice: 5) == nil && masks.shownSlice(of: muscle) == nil, "muscles: another plane has the image")
        }
        do {
            let vertebra = try layer("L4 vertebra") { x, _, _ in x > 3 }
            let (viewer, _, _) = open(vertebra)
            try await eachWay(viewer) { stack in
                viewer.show(0)
                let spine = SpineSuggestions(viewer, vertebra)
                spine.suggest(6)
                expect(spine.refused == 0 && viewer.shown == 6, "spine, \(stack): the points of slice 6 are shown on \(viewer.shown), refused \(spine.refused)")
                // Turned with the points on the screen: they stay on their image.
                viewer.turnStack()
                spine.accept()
                viewer.turnStack()
                spine.accept()
                expect(spine.refused == 0 && spine.applied == [slices - 1 - viewer.place(6), viewer.place(6)], "spine, \(stack): applied to \(spine.applied)")
            }
            let spine = SpineSuggestions(viewer, vertebra)
            spine.suggest(6)
            viewer.reslice()
            expect(spine.place == nil, "spine: another plane keeps the points")
        }
        do {
            let third = try layer("third_ventricle", value: 11, type: "49841001") { x, y, z in x == 5 && y == 5 && z == 8 }
            let (viewer, masks, _) = open(third)
            try await eachWay(viewer) { stack in
                let panel = VentriclesPanel(masks, third)
                panel.updateVentricularProfile()
                await panel.ventricularTask?.value
                expect(!panel.ventricularSummary.isHidden && panel.ventricularVolumes?.millilitres(for: .midline) != nil,
                       "ventricles, \(stack): the panel has no volumes")
            }
            viewer.reslice()
            let panel = VentriclesPanel(masks, third)
            panel.updateVentricularProfile()
            expect(panel.ventricularTask == nil, "ventricles: another plane is measured")
        }
        do {
            let lesion = try layer("lesion") { x, y, z in x < 3 && y < 3 && z == 4 }
            let (viewer, _, _) = open(lesion)
            try await eachWay(viewer) { stack in
                let visit = Visit(viewer: viewer, masks: ViewerLesionSources.masks(in: viewer, phase: 1))
                expect(visit.masks.map(\.id) == [lesion.id], "follow-up, \(stack): the mask left it")
                expect(visit.imageIndex(of: FollowUpSource(slice: 4, layerID: lesion.id)) == viewer.place(4), "follow-up, \(stack): the jump goes to another slice")
                expect(visit.imageIndex(of: FollowUpSource(slice: 4, layerID: nil)) == 4, "follow-up, \(stack): a ROI is found by its image")
            }
            viewer.reslice()
            expect(ViewerLesionSources.masks(in: viewer, phase: 1).isEmpty, "follow-up: a mask of another plane is listed")
        }
        print("PASS: aorta, nodules and their plug-in targets, regions, muscles, spine points, ventricles and lesion follow-up with the stack turned end for end")
    }
}
'''
composition = (SOURCES / 'ViewerMuscleComposition.swift').read_text()
opening = composition[composition.index('        slider.integerValue = panel.viewer'):]
swift = swift.replace('OPENING', opening[:opening.index('\n')])

# A link stored under the key a mask had in either order of the stack is moved to the one of now (MaskLesionKeys, tested in IsiXSegmentation).
assert 'former:LesionFollowUp.Revision(key:formerKey,source:formerKey)' in block('ViewerLesionSources.swift', 'nonisolated static func measure('), \
    'the lesion of a mask does not say its former key'
assert 'renamed(a.rois+a.entries+b.rois+b.entries)' in block('ViewerLesionFollowUp.swift', 'private func stored('), \
    'the stored links do not follow the masks of the two visits'

with tempfile.TemporaryDirectory() as directory:
    folder = Path(directory)
    target = ['-target', 'arm64-apple-macos15.0']
    probe = folder / 'probe.swift'
    probe.write_text(swift.lstrip())
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', *target, str(probe),
                    *module_flags('IsiXSegmentation', folder / 'modules', target),
                    *module_flags('IsiXImaging', folder / 'modules', target), '-o', str(folder / 'probe')], check=True)
    subprocess.run([folder / 'probe', folder / 'reviews'], check=True)
