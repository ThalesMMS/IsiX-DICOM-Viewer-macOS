#!/usr/bin/env python3
"""What becomes of a load and a save of the Masks panel when its windows close.

Closing the viewer cancelled whatever the panel was running. A layer the user
had just asked to save as DICOM SEG was then neither in the study nor in the
viewer, without a word: the cancel was taken for the user's own. A segmentation
read while the panel was closed, or while the viewer went to another phase, was
thrown away without a word too.

Runs, compiled from the sources, the jobs of the panel (run, save, loadClicked,
the Cancel of the row in Activity, the notices) over a viewer whose layers are
saved and read by stand-ins that wait until they are told to go on:

- the viewer closed during a save: the layer is written, and what the user set
  of its labels is kept with it; the panel is gone afterwards;
- the row's Cancel during a save, the viewer open or closed: nothing is written,
  and nothing is said;
- a save that fails with the viewer closed: an alert of its own says so, from
  the run loop; with the viewer open, a sheet;
- the viewer closed during a load, the panel open or closed before: the load is
  cancelled, and nothing is said;
- the panel closed during a load: the layer is laid over the images all the
  same, and the panel is kept until then, for one opened meanwhile to show it;
- another phase, another plane or another series during a load: no layer, and a
  notice that says why; with the Cancel of the row as well, none.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from importlib import util
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
spec = util.spec_from_file_location('swift_idiom_indicator', root / 'tools/swift-idiom-indicator.py')
indicator = util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def member(name, signature):
    """A declaration of Swift, from the line of `signature` through its closing brace."""
    source = (root / name).read_text(encoding='utf-8')
    if source.count(signature) != 1:
        sys.exit(f'FAIL: {signature} is not in {name} once; this test needs a new look')
    at = source.rindex('\n', 0, source.index(signature)) + 1
    code = indicator.swift_code(source)
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index] + '\n'


PANEL, LAYERS = 'Horos/Sources/ViewerMasksPanel.swift', 'Horos/Sources/ViewerMaskLayers.swift'
MODEL = 'Modules/IsiXSegmentation/Sources/MaskPanelModel.swift'
closed = member(LAYERS, '@objc private func viewerClosed(_ notification: Notification) {')
if not closed.index('windowWillClose() { return }') < closed.index('closeHandler?()') < closed.index('changeHandler?(true)'):
    sys.exit('FAIL: the viewer no longer tells its jobs, and then its panel, that its window closes')

SOURCE = r'''
import AppKit
import os

struct IsiXMaskLayerID: Sendable { let rawValue: UUID }
struct IsiXSegmentationOptions: Sendable { enum Encoding: Sendable { case labelMap, binary }; let encoding: Encoding; let seriesDescription: String? }
struct Refusal: LocalizedError { var errorDescription: String? { "disk full" } }
struct MaskLabel: Sendable, Equatable { let name: String }
struct MaskLayer: Sendable { let id: UUID; let labels: [MaskLabel] }
struct MaskSegmentationLayer: Sendable {}
enum MaskLayerStore { static let maximumLayers = 4 }
enum IsiXPluginError: Error, Equatable { case dimensionMismatch }
final class DicomSeries: Sendable {}
struct Image { let series: DicomSeries? }
@MainActor final class DCMPix {}
struct Row { let seriesInstanceUID: String; let isLoaded: Bool }
struct Table { let selectedRow: Int }
@MainActor final class IsiXPluginHost {
    static let shared = IsiXPluginHost()
    /// Reads one layer once the layers of `viewer` go on.
    func readSegmentation(seriesInstanceUID: String, ontoSeries: String, phase: Int, maximumLayers: Int, job: MaskJobProgress,
                          viewer: ViewerController) async throws
        -> (drafts: [MaskLayer], incomplete: Bool, undeclared: Int, metadata: [MaskSegmentationLayer]) {
        try await viewer.masks!.wait(job)
        return ([MaskLayer(id: UUID(), labels: [MaskLabel(name: "read")])], false, 0, [MaskSegmentationLayer()])
    }
}
final class IsiXTaskProgress: Sendable { let isCancelled = false; func report(_ fraction: Double) {} }
extension Thread { var progress: CGFloat { get { 0 } set {} } }

func onMainActor(_ body: @escaping @MainActor @Sendable () -> Void) { DispatchQueue.main.async(execute: body) }
/// An alert that would stop the main queue is asked from the run loop.
@MainActor var fromRunLoop = false
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
        MainActor.assumeIsolated { fromRunLoop = true; body(); fromRunLoop = false }
    }
    CFRunLoopWakeUp(CFRunLoopGetMain())
}

@MainActor final class NSAlert {
    static var told: [String] = []
    var messageText = "", informativeText = ""
    func beginSheetModal(for window: NSWindow, completionHandler: ((NSApplication.ModalResponse) -> Void)?) {
        Self.told.append("\(window.title): \(messageText) \(informativeText)")
    }
    func runModal() -> NSApplication.ModalResponse {
        Self.told.append("\(fromRunLoop ? "alone" : "in the main queue"): \(messageText) \(informativeText)")
        return .OK
    }
}
enum ActivityThread {
    @MainActor static var row: Thread?
    static func startListed(name: String, _ body: @escaping @Sendable () -> Void) {
        MainActor.assumeIsolated {
            row = Thread(block: body)
            row?.start()
        }
    }
}
@MainActor enum MaskPresentationStore {
    static var kept: [String: [String]] = [:]
    static func remember(_ labels: [MaskLabel], of uid: String) { kept[uid] = labels.map(\.name) }
    static func saveNow() {}
    static func restoring(_ labels: [MaskLabel], of uid: String) -> [MaskLabel] { labels }
}

@MainActor func aWindow(_ title: String) -> NSWindow {
    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: .titled, backing: .buffered, defer: true)
    window.title = title
    window.isReleasedWhenClosed = false
    return window
}
@MainActor final class ViewerController {
    let window: NSWindow? = aWindow("viewer")
    var closing = false
    func windowWillClose() -> Bool { closing }
    weak var masks: ViewerMaskLayers?
    var phase = 0, images = [DCMPix(), DCMPix()], series = DicomSeries()
    func curMovieIndex() -> Int16 { Int16(phase) }
    func pixList(_ phase: Int) -> NSMutableArray? { NSMutableArray(array: images) }
    func currentImage() -> Image? { Image(series: series) }
}

@MainActor final class ViewerMaskLayers {
    var changeHandler: ((_ closing: Bool) -> Void)?
    var phaseHandler: (() -> Void)?
    var closeHandler: (() -> Void)?
    var layers: [UUID: MaskLayer] = [:]
    var written: [String] = [], fails = false, goes = false
    func hostLayer(_ id: UUID) -> MaskLayer? { layers[id] }
    var hostLayers: [MaskLayer] { Array(layers.values) }
    var shownSeriesInstanceUID: String? { "CT" }
    func add(_ draft: MaskLayer) throws -> (id: IsiXMaskLayerID, MaskLayer) {
        layers[draft.id] = draft
        written.append(draft.labels.map(\.name).joined())
        return (IsiXMaskLayerID(rawValue: draft.id), draft)
    }
    func update(_ id: UUID, labels: [MaskLabel]) throws {}
    func markRead(_ id: UUID, from uid: String, complete: Bool, metadata: MaskSegmentationLayer) {}
    static func checkCancellation(job: MaskJobProgress) throws {
        if Task.isCancelled || job.isCancelled() { throw CancellationError() }
    }
    /// Writes the layer once `goes`, unless it is cancelled, as the encoding does.
    func save(_ id: IsiXMaskLayerID, as options: IsiXSegmentationOptions, job: MaskJobProgress) async throws -> String {
        guard layers[id.rawValue] != nil else { throw Refusal() }
        try await wait(job)
        if fails { throw Refusal() }
        written.append(options.seriesDescription ?? "")
        return "SEG"
    }
    func wait(_ job: MaskJobProgress) async throws {
        while !goes {
            if Task.isCancelled || job.isCancelled() { throw CancellationError() }
            try? await Task.sleep(for: .milliseconds(5))
        }
        if Task.isCancelled || job.isCancelled() { throw CancellationError() }
    }
    /// As the notification of the viewer that closes: the layers go, and the
    /// jobs and the panel hear of it (viewerClosed).
    func close(_ viewer: ViewerController) {
        viewer.closing = true
        layers = [:]
        closeHandler?()
        changeHandler?(true)
    }
}

MODULE
JOB
PROGRESS

@MainActor final class ViewerMasksPanel: NSObject {
    static var panels: [ObjectIdentifier: ViewerMasksPanel] = [:]
    weak var viewer: ViewerController?
    let viewerKey: ObjectIdentifier
    let masks: ViewerMaskLayers
    let window: NSWindow? = aWindow("panel")
    let spinner = NSProgressIndicator(), ventricularSummary = NSTextField()
    var phaseListing: Task<Void, Never>?, ventricularTask: Task<Void, Never>?
    var ventricularProfile: Int?, ventricularVolumes: Int?
    var layers = 0, shownLabels = 0, applying = false, closed = false
    let segmentationsTable = Table(selectedRow: 0), segmentationRows = [Row(seriesInstanceUID: "SEG", isLoaded: false)]
    var listedSeries: String? = "CT", listedOwner: DicomSeries?, selectedLayerID: UUID?
    private var job: MaskPanelJob?, jobTask: Task<Void, Never>?
    var isRunning: Bool { job != nil }
    init(_ viewer: ViewerController, _ masks: ViewerMaskLayers) {
        (self.viewer, self.masks, viewerKey) = (viewer, masks, ObjectIdentifier(viewer))
        listedOwner = viewer.series
        super.init()
        viewer.masks = masks
        Self.panels[viewerKey] = self
        masks.changeHandler = { [weak self] closing in self?.masksChanged(closing: closing) }
    }
    func cancelLocation() {}
    func updateButtons() {}
    func updateVolumeNotice() {}
    func refreshSegmentations() {}
    func reloadAll() {}
    func close() { windowWillClose(Notification(name: NSWindow.willCloseNotification)) }
    func load() { loadClicked(nil) }
    func save(_ id: UUID) { save(id, encoding: .labelMap, description: " mask ") }
METHODS
}

@main @MainActor struct Driver {
    static var failed = false
    static func expect<Value: Equatable>(_ found: Value, _ wanted: Value, _ what: String) {
        if found != wanted { failed = true; print("\(what): \(found), not \(wanted)") }
    }
    /// Runs one job, does `during` while it waits, lets it go on, and says how it ended.
    static func ended(_ what: String, load: Bool = false, fails: Bool = false,
                      _ during: (ViewerController, ViewerMaskLayers, ViewerMasksPanel) -> Void) async throws -> String {
        NSAlert.told = []
        MaskPresentationStore.kept = [:]
        let viewer = ViewerController(), masks = ViewerMaskLayers(), id = UUID()
        masks.layers = [id: MaskLayer(id: id, labels: [MaskLabel(name: "liver")])]
        masks.fails = fails
        weak var gone: ViewerMasksPanel?
        var shut = false
        do {
            let panel = ViewerMasksPanel(viewer, masks)
            gone = panel
            if load { panel.load() } else { panel.save(id) }
            try await Task.sleep(for: .milliseconds(20))
            during(viewer, masks, panel)
            shut = panel.closed
            expect(ViewerMasksPanel.panels[panel.viewerKey] === panel, true, "\(what): the panel is kept until the job ends")
        }
        // Longer than the row takes to see its Cancel.
        try await Task.sleep(for: .milliseconds(400))
        masks.goes = true
        for _ in 0..<100 where gone?.isRunning == true { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        if viewer.closing || shut { expect(gone == nil, true, "\(what): the panel is let go") }
        expect(ActivityThread.row?.isFinished, true, "\(what): the row in Activity ended")
        ViewerMasksPanel.panels = [:]
        let kept = MaskPresentationStore.kept.map { "\($0.key) \($0.value.joined())" }
        return (masks.written + kept + NSAlert.told).joined(separator: " | ")
    }
    static func main() async throws {
        let refused = "The mask could not be saved as DICOM SEG. disk full"
        expect(try await ended("save") { _, _, _ in }, "mask | SEG liver", "a save")
        expect(try await ended("save, closed") { viewer, masks, _ in masks.close(viewer) }, "mask | SEG liver", "the viewer closed during a save")
        expect(try await ended("save, cancelled") { _, _, _ in ActivityThread.row?.cancel() }, "", "a save cancelled")
        expect(try await ended("save, closed, cancelled") { viewer, masks, _ in
            masks.close(viewer)
            ActivityThread.row?.cancel()
        }, "", "a save cancelled after the viewer closed")
        expect(try await ended("save, refused", fails: true) { _, _, _ in }, "viewer: \(refused)", "a save that fails")
        expect(try await ended("save, closed, refused", fails: true) { viewer, masks, _ in masks.close(viewer) },
               "alone: \(refused)", "a save that fails after the viewer closed")
        expect(try await ended("load", load: true) { _, _, _ in }, "read", "a load")
        expect(try await ended("load, closed", load: true) { viewer, masks, _ in masks.close(viewer) }, "", "the viewer closed during a load")
        expect(try await ended("load, both closed", load: true) { viewer, masks, panel in
            panel.close()
            masks.close(viewer)
        }, "", "the panel and then the viewer closed during a load")
        expect(try await ended("load, panel closed", load: true) { _, _, panel in panel.close() }, "read", "the panel closed during a load")
        expect(try await ended("load, cancelled", load: true) { _, _, panel in
            panel.close()
            ActivityThread.row?.cancel()
        }, "", "a load cancelled")
        let changed = "viewer: The segmentation was not loaded. The images of the viewer changed while it was being read. "
            + "Load it again to see it on the images shown now."
        expect(try await ended("load, phase", load: true) { viewer, _, _ in viewer.phase = 1 }, changed, "another phase during a load")
        expect(try await ended("load, plane", load: true) { viewer, _, panel in
            panel.close()
            viewer.images = [DCMPix(), DCMPix()]
        }, changed, "another plane during a load, the panel closed")
        expect(try await ended("load, series", load: true) { viewer, _, _ in viewer.series = DicomSeries() }, changed, "another series during a load")
        expect(try await ended("load, phase, cancelled", load: true) { viewer, _, _ in
            viewer.phase = 1
            ActivityThread.row?.cancel()
        }, "", "another phase, and the load cancelled")
        if !failed { print("ok") }
        exit(0)
    }
}
'''
pieces = {
    'MODULE': member(MODEL, 'public enum MaskPanelWork: Sendable {') + member(MODEL, 'public struct MaskTargetChanged: Error'),
    'JOB': member(PANEL, 'private final class MaskPanelJob: Sendable {'),
    'PROGRESS': member(LAYERS, 'struct MaskJobProgress: Sendable {'),
    'METHODS': ''.join(member(PANEL, signature) for signature in (
        'private func masksChanged(closing: Bool) {', 'func windowWillClose(_ notification: Notification) {',
        'private func letGo() {', '@objc private func loadClicked(', 'private func save(_ id: UUID, encoding:', 'private func run(_ kind: MaskPanelWork',
        'private func inform(_ message: String', 'private static func alert(_ message: String')).replace(
            'layers = masks.hostLayers\n            shownLabels = currentLabels()\n', ''),
}
for name, text in pieces.items():
    SOURCE = SOURCE.replace(f'\n{name}\n', '\n' + text)

with tempfile.TemporaryDirectory(prefix='horos-masks-jobs-') as directory:
    folder = Path(directory)
    (folder / 'driver.swift').write_text(SOURCE, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', '-suppress-warnings',
                            '-target', 'arm64-apple-macos15.0', str(folder / 'driver.swift'), '-o', str(folder / 'driver')],
                           capture_output=True, text=True, timeout=600)
    if built.returncode:
        sys.exit('FAIL: does not compile:\n' + built.stderr[-3500:])
    ran = subprocess.run([str(folder / 'driver')], capture_output=True, text=True, timeout=60)
    if ran.stdout.strip() != 'ok':
        sys.exit('FAIL: ' + (ran.stdout + ran.stderr)[-3000:])
print('PASS: a save outlives its viewer, a load does not, and only the user\'s Cancel is silent')
