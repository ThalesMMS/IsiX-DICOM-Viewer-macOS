#!/usr/bin/env python3
"""The Masks panel follows the phase its viewer shows.

In a 4D viewer whose phases are a series each, showing another phase left the
title and the segmentation series listed as those of the former one until the
panel was clicked: it heard of the layers and of another series, not of a phase.

Runs, compiled from the sources, what the viewer does to show a phase
(setMovieIndex: of ViewerController) and what the panel does then (its title,
and the listing of the segmentation series), over a viewer of three phases, two
of one series, and a listing that answers one series for each:

- another phase: its title and its segmentation series, with no click;
- a phase of the same series: its title, and the list is not asked again;
- the 4D player running: the title at each phase and no series of another one,
  and one listing once it stays on a phase, also the one it started from.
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


def read(name):
    return (root / 'Horos/Sources' / name).read_text(encoding='utf-8')


def member(source, signature):
    """A declaration of Swift, from the line of `signature` through its closing brace."""
    if source.count(signature) != 1:
        sys.exit(f'FAIL: {signature} is not there once; this test needs a new look')
    at = source.rindex('\n', 0, source.index(signature)) + 1
    code = indicator.swift_code(source)
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index] + '\n'


panel = read('ViewerMasksPanel.swift')
attach = member(panel, 'private func attach() {')
if 'masks.phaseHandler = { [weak self] in self?.phaseShown() }' not in attach:
    sys.exit('FAIL: the panel no longer listens to the phase its viewer shows')
if 'masks.phaseHandler = nil' not in member(panel, 'func windowWillClose(_ notification: Notification) {'):
    sys.exit('FAIL: a closed panel still listens to its viewer')

SOURCE = r'''
import AppKit

final class DicomSeries: Sendable { let uid: String; init(_ uid: String) { self.uid = uid } }
struct Image { let series: DicomSeries? }
struct IsiXSegmentationSummary: Sendable { let title: String }
enum MaskSegmentationListing { struct Row { let title: String } }

@MainActor final class IsiXPluginHost {
    static let shared = IsiXPluginHost()
    var asked: [String] = []
    func segmentations(forSeries uid: String) async throws -> [IsiXSegmentationSummary] {
        asked.append(uid)
        return [IsiXSegmentationSummary(title: "masks of \(uid)")]
    }
}

@MainActor final class ViewerController {
    let window: NSWindow? = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: .titled, backing: .buffered, defer: true)
    let phases: [DicomSeries]
    var phase = 0, playing = false
    var layers: ViewerMaskLayers?
    init(_ phases: [DicomSeries]) { self.phases = phases }
    func currentImage() -> Image? { Image(series: phases[phase]) }
    func isPlaying4D() -> Bool { playing }
SET_PHASE
}
@MainActor struct ViewerFrames {
    let viewer: ViewerController
    func show(_ index: Int) {
        viewer.phase = index
        viewer.window?.title = "phase \(index)"
TELLS_PANEL
    }
}
@MainActor final class ViewerMaskLayers {
    unowned let viewer: ViewerController
    var changeHandler: ((_ closing: Bool) -> Void)?
    var phaseHandler: (() -> Void)?
    init(_ viewer: ViewerController) { self.viewer = viewer }
    static func existing(for viewer: ViewerController) -> ViewerMaskLayers? { viewer.layers }
    var shownSeriesInstanceUID: String? { viewer.currentImage()?.series?.uid }
}

@MainActor final class Panel {
    weak var viewer: ViewerController?
    let masks: ViewerMaskLayers
    let window: NSWindow? = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: .titled, backing: .buffered, defer: true)
    var segmentationRows: [MaskSegmentationListing.Row] = []
    var listedSeries: String?
    weak var listedOwner: DicomSeries?
    var listings = 0
    var phaseListing: Task<Void, Never>?
    init(_ viewer: ViewerController) {
        self.viewer = viewer
        masks = ViewerMaskLayers(viewer)
        viewer.layers = masks
        attach()
    }
    func masksChanged(closing: Bool) {}
    func reloadAll() { updateTitle() }
    func showSegmentations(_ rows: [MaskSegmentationListing.Row]) { segmentationRows = rows }
    static func row(_ summary: IsiXSegmentationSummary) -> MaskSegmentationListing.Row { .init(title: summary.title) }
    var shown: String { "\(window!.title) | \(segmentationRows.map(\.title).joined(separator: ","))" }
PANEL
}

@main @MainActor struct Driver {
    static var failed = false
    static func expect(_ panel: Panel, _ wanted: String, _ what: String) {
        if panel.shown != wanted { failed = true; print("\(what): \(panel.shown), not \(wanted)") }
    }
    static func main() async throws {
        let first = DicomSeries("A"), second = DicomSeries("B")
        let viewer = ViewerController([first, second, second])
        viewer.setMovieIndex(0)
        let panel = Panel(viewer), host = IsiXPluginHost.shared
        func settle(_ milliseconds: Int = 50) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }
        try await settle()
        expect(panel, "Masks — phase 0 | masks of A", "opened")

        viewer.setMovieIndex(1)
        expect(panel, "Masks — phase 1 | ", "another phase, at once")
        try await settle()
        expect(panel, "Masks — phase 1 | masks of B", "another phase")
        viewer.setMovieIndex(2)
        expect(panel, "Masks — phase 2 | masks of B", "another phase of the series")
        try await settle()
        if host.asked != ["A", "B"] { failed = true; print("the listings asked: \(host.asked)") }

        viewer.playing = true
        host.asked = []
        for turn in 0..<8 {
            viewer.setMovieIndex(Int16(turn % 3))
            expect(panel, "Masks — phase \(turn % 3) | ", "playing")
            try await settle(5)
        }
        viewer.setMovieIndex(2)
        viewer.playing = false
        try await settle(900)
        expect(panel, "Masks — phase 2 | masks of B", "stopped where it started")
        if host.asked != ["B"] { failed = true; print("listed while playing: \(host.asked)") }
        if !failed { print("ok") }
    }
}
'''
shown = member(read('ViewerController+FourDNavigation.swift'), 'func show(_ index: Int) {').rstrip().splitlines()
if 'ViewerMaskLayers.' not in shown[-2]:
    sys.exit('FAIL: the viewer no longer ends showing a phase by telling its Masks panel')
pieces = {
    'TELLS_PANEL': shown[-2] + '\n',
    'SET_PHASE': member(read('ViewerController+FourDNavigation.swift'), 'func setMovieIndex(_ i: Int16) {'),
    'PANEL': attach + ''.join(member(panel, signature) for signature in (
        'private func phaseShown() {', 'private func updateTitle() {', 'private func refreshSegmentations() {')),
}
for name, text in pieces.items():
    SOURCE = SOURCE.replace(f'\n{name}\n', '\n' + text)

with tempfile.TemporaryDirectory(prefix='horos-masks-phase-') as directory:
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
print('PASS: the title and the segmentation series of the Masks panel are those of the phase shown')
