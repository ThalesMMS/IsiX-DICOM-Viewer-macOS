#!/usr/bin/env python3
"""The files the surface rendering window exports: the 3D formats and STL.

The methods of SRView+Export.swift are compiled as they stand over doubles of
the scene, the ROI volumes, the save panel and the alerts.

- An STL file holds the surfaces of the series and the volumes of ROIs shown in
  the ROI Manager, which were left out without a word. A volume that is hidden,
  not in the scene or never shown stays out, and is not built for the export;
  the volumes alone make a file; the picks keep to the surfaces of the series.
- With no surface shown, before the save panel or behind it, an alert says so and
  no file is written.
- An export that fails says why, once the window of progress is closed, and leaves
  no file, or the earlier one, in the place chosen. It used to end as if it had
  written the file.
"""
import private_tmpdir  # noqa: F401  (swiftc leaves folders in TMPDIR)
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def member(path, signature):
    source = (root / path).read_text(encoding='utf-8')
    start = source.index(signature)
    return source[start:source.index('\n    }\n', start) + 7].replace('@IBAction ', '')


# What puts the file in its place, of the module IsiXDatabase.
PUBLICATION = ('SceneFileExport.swift', 'ExportPublication.swift', 'VolumeRename.swift')
SR = 'Horos/Sources/SRView+Export.swift'
METHODS = '\n'.join(member(SR, signature) for signature in (
    '    var surfacesForExport', '    private var noSurfaceToExport', '    private func tellExportFailure(', '    @IBAction @objc(export3DFileFormat:)'))

PROGRAM = r'''
import AppKit
import UniformTypeIdentifiers

@MainActor var failed = false
@MainActor func check(_ condition: Bool, _ what: String) { if !condition { failed = true; print("FAIL: " + what) } }

@MainActor enum Log {
    static var alerts: [String] = [], saved: [String] = [], panels = 0
    static var behindThePanel: () -> Void = {}, breaks = false
    static let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    static var destination = folder.appendingPathComponent("3DFile.stl")
    /// What the adapter does: a part of the file is there when VTK fails.
    static func write(_ actors: [IsiXVTKActor], to path: String) throws {
        try Data("mesh".utf8).write(to: URL(fileURLWithPath: path))
        if breaks { throw CocoaError(.fileWriteOutOfSpace) }
        saved = actors.map(\.name)
    }
}
enum HorosAlertPanel {
    @MainActor @discardableResult static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        check(WaitRendering.open == 0, "an alert over the window of progress")
        Log.alerts.append(message)
        return 1
    }
}
@MainActor func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) { body() }
@MainActor final class NSSavePanel {
    var canSelectHiddenExtension = false, allowedContentTypes: [UTType] = [], nameFieldStringValue = ""
    var url: URL? { Log.destination }
    func begin(_ handler: (NSApplication.ModalResponse) -> Void) {
        Log.panels += 1
        Log.behindThePanel()
        handler(.OK)
    }
}
@MainActor final class WaitRendering {
    static var open = 0
    init?(_ message: String) {}
    func showWindow(_ sender: Any?) { Self.open += 1 }
    func close() { Self.open -= 1 }
}
enum IsiXVTKError: Error { case unavailable }
final class IsiXVTKActor {
    let name: String
    init(_ name: String) { self.name = name }
}
@MainActor final class IsiXVTKScene {
    enum Format { case RIB, VRML, inventor, OBJ }
    var actors: [IsiXVTKActor] = []
    func contains(_ actor: IsiXVTKActor) -> Bool { actors.contains { $0 === actor } }
    func export(_ format: Format, to path: String) throws { try Log.write(actors, to: path) }
    static func writeSTL(of actors: [IsiXVTKActor], to path: String) throws {
        if actors.isEmpty { throw IsiXVTKError.unavailable }
        try Log.write(actors, to: path)
    }
}
@MainActor final class ROIVolume {
    let name: String, isShown: Bool
    private(set) var actor: IsiXVTKActor?
    init(_ name: String, visible: Bool, built: Bool) {
        (self.name, isShown) = (name, visible)
        if built { actor = IsiXVTKActor(name) }
    }
    func visible() -> Bool { isShown }
    func isRoiVolumeActorComputed() -> Bool { actor != nil }
    var surfaceActor: IsiXVTKActor? {
        if actor == nil { actor = IsiXVTKActor(name) }
        return actor
    }
}
@MainActor final class SRController {
    var volumes: [ROIVolume]? = []
    func roiVolumes() -> [Any]! { volumes }
}
@MainActor final class SRView {
    let scene = IsiXVTKScene()
    var controller: SRController? = SRController()
    var surfaces: [IsiXVTKActor] = []
    var horosOrientationCubeShown = true
    func switchOrientationWidget(_ sender: Any?) { horosOrientationCubeShown.toggle() }
METHODS
}

@MainActor func surfaces() {
    let view = SRView(), menu = NSMenuItem()
    func export(_ tag: Int) {
        (Log.alerts, Log.saved, Log.panels) = ([], [], 0)
        menu.tag = tag
        view.export3DFileFormat(menu)
        check(view.horosOrientationCubeShown && WaitRendering.open == 0, "the cube or the window of progress is not as it was")
    }
    let bone = IsiXVTKActor("bone"), outline = IsiXVTKActor("outline")
    let tumour = ROIVolume("tumour", visible: true, built: true), hidden = ROIVolume("hidden", visible: false, built: true)
    let removed = ROIVolume("removed", visible: true, built: true), unseen = ROIVolume("unseen", visible: true, built: false)
    view.surfaces = [bone]
    view.scene.actors = [outline, bone, tumour.surfaceActor!, hidden.surfaceActor!]
    view.controller?.volumes = [tumour, hidden, removed, unseen]

    export(5)
    check(Log.saved == ["bone", "tumour"] && Log.alerts.isEmpty, "a surface and a volume of ROIs in STL: \(Log.saved)")
    check(!unseen.isRoiVolumeActorComputed(), "the export builds a volume that was never shown")
    check(view.surfaces.map(\.name) == ["bone"], "the picks take the volumes of ROIs")
    export(4)
    check(Log.saved == ["outline", "bone", "tumour", "hidden"], "OBJ is of the whole scene: \(Log.saved)")

    view.surfaces = []
    export(5)
    check(Log.saved == ["tumour"] && Log.alerts.isEmpty, "a volume of ROIs alone in STL: \(Log.saved)")

    view.controller?.volumes = [hidden]
    export(5)
    check(Log.saved.isEmpty && Log.alerts.count == 1 && Log.panels == 0, "no surface shown: \(Log.saved) \(Log.alerts), \(Log.panels) panel(s)")
    view.controller?.volumes = nil
    export(5)
    check(Log.saved.isEmpty && Log.alerts.count == 1, "no surface and no list of volumes: \(Log.saved) \(Log.alerts)")

    view.surfaces = [bone]
    Log.behindThePanel = { view.surfaces = [] }
    export(5)
    Log.behindThePanel = {}
    check(Log.saved.isEmpty && Log.alerts.count == 1 && Log.alerts[0].hasPrefix("No surface is shown") && Log.panels == 1,
          "the last surface gone behind the panel: \(Log.saved) \(Log.alerts)")

    // A failure, over an earlier file and where there is none.
    let files = FileManager.default
    for (name, tag) in [("3DFile.stl", 5), ("other.obj", 4), ("other.wrl", 2)] {
        Log.destination = Log.folder.appendingPathComponent(name)
        try? files.removeItem(at: Log.destination)
        for earlier in [nil, Data("earlier".utf8)] as [Data?] {
            try? earlier?.write(to: Log.destination)
            view.surfaces = [bone]
            Log.breaks = true
            export(tag)
            Log.breaks = false
            check(Log.alerts.count == 1 && Log.alerts[0].hasPrefix("The 3D file could not be written: ") && Log.alerts[0].count > 40,
                  "\(name), a failure: \(Log.alerts)")
            check((try? Data(contentsOf: Log.destination)) == earlier, "\(name): a failure changes the place chosen")
        }
        export(tag)
        check(Log.alerts.isEmpty && (try? Data(contentsOf: Log.destination)) == Data("mesh".utf8), "\(name): \(Log.alerts)")
    }
    // A folder that takes no file.
    try! files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: Log.folder.path)
    Log.destination = Log.folder.appendingPathComponent("refused.stl")
    export(5)
    try! files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Log.folder.path)
    check(Log.alerts.count == 1 && !files.fileExists(atPath: Log.destination.path), "a folder that cannot be written: \(Log.alerts)")
}
MainActor.assumeIsolated {
    surfaces()
    if failed { exit(1) }
}
print("PASS: an STL file holds the surfaces and the volumes of ROIs shown, none is written without one, and a failure is told")
'''

with tempfile.TemporaryDirectory(prefix='horos-surface-exports-') as directory:
    folder = Path(directory)
    (folder / 'files').mkdir()
    (folder / 'main.swift').write_text(PROGRAM.replace('METHODS', METHODS), encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'),
                    *[str(root / 'Modules/IsiXDatabase/Sources' / name) for name in PUBLICATION], '-o', str(folder / 'test')], check=True)
    raise SystemExit(subprocess.run([str(folder / 'test'), str(folder / 'files')], timeout=60).returncode)
