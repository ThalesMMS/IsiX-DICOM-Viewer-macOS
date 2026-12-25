#!/usr/bin/env python3
"""Run SEG import/identity/commands/persistence against the existing volume session."""
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402  - ROIInterchange.swift writes IsiXROI's ROIInterchangeDocument
import subprocess
import tempfile
root = Path(__file__).resolve().parents[1]
driver = r'''
import Foundation
func expect(_ ok: Bool, _ reason: String) { if !ok { fatalError(reason) } }
let preferences = UserDefaults(suiteName: "org.horos.test.seg.\(UUID().uuidString)")!
let geometry = DicomSEGGeometry(rows: 2, columns: 2, frames: 2,
    spacingRow: 1, spacingCol: 1, sliceThickness: 2, origin: [0,0,0],
    orientation: [1,0,0,0,1,0], frameOfReferenceUID: "1.2.3.4",
    frameOrigins: [[0,0,0],[0,0,2]])
let refs = ["1.2.3.10", "1.2.3.11"], ctClass = "1.2.840.10008.5.1.4.1.1.2"
let identity = DicomSEGIdentity(sopInstanceUID: "1.2.3.5", seriesInstanceUID: "1.2.3.6",
    studyInstanceUID: "1.2.3", frameOfReferenceUID: geometry.frameOfReferenceUID, sourceSOPInstanceUIDs: refs,
    sourceSeries: [DicomSEGSourceSeries(seriesInstanceUID: "", instances: refs.map { DicomSEGSourceInstance(sopInstanceUID: $0, sopClassUID: ctClass) })])
let segment = DicomSEGSegment(number: 1, label: "Tube", trackingUID: "1.2.3.7",
    color: (1,0,0), visible: true, kind: .binary, algorithm: "MANUAL", provenance: "synthetic",
    referencedSOPInstanceUIDs: refs, frames: [Data([1,1,1,1]),Data([1,1,1,1])], maximumFractionalValue: 1)
var document = DicomSEGDocument(identity: identity, geometry: geometry, kind: .binary,
    segments: [segment], diagnoses: [], sourceBytes: nil)
let encoded = try DicomSEGCodec.encode(document)
let registry = VolumeSessionRegistry()
let volumeIdentity = VolumeIdentity(studyInstanceUID: "1.2.3", seriesInstanceUID: "1.2.3.8",
    frameOfReferenceUID: "1.2.3.4", timeIndex: 0, generation: 0)!
let volume = registry.open(identity: volumeIdentity, owner: "viewer")!
let session = SEGViewerSession(volume: volume, sourceSOPInstanceUIDs: refs, preferences: preferences)
expect(session.load(encoded) == nil, "matching source SEG opens")
expect(session.snapshots.count == 1 && session.snapshots[0].mesh.closed, "actual shared mesh")
expect(!session.canUndo, "load has no synthetic commands")
let firstMesh = session.snapshots[0].mesh
session.rename(1, label: "Edited")
session.recolor(1, red: 0, green: 1, blue: 0)
session.setOpacity(1, opacity: 0.3)
session.undo(); expect(session.snapshots[0].opacity == 1, "opacity uses store undo")
session.redo(); expect(session.snapshots[0].opacity == 0.3, "opacity redo")
session.duplicate(1); expect(session.snapshots.count == 2, "duplicate shared command")
expect(session.snapshots[1].trackingUID != session.snapshots[0].trackingUID, "duplicate own identity")
expect(session.snapshots[1].opacity == 0.3, "duplicate presentation follows source")
session.setVisible(1, visible: false)
expect(session.snapshots.allSatisfy { $0.mesh === firstMesh }, "commands on the presentation make a mesh again")
let derived = try session.exportDerived()
let reopened = SEGViewerSession(volume: volume, sourceSOPInstanceUIDs: refs, preferences: preferences)
expect(reopened.load(derived) == nil, "derived SEG reopens")
expect(reopened.snapshots[0].label == "Edited", "name persists")
expect(abs(reopened.snapshots[0].green - 1) <= 1.0 / 255, "color persists through 16-bit PCS CIELab")
expect(reopened.snapshots[0].opacity == 0.3 && !reopened.snapshots[0].visible, "presentation persists by tracking UID")
expect(!reopened.canUndo, "restored presentation has no fake undo")
expect(DicomSEGCodec.decode(encoded).segments[0].label == "Tube", "source unchanged")
session.remove(1); expect(session.snapshots.count == 1, "remove shared command")
session.undo(); expect(session.snapshots.count == 2, "undo restores actor source")
let before = session.snapshots.map(\.trackingUID)
expect(session.load(Data([0])) != nil, "malformed refused")
expect(session.snapshots.map(\.trackingUID) == before, "failed import transactional")
// Read on another thread and shown afterwards: a reading that was stopped, at any point, or whose volume closed meanwhile changes nothing.
let reader = session.reader(sliceOrigins: [])
var parts: [Double] = []
guard case .surfaces(let read) = reader.read(encoded, goesOn: { parts.append($0); return true }) else { fatalError("a valid file is read") }
expect(parts.count > 3 && parts == parts.sorted() && parts.first == 0 && parts.last == 1, "progress \(parts)")
for limit in parts.indices {
    var told = 0
    guard case .stopped = reader.read(encoded, goesOn: { _ in told += 1; return told <= limit }) else { fatalError("the reading went on after \(limit) parts") }
    expect(told == limit + 1, "asked \(told) times, stopped at the \(limit + 1)th")
}
expect(session.snapshots.map(\.trackingUID) == before, "reading shows nothing by itself")
let elsewhereIdentity = VolumeIdentity(studyInstanceUID: "1.2.3", seriesInstanceUID: "1.2.3.8", frameOfReferenceUID: "1.2.3.4", timeIndex: 1, generation: 0)!
let otherVolume = registry.open(identity: elsewhereIdentity, owner: "viewer 2")!
let otherSession = SEGViewerSession(volume: otherVolume, sourceSOPInstanceUIDs: refs, preferences: preferences)
expect(otherSession.load(encoded) == nil && otherSession.snapshots.count == 1, "the SEG open while another is read")
let kept = otherSession.snapshots
registry.invalidateVolume(elsewhereIdentity)
expect(otherSession.show(read) != nil && otherSession.snapshots == kept, "what was read for a volume that changed is not shown")
registry.close(otherVolume)
let shownLater = SEGViewerSession(volume: volume, sourceSOPInstanceUIDs: refs, preferences: preferences)
expect(shownLater.show(read) == nil && shownLater.snapshots.map(\.label) == ["Tube"] && shownLater.snapshots.map(\.opacity) == [0.3]
       && shownLater.snapshots[0].mesh === read.overlays[0].transfer, "what was read is shown, as its segments were left, with the meshes made then")
document.identity.studyInstanceUID = "9.8.7"
expect(session.load(try DicomSEGCodec.encode(document)) != nil, "wrong study refused")
document.identity.studyInstanceUID = identity.studyInstanceUID
document.geometry.frameOfReferenceUID = "9.8.7"
expect(session.load(try DicomSEGCodec.encode(document)) != nil, "wrong frame refused")
// The general list is written by series (PS 3.3 C.12.2): the image named here is of the open series, and is not open.
document.identity = identity; document.geometry = geometry; document.identity.sourceSOPInstanceUIDs = ["9.8.7"]
document.identity.sourceSeries = [DicomSEGSourceSeries(seriesInstanceUID: "1.2.3.8", instances: [DicomSEGSourceInstance(sopInstanceUID: "9.8.7", sopClassUID: ctClass)])]
expect(session.load(try DicomSEGCodec.encode(document)) != nil, "other source images refused")
// An identified ROI interchange document becomes a derived SEG in the same session.
let roiSeries = ROIInterchangeSeries()
roiSeries.studyInstanceUID = "1.2.3"; roiSeries.seriesInstanceUID = "1.2.3.8"; roiSeries.frameOfReferenceUID = "1.2.3.4"
for (index, sop) in refs.enumerated() {
    let image = ROIInterchangeImage()
    image.index = index; image.sopInstanceUID = sop; image.rows = 2; image.columns = 2
    image.pixelSpacingX = 1; image.pixelSpacingY = 1; image.sliceThickness = 2
    image.imagePosition = [0, 0, Double(index) * 2]; image.imageOrientation = [1, 0, 0, 0, 1, 0]
    if index == 0 {
        let roi = ROIInterchangeROI(); roi.name = "Legacy rect"; roi.typeCode = ROIInterchangeType.rectangle.rawValue
        roi.hasRect = true; roi.rect = NSRect(x: 0, y: 0, width: 2, height: 2); roi.red = 0; roi.green = 0; roi.blue = 1
        image.rois = [roi]
    }
    roiSeries.images.append(image)
}
let roiJSON = try ROIInterchange.encode(roiSeries, generator: "test")
let roiSession = SEGViewerSession(volume: volume, sourceSOPInstanceUIDs: refs, preferences: preferences)
expect(roiSession.load(roiJSON) == nil, "ROI interchange JSON converts to a derived SEG in the session")
expect(roiSession.snapshots.count == 1 && roiSession.snapshots[0].label == "Legacy rect", "converted ROI keeps its name")
expect(HorosLegacyROISeg.originalROI(from: roiSession.store!.document.segments[0]) != nil, "conversion stays reversible")
let typedstream = Data("streamtyped".utf8) + Data([0x84, 0x01, 0x40, 0x84, 0x84, 0x84, 0x07, 0x4e, 0x53, 0x41, 0x72, 0x72, 0x61, 0x79])
let typedstreamDiagnosis = roiSession.load(typedstream)
expect(typedstreamDiagnosis?.contains("identity") == true, "typedstream archives are refused for missing identity, not matched by name")
expect(roiSession.snapshots.count == 1, "refused archive keeps the previous document")
roiSeries.studyInstanceUID = "9.9.9"
expect(roiSession.load(try ROIInterchange.encode(roiSeries, generator: "test")) != nil, "ROI document from another study refused")
roiSession.close()
// A segmentation leaves out the frames in which it has no segment: each part keeps its own volume, on the
// slices of the open series and, when it is not on them, by the distance between its own. A series whose
// slices are unevenly spaced has none left out.
func placed(_ zs: [[Double]], thickness: Double, between: Double? = nil, slices: [Double]) throws -> (volumes: [Double], components: [Int]) {
    let all = zs.flatMap { $0 }
    let planes = zs.map { own in all.map { Data(repeating: own.contains($0) ? 1 : 0, count: 100) } }
    var sparse = DicomSEGDocument(identity: identity, geometry: DicomSEGGeometry(rows: 10, columns: 10, frames: all.count,
        spacingRow: 1, spacingCol: 1, sliceThickness: thickness, origin: [0, 0, all[0]], orientation: [1, 0, 0, 0, 1, 0],
        frameOfReferenceUID: "1.2.3.4", frameOrigins: all.map { [0, 0, $0] }), kind: .binary, segments: [], diagnoses: [], sourceBytes: nil)
    sparse.geometry.spacingBetweenSlices = between
    sparse.segments = planes.enumerated().map { index, frames in
        DicomSEGSegment(number: UInt16(index + 1), label: "Part", trackingUID: "1.2.3.7.\(index + 1)", color: (1, 0, 0), visible: true,
            kind: .binary, algorithm: "MANUAL", provenance: "synthetic", referencedSOPInstanceUIDs: all.map { _ in refs[0] },
            frames: frames, maximumFractionalValue: 1)
    }
    let origins = slices.map { [-50, -50, $0] }
    let opened = SEGViewerSession(volume: volume, sourceSOPInstanceUIDs: refs, preferences: preferences)
    let refusal = opened.load(try DicomSEGCodec.encode(sparse), sliceOrigins: origins)
    expect(refusal == nil, "omitted frames: \(refusal ?? "")")
    let volumes = opened.snapshots.map(\.mesh.maskVolumeCm3)
    for (mask, mesh) in zip(volumes, opened.snapshots.map(\.mesh.meshVolumeCm3)) { expect(abs(mask - mesh) < 1e-6, "mesh volume \(mesh), mask \(mask)") }
    // What is exported has the frames of the object, and no other.
    let exported = DicomSEGCodec.decode(try opened.exportDerived())
    expect(exported.geometry.frameOrigins == all.map { [0, 0, $0] } && exported.geometry.spacingBetweenSlices == between, "the export gained planes")
    let surfaces = HorosSEGSurfaceSet(store: opened.store!, sliceOrigins: origins)
    return (volumes, surfaces.overlays.map(\.inspection.componentCount))
}
func expectParts(_ found: (volumes: [Double], components: [Int]), _ volumes: [Double], _ components: [Int], _ what: String) {
    expect(zip(found.volumes, volumes).allSatisfy { abs($0 - $1) < 1e-6 } && found.components == components, "\(what): \(found)")
}
let series1mm = (0...60).map(Double.init)
for slices in [series1mm, series1mm.reversed(), []] {
    expectParts(try placed([[10, 11, 12, 40]], thickness: 1, slices: slices), [0.4], [2], "frames left out, \(slices.count) slices")
    expectParts(try placed([[40, 12, 11, 10]], thickness: 1, slices: slices), [0.4], [2], "frames left out, descending")
    expectParts(try placed([[10, 11], [40, 41]], thickness: 1, slices: slices), [0.2, 0.2], [1, 1], "a gap common to two segments")
    expectParts(try placed([[10, 12]], thickness: 1, slices: slices), [0.2], [2], "one frame left out")
}
expectParts(try placed([[8, 10, 15]], thickness: 3, slices: [8, 10, 15]), [1.05], [1], "a series spaced unevenly")
expectParts(try placed([[0, 7, 14, 42]], thickness: 5, slices: []), [2.8], [2], "slices spaced out")
expectParts(try placed([[0, 2.5, 5, 10]], thickness: 5, slices: []), [1.0], [2], "slices that overlap")
expectParts(try placed([[0, 40]], thickness: 5, between: 4, slices: []), [0.8], [2], "Spacing Between Slices stated")
// A single frame is as deep as the slices of the open series are apart where it is on one of them: 5 mm slices every
// 2.5 mm. By itself, with no series to ask or on none of its slices, it has its Slice Thickness.
for slices in [[0, 2.5, 5, 7.5], [7.5, 5, 2.5, 0]] {
    for z in slices { expectParts(try placed([[z]], thickness: 5, slices: slices), [0.25], [1], "one frame at \(z) of slices that overlap") }
    expectParts(try placed([[6]], thickness: 5, slices: slices), [0.5], [1], "one frame between two slices")
}
expectParts(try placed([[2.5]], thickness: 5, slices: [0, 2.5, 7.5]), [0.375], [1], "one frame of a series spaced unevenly")
for slices in [[], [5.0], [5.0, 5.0]] { expectParts(try placed([[5]], thickness: 5, slices: slices), [0.5], [1], "one frame and \(slices.count) slices to ask") }
let alone = DicomSEGGeometry(rows: 10, columns: 10, frames: 1, spacingRow: 1, spacingCol: 1, sliceThickness: 5, origin: [0, 0, 5],
    orientation: [1, 0, 0, 0, 1, 0], frameOfReferenceUID: "1.2.3.4", frameOrigins: [[0, 0, 5]])
expect(HorosSEGSurfacePlanes(alone, sliceOrigins: (0..<9).map { [Double($0) * 3, 0, 5 + Double($0) * 0.1] }).geometry == alone, "slices across the frame are taken for its neighbours")
// Frames grouped by segment, with none where a segment is empty: the segments reach the planes in any order.
func grouped(_ parts: [[(origin: [Double], ones: Int)]], tracking: [String]? = nil, sop: String = "1.2.3.50") throws -> Data {
    let one = DicomSEGGeometry(rows: 10, columns: 10, frames: 1, spacingRow: 1, spacingCol: 1, sliceThickness: 1, origin: [0, 0, 0],
        orientation: [1, 0, 0, 0, 1, 0], frameOfReferenceUID: "1.2.3.4", frameOrigins: [[0, 0, 0]])
    let whole = DicomSEGDocument(identity: identity, geometry: one, kind: .binary, segments: parts.indices.map { index in
        DicomSEGSegment(number: UInt16(index + 1), label: "Organ \(index + 1)", trackingUID: tracking?[index] ?? "1.2.3.9.\(index + 1)", color: (1, 0, 0),
            visible: true, kind: .binary, algorithm: "MANUAL", provenance: "synthetic", referencedSOPInstanceUIDs: [refs[0]],
            frames: [Data(repeating: 1, count: 100)], maximumFractionalValue: 1) }, diagnoses: [], sourceBytes: nil)
    var elements = DicomBinary.parse(try DicomSEGCodec.encode(whole)).filter { $0.group != 2 }
    func at(_ group: UInt16, _ element: UInt16) -> Int { elements.firstIndex { ($0.group, $0.element) == (group, element) }! }
    let frames = elements[at(0x5200, 0x9230)].items
    elements[at(0x5200, 0x9230)].items = parts.enumerated().flatMap { index, planes in planes.map { plane in
        frames[index].map { $0.element != 0x9113 ? $0 : DicomBinary.sq(0x0020, 0x9113, [[DicomBinary.ds(0x0020, 0x0032, plane.origin.map { "\($0)" }.joined(separator: "\\"))]]) }
    } }
    elements[at(0x0028, 0x0008)] = DicomBinary.is(0x0028, 0x0008, "\(parts.joined().count)")
    var bits = Data(repeating: 0, count: (parts.joined().count * 100 + 15) / 16 * 2)
    for (frame, plane) in parts.joined().enumerated() { for bit in frame * 100..<frame * 100 + plane.ones { bits[bit / 8] |= 1 << (bit % 8) } }
    elements[at(0x7FE0, 0x0010)].value = bits
    elements[at(0x0008, 0x0018)] = DicomBinary.ui(0x0008, 0x0018, sop)
    if tracking != nil {
        for index in elements[at(0x0062, 0x0002)].items.indices { elements[at(0x0062, 0x0002)].items[index].removeAll { ($0.element == 0x0020 || $0.element == 0x0021) && tracking![index].isEmpty } }
    }
    return try DicomBinary.file(classUID: DicomSEGCodec.sopClassUID, instanceUID: sop, dataset: elements)
}
func opened(_ data: Data) -> (session: SEGViewerSession, refusal: String?) {
    let session = SEGViewerSession(volume: volume, sourceSOPInstanceUIDs: refs, preferences: preferences)
    return (session, session.load(data, sliceOrigins: series1mm.map { [0, 0, $0] }))
}
// Plane z of segment n has 10 n + z voxels: each mask is known by its size.
func organ(_ number: Int, _ zs: [Int]) -> [(origin: [Double], ones: Int)] { zs.map { ([0, 0, Double($0)], number * 10 + $0) } }
for (first, second) in [([10, 11, 12], [9, 10, 11, 12, 13]), ([9, 10, 11, 12, 13], [10, 11, 12]), ([20, 21], [5, 6]), ([12, 11, 10], [13, 12, 11, 10, 9])] {
    let (session, refusal) = opened(try grouped([organ(1, first), organ(2, second)]))
    expect(refusal == nil, "segments on \(first) and \(second): \(refusal ?? "")")
    let document = session.store!.document
    for (segment, (number, zs)) in zip(document.segments, [(1, first), (2, second)]) {
        for (origin, frame) in zip(document.geometry.frameOrigins, segment.frames) {
            let z = Int(origin[2])
            expect(frame.filter { $0 > 0 }.count == (zs.contains(z) ? number * 10 + z : 0), "segment \(number) at \(z)")
        }
    }
    let volumes = session.snapshots.map(\.mesh.maskVolumeCm3), expected = [(1, first), (2, second)].map { number, zs in Double(zs.reduce(0) { $0 + number * 10 + $1 }) / 1000 }
    expect(zip(volumes, expected).allSatisfy { abs($0 - $1) < 1e-9 }, "segments on \(first) and \(second) have the volumes \(volumes), not \(expected)")
}
// Planes at one position but for a shift within them, or for the rounding of an oblique one, are refused in any order.
for other in [[3.0, 0, 10], [3, 0, 10.000001], [3, 0, 9.999999]] {
    expect(opened(try grouped([organ(1, [10, 11]), [(other, 20)], organ(3, [9])])).refusal == "The SEG planes are coincident or unordered.", "coincident planes at \(other)")
}
// Tracking UID is optional: a segment without one is the same one when the file is opened again, and not that of another file.
let untracked = try grouped([organ(1, [10, 11]), organ(2, [11, 12]), organ(3, [12])], tracking: ["", "1.2.3.9.2", ""])
expect(DicomSEGCodec.decode(untracked).segments.map(\.trackingUID) == ["", "1.2.3.9.2", ""], "the object states one Tracking UID")
let (presented, presentedRefusal) = opened(untracked)
expect(presentedRefusal == nil, "no Tracking UID: \(presentedRefusal ?? "")")
presented.setOpacity(1, opacity: 0.25); presented.setVisible(3, visible: false)
let (again, againRefusal) = opened(untracked)
expect(againRefusal == nil && again.snapshots.map(\.opacity) == [0.25, 1, 1] && again.snapshots.map(\.visible) == [true, true, false], "opacity and visibility of segments without Tracking UID")
expect(again.snapshots[0].trackingUID.range(of: "^2[.]25[.][1-9][0-9]*$", options: .regularExpression) != nil && again.snapshots[0].trackingUID.count <= 64, "\(again.snapshots[0].trackingUID) is not a UID")
let (fellow, _) = opened(try grouped([organ(1, [10, 11])], tracking: [""], sop: "1.2.3.51"))
expect(fellow.snapshots.map(\.opacity) == [1], "the segment of another file has its presentation")
let (derivedAgain, derivedRefusal) = opened(try presented.exportDerived())
expect(derivedRefusal == nil && derivedAgain.snapshots.map(\.opacity) == [0.25, 1, 1], "the derived object does not reopen as it was: \(derivedRefusal ?? "\(derivedAgain.snapshots.map(\.opacity))")")
expect(derivedAgain.store!.document.segments.map(\.frames) == presented.store!.document.segments.map(\.frames), "the derived object has other masks")
presented.remove(1); presented.remove(2)
expect(opened(try presented.exportDerived()).session.snapshots.map(\.mesh.maskVolumeCm3) == [0.042], "one segment of three exported alone")
expect(opened(try grouped([organ(1, [10]), organ(2, [11])], tracking: ["1.2.3.9.1", "1.2.3.9.1"])).refusal?.contains("duplicated") == true, "a Tracking UID of two segments")
// Voxels in contact at an edge alone, in a slice or between two: valid masks, beside a smooth segment or by themselves.
func contact(_ voxels: [(x: Int, y: Int, z: Int)]) throws -> [Data] {
    var frames = Array(repeating: Data(repeating: 0, count: 100), count: 3)
    for (x, y, z) in voxels { frames[z][y * 10 + x] = 1 }
    return frames
}
for (what, voxels) in [("in a slice", [(2, 2, 1), (3, 3, 1)]), ("between two slices", [(2, 2, 0), (3, 2, 1)]), ("across the rows", [(2, 2, 1), (2, 3, 2)]),
                       ("four times", [(2, 2, 1), (3, 3, 1), (4, 2, 1), (3, 1, 1)])] {
    var touching = DicomSEGDocument(identity: identity, geometry: DicomSEGGeometry(rows: 10, columns: 10, frames: 3, spacingRow: 1, spacingCol: 1,
        sliceThickness: 1, origin: [0, 0, 0], orientation: [1, 0, 0, 0, 1, 0], frameOfReferenceUID: "1.2.3.4", frameOrigins: [[0, 0, 0], [0, 0, 1], [0, 0, 2]]),
        kind: .binary, segments: [], diagnoses: [], sourceBytes: nil)
    let smooth = Array(repeating: Data((0..<100).map { (4..<8).contains($0 % 10) && (4..<8).contains($0 / 10) ? 1 : 0 }), count: 3)
    touching.segments = [smooth, try contact(voxels)].enumerated().map { index, frames in
        DicomSEGSegment(number: UInt16(index + 1), label: "Part", trackingUID: "1.2.3.6.\(index + 1)", color: (1, 0, 0), visible: true, kind: .binary,
            algorithm: "MANUAL", provenance: "synthetic", referencedSOPInstanceUIDs: Array(repeating: refs[0], count: 3), frames: frames, maximumFractionalValue: 1)
    }
    let (session, refusal) = opened(try DicomSEGCodec.encode(touching))
    expect(refusal == nil && session.snapshots.count == 2, "voxels in contact at an edge \(what): \(refusal ?? "\(session.snapshots.count) segments")")
    expect(zip(session.snapshots.map(\.mesh.maskVolumeCm3), [0.048, Double(voxels.count) / 1000]).allSatisfy { abs($0 - $1) < 1e-9 }, "volumes with voxels in contact \(what)")
    let mesh = HorosSEGSurface.extract(segment: touching.segments[1], geometry: touching.geometry)
    expect(abs((ROISurfaceAlgorithm.watertightVolumeCm3(mesh) ?? 0) - Double(voxels.count) / 1000) < 1e-9 && !ROISurfaceAlgorithm.isClosed(mesh), "the surface \(what) is not a manifold and encloses its voxels")
    // A face missing, at the contact or away from it, is an opening; so is a face written twice.
    for index in mesh.faces.indices {
        var open = mesh; open.faces.remove(at: index)
        expect(ROISurfaceAlgorithm.watertightVolumeCm3(open) == nil, "a surface without its face \(index)")
        open.faces += [mesh.faces[index], mesh.faces[index]]
        expect(ROISurfaceAlgorithm.watertightVolumeCm3(open) == nil, "a surface with its face \(index) twice")
    }
    // Every face twice has no opening, and is twice the mask: refused by its volume.
    let twice = ROISurfaceAlgorithm.watertightVolumeCm3(ROISurfaceMesh(vertices: mesh.vertices, faces: mesh.faces + mesh.faces))!
    expect(!HorosSEGSurface.volumeIsCoherent(meshCm3: twice, maskCm3: Double(voxels.count) / 1000), "a surface written twice")
}
for (faces, what) in [([], "no face"), ([(0, 1, 1)], "a face of two vertices"), ([(0, 1, 9)], "a vertex that is not there")] as [([(Int, Int, Int)], String)] {
    expect(ROISurfaceAlgorithm.watertightVolumeCm3(ROISurfaceMesh(vertices: Array(repeating: .zero, count: 4), faces: faces)) == nil, what)
}
// ROIs of a series of 60 slices, 1 mm apart, from its JSON document: a ROI has the volume of its slice, whatever the
// slices without one around it. Of two time points, whose slices are at the same places, the one open is imported.
func slice(_ index: Int, phase: Int = 0) -> ROIInterchangeImage {
    let image = ROIInterchangeImage()
    image.index = index; image.temporalIndex = phase; image.sopInstanceUID = "1.2.3.\(phase + 20).\(index)"; image.rows = 16; image.columns = 16
    image.pixelSpacingX = 1; image.pixelSpacingY = 1; image.sliceThickness = 1
    image.imagePosition = [0, 0, Double(index)]; image.imageOrientation = [1, 0, 0, 0, 1, 0]
    let roi = ROIInterchangeROI(); roi.name = "\(phase):\(index)"; roi.typeCode = ROIInterchangeType.rectangle.rawValue
    roi.hasRect = true; roi.rect = NSRect(x: 2, y: 2, width: 10, height: 10); image.rois = [roi]
    return image
}
func imported(_ images: [ROIInterchangeImage], phase: Int = 0) throws -> (session: SEGViewerSession, refusal: String?) {
    let series = ROIInterchangeSeries()
    series.studyInstanceUID = "1.2.3"; series.seriesInstanceUID = "1.2.3.8"; series.frameOfReferenceUID = "1.2.3.4"; series.images = images
    let opened = SEGViewerSession(volume: volume, sourceSOPInstanceUIDs: (0..<60).map { "1.2.3.\(phase + 20).\($0)" }, preferences: preferences)
    return (opened, opened.load(try ROIInterchange.encode(series, generator: nil), sliceOrigins: (0..<60).map { [0, 0, Double($0)] }))
}
func positions(_ session: SEGViewerSession) -> [Double] {
    let document = session.store!.document
    return document.segments.flatMap { segment in segment.frames.indices.filter { index in segment.frames[index].contains { $0 > 0 } }.map { document.geometry.frameOrigins[$0][2] } }
}
for slices in [[0, 1, 2, 3], [40, 41, 42, 43], [1, 2, 3, 4], [0, 20], [10, 20, 50]] {
    let (opened, refusal) = try imported(slices.map { slice($0) })
    expect(refusal == nil && positions(opened) == slices.map(Double.init), "ROIs of the slices \(slices): \(refusal ?? "\(positions(opened))")")
    let volumes = opened.snapshots.map(\.mesh.maskVolumeCm3)
    expect(volumes.count == slices.count && volumes.allSatisfy { abs($0 - 0.1) < 1e-9 }, "ROIs of the slices \(slices) have the volumes \(volumes)")
}
let bothPhases = [slice(4), slice(9), slice(4, phase: 1), slice(6, phase: 1)]
let (late, lateRefusal) = try imported(bothPhases, phase: 1)
expect(lateRefusal == nil && late.snapshots.map(\.label) == ["1:4", "1:6"] && positions(late) == [4, 6], "the time point open: \(lateRefusal ?? "\(late.snapshots.map(\.label))")")
let (_, elsewhere) = try imported(bothPhases, phase: 2)
expect(elsewhere?.contains("4D phases") == true, "no ROI of the time point open: \(elsewhere ?? "imported")")

registry.invalidateVolume(volumeIdentity)
expect(!session.isCurrent && session.load(encoded) != nil, "stale volume cannot load")
session.rename(1, label: "Invalid")
expect(session.snapshots[0].label == "Edited", "stale view cannot edit")
session.close(); expect(session.snapshots.isEmpty && session.store == nil, "close drops meshes/store")
registry.close(volume); expect(registry.openSessionCount == 0, "same registry closes owner")
print("PASS: ROI interchange JSON converts through the legacy converter and typedstream is refused; SEG session shares volume identity and commands; opacity undo, source preservation, transactional refusal, derived/presentation reopen, frames left out and stale/close cleanup")
'''
with tempfile.TemporaryDirectory(prefix='horos-seg-session-') as folder:
    tmp = Path(folder); (tmp/'main.swift').write_text(driver)
    subprocess.run(['xcrun','swiftc',*isix_modules.module_flags('IsiXROI',tmp/'modules'),*isix_modules.module_flags('IsiXDICOMFile',tmp/'modules'),*[str(root/'Horos/Sources'/name) for name in
        ('VolumeSession.swift','DicomSEG.swift','ROISurfaceAlgorithm.swift','HorosSEGSurface.swift','SEGViewerSession.swift',
         'ROIInterchange.swift','ROIArchiveFormat.swift','HorosLegacyROISeg.swift')],
        str(tmp/'main.swift'),'-o',str(tmp/'test')],check=True)
    subprocess.run([str(tmp/'test')],check=True)
