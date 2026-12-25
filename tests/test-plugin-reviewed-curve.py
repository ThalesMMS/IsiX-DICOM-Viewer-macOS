#!/usr/bin/env python3
"""Check the optional curved MPR endpoint and its patient-space contract."""
from pathlib import Path
import subprocess
import tempfile

import private_tmpdir  # noqa: F401

root = Path(__file__).resolve().parents[1]
kit = root / 'IsiXPluginKit/Sources'
mpr = (kit / 'IsiXMPR.swift').read_text()
image = (kit / 'IsiXImage.swift').read_text()
database = (kit / 'IsiXDatabaseAccess.swift').read_text()
adapter = (root / 'Horos/Sources/IsiXViewerAdapter.swift').read_text()
adapter = adapter[adapter.index('extension IsiXViewerAdapter: IsiXCurvedMPRBackend'):]
source_check = adapter[adapter.index('        let changed ='):adapter.index('        try checkSource(afterOpening: false)')]
bridge = mpr[mpr.index('@_spi(IsiXHost) @MainActor public protocol IsiXCurvedMPRBackend'):mpr.index('extension IsiXPluginContext {')]
client = mpr[mpr.index('    /// Tests the host endpoint'):mpr.index('    public func observeMPR(')]
geometry = image[image.index('public struct IsiXVector3'):image.index('/// Pixels the plugin owns:')]
uid = database[database.index('    nonisolated static func isValidUID'):database.index('    internal func backend()')]

# The framework exports its stub into the caller. Build that same stub with
# and without the Objective-C entry class, as well as without its backend.
source = r'''
import Foundation
''' + geometry + '''
enum IsiXDatabase {
''' + uid + '''
}
enum IsiXPluginError: Error { case viewerClosed, pluginInactive, unauthorized, invalidValue(String) }
enum IsiXCapability { case viewerRead, viewerMPR, viewerMPRDrive }
public final class IsiXViewer { let id = 7 }
@MainActor public final class IsiXPluginContext {
    var active = true
    var missing: IsiXCapability?
    var backend: AnyObject?
    var host: IsiXPluginContext { self }
    func viewer(withID id: Int) -> AnyObject? { id == 7 ? backend : nil }
    func requireActive() throws { if !active { throw IsiXPluginError.pluginInactive } }
    func requireCapability(_ cap: IsiXCapability) throws {
        if missing == cap { throw IsiXPluginError.unauthorized }
    }
''' + client + '''
}
#if CURRENT_HOST
''' + bridge + '''
final class DCMPix: NSObject {
    let plane: IsiXImageGeometry
    init(_ plane: IsiXImageGeometry) { self.plane = plane }
    var isRGB = false
    var hasSource = true
    func imageObj() -> DCMPix? { hasSource ? self : nil }
    var series: DCMPix? { self }
    var study: DCMPix? { self }
    var seriesDICOMUID: String? = "1.2.3", seriesInstanceUID = "1.2.3", studyInstanceUID = "1.2"
}
struct Stack {
    let planes: [IsiXImageGeometry]
    var horos_blending: NSObject? = nil
    var currentPhase = 3, summarySeries = "1.2.3"
    var edit: (DCMPix) -> Void = { _ in }
    func pixList(_ phase: Int) -> NSArray? {
        let slices = planes.map(DCMPix.init)
        edit(slices[1])
        return slices as NSArray
    }
    static func geometry(of pix: DCMPix) -> IsiXImageGeometry { pix.plane }
    func check(_ geometry: [IsiXImageGeometry], afterOpening: Bool) throws {
        let source = self, phase = 3, studyInstanceUID = "1.2", seriesInstanceUID = "1.2.3"
        func seriesSummary() throws -> (currentPhase: Int, sliceCount: Int, studyInstanceUID: String, seriesInstanceUID: String) {
            (currentPhase, planes.count, studyInstanceUID, summarySeries)
        }
''' + source_check + '''
        try checkSource(afterOpening: afterOpening)
    }
}
@MainActor final class Endpoint: IsiXCurvedMPRBackend {
    var accepted: [IsiXVector3] = []
    func openCurvedMPR(studyInstanceUID: String, seriesInstanceUID: String, phase: Int,
                       geometry: [IsiXImageGeometry], patientPoints: [IsiXVector3]) throws {
        guard accepted.isEmpty, studyInstanceUID == "1.2", seriesInstanceUID == "1.2.3",
              phase == 3, geometry.count == 4 else { throw IsiXPluginError.invalidValue("stale") }
        accepted = patientPoints
    }
}
#endif
@main struct Validate {
    @MainActor static func main() throws {
        let context = IsiXPluginContext(), viewer = IsiXViewer()
        let geometry = (0..<4).map { index in
            IsiXImageGeometry(columns: 11, rows: 17, columnSpacing: 0.5, rowSpacing: 1.5,
                imagePosition: .init(x: 5, y: 24, z: 9 - Double(index) * 3),
                rowDirection: .init(x: -1, y: 0, z: 0), columnDirection: .init(x: 0, y: -1, z: 0),
                sliceThickness: 3, sliceInterval: -3, sliceLocation: 9 - Double(index) * 3)
        }
        let path = [IsiXVector3(x: 5, y: 24, z: 9), IsiXVector3(x: 3, y: 10, z: 7), IsiXVector3(x: 0, y: 0, z: 0)]
        func attempt(_ points: [IsiXVector3], phase: Int = 3) throws -> Bool {
            try context.openCurvedMPR(in: viewer, studyInstanceUID: "1.2", seriesInstanceUID: "1.2.3",
                                      phase: phase, geometry: geometry, patientPoints: points)
        }
        context.backend = NSObject()
        precondition(!context.canOpenCurvedMPR(in: viewer))
        let unsupported = try attempt(path)
        precondition(!unsupported)
        #if CURRENT_HOST
        try Stack(planes: geometry).check(geometry, afterOpening: false)
        func refuses(_ stack: Stack, _ cause: String) throws {
            for opened in [false, true] {
                do { try stack.check(geometry, afterOpening: opened); fatalError("accepted " + cause) }
                catch IsiXPluginError.invalidValue(let message) {
                    precondition(message.lowercased().contains(cause) && !message.contains("1.2"))
                }
            }
        }
        try refuses(Stack(planes: geometry, horos_blending: NSObject()), "fusion")
        try refuses(Stack(planes: geometry, currentPhase: 1), "phase")
        try refuses(Stack(planes: geometry, summarySeries: "1.2.4"), "series")
        try refuses(Stack(planes: Array(geometry.dropLast())), "slice count")
        try refuses(Stack(planes: geometry, edit: { $0.isRGB = true }), "grayscale")
        try refuses(Stack(planes: geometry, edit: { $0.hasSource = false }), "identify")
        try refuses(Stack(planes: geometry, edit: { $0.seriesDICOMUID = "1.2.4" }), "series")
        try refuses(Stack(planes: geometry, edit: { $0.studyInstanceUID = "1.2.5" }), "study")
        var flipped = Array(geometry.reversed())
        for i in flipped.indices { flipped[i].sliceInterval *= -1 }
        try Stack(planes: flipped).check(geometry, afterOpening: true)
        do { try Stack(planes: flipped).check(geometry, afterOpening: false); fatalError("stale order") }
        catch IsiXPluginError.invalidValue {}
        flipped[2].imagePosition.z += 0.5
        do { try Stack(planes: flipped).check(geometry, afterOpening: true); fatalError("displaced plane") }
        catch IsiXPluginError.invalidValue {}
        let endpoint = Endpoint()
        context.backend = endpoint
        for missing: IsiXCapability in [.viewerRead, .viewerMPR, .viewerMPRDrive] {
            context.missing = missing
            precondition(!context.canOpenCurvedMPR(in: viewer))
            do { _ = try attempt(path); fatalError("missing permission") } catch IsiXPluginError.unauthorized {}
        }
        context.missing = nil
        precondition(context.canOpenCurvedMPR(in: viewer))
        for bad in [path[0], .init(x: 2, y: 0, z: 10), .init(x: 6, y: 5, z: 4),
                    .init(x: 3, y: -2, z: 0), .init(x: .nan, y: 2, z: 1)] {
            do { _ = try attempt(path + [bad]); fatalError("invalid node") } catch IsiXPluginError.invalidValue {}
        }
        do { _ = try attempt(path, phase: 2); fatalError("phase") } catch IsiXPluginError.invalidValue {}
        precondition(endpoint.accepted.isEmpty)
        let opened = try attempt(path)
        precondition(opened && endpoint.accepted == path)
        do { _ = try attempt(Array(path.reversed())); fatalError("existing path") } catch IsiXPluginError.invalidValue {}
        precondition(endpoint.accepted == path)
        context.active = false
        precondition(!context.canOpenCurvedMPR(in: viewer))
        do { _ = try attempt(path); fatalError("inactive") } catch IsiXPluginError.pluginInactive {}
        #endif
    }
}
'''
with tempfile.TemporaryDirectory(prefix='curve-plugin-') as work:
    run = Path(work) / 'probe'
    entry = run.with_suffix('.swift')
    entry.write_text(source)
    for flags in ([], ['-D', 'CURRENT_HOST']):
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library',
                        *flags, entry, '-o', run], check=True)
        subprocess.run([run], check=True)
print('Reviewed curved MPR passed with and without the host endpoint, including anisotropic reversed geometry.')
