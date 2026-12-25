#!/usr/bin/env python3
"""Inspect authored GSPS and Comprehensive SR with independent synthetic input."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from python_with import require

root = Path(__file__).resolve().parents[1]
require('import pydicom')
python = sys.executable
from pydicom import Dataset, dcmread

harness = r'''
import DicomData
import CoreGraphics
import Foundation

typealias D = DICOMDerivedDocument
typealias R = DICOMLinearReport
let folder = URL(fileURLWithPath:CommandLine.arguments[1])
func file(_ name: String) -> URL { folder.appendingPathComponent(name+".dcm") }
func refuse(_ work: () throws -> Void) {
    do { try work(); fatalError("unexpected acceptance") } catch {}
}
let single = try D.Source(url:file("ct1"),frame:1)
let multi = try D.Source(url:file("ct3"),frame:3)
refuse { _ = try D.Source(url:file("ct3"),frame:0) }
refuse { _ = try D.Source(url:file("ct3"),frame:4) }
refuse { _ = try D.Source(url:file("absent"),frame:1) }
let graphics: [D.Graphic] = [
    .label("Régua",CGPoint(x:4,y:6)), .point(CGPoint(x:8,y:9)),
    .circle(CGPoint(x:12,y:12),CGPoint(x:12,y:16)),
    .polyline([CGPoint(x:2,y:3),CGPoint(x:10,y:3)]),
    .ellipse([CGPoint(x:34,y:32),CGPoint(x:46,y:48),CGPoint(x:36,y:43),CGPoint(x:44,y:37)])]
func presentation(_ frame: Int?, rotation: Int = 90, shapes: [D.Graphic] = graphics) throws -> DicomDataSet {
    try D.Presentation(source:D.Source(url:file("ct3"),frame:frame),level:20,width:400,rotation:rotation,
        flipped:true,area:CGRect(x:1,y:2,width:26,height:27),magnification:2,graphics:shapes).dataSet()
}
for frame in 0...3 {
    try D.write(presentation(frame == 0 ? nil : frame),to:file("pr-\(frame)"))
}
// The save panel asked about the file that is there: it gives way to the new
// one, and stays as it was when it cannot be replaced.
func bytes(_ name: String) -> Data? { try? Data(contentsOf:file(name)) }
func lock(_ url: URL, _ locked: Bool) throws {
    var url = url, values = URLResourceValues()
    values.isUserImmutable = locked
    try url.setResourceValues(values)
}
let shelf = folder.appendingPathComponent("shelf")
try FileManager.default.createDirectory(at:shelf,withIntermediateDirectories:false)
func expect(_ condition: Bool, line: UInt = #line) { precondition(condition,"line \(line) of the probe") }
func shelved() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath:shelf.path).sorted() }
// The folders this process stages its files in, on the volume of the test.
let staging = try FileManager.default.url(for:.itemReplacementDirectory,in:.userDomainMask,appropriateFor:folder,create:true)
try FileManager.default.removeItem(at:staging)
func stages() throws -> Set<String> {
    Set(try FileManager.default.contentsOfDirectory(atPath:staging.deletingLastPathComponent().path)
        .filter { $0.contains("_\(ProcessInfo.processInfo.processName)_") })
}
let stagesBefore = try stages()
let firstState = bytes("pr-2")!
try D.write(presentation(2),to:file("pr-2"))
assert(bytes("pr-2")! != firstState,"the state exported again is the one in the file")
try firstState.write(to:file("shelf/state"))
try lock(file("shelf/state"),true)
refuse { try D.write(presentation(2),to:file("shelf/state")) }
try lock(file("shelf/state"),false)
try expect(bytes("shelf/state") == firstState && shelved() == ["state.dcm"])
try D.write(presentation(2),to:file("shelf/state"))
try expect(bytes("shelf/state") != firstState && shelved() == ["state.dcm"])
// Through a link, the file it leads to is replaced and the link stays.
let linked = bytes("shelf/state")!
try FileManager.default.createSymbolicLink(at:file("link"),withDestinationURL:file("shelf/state"))
try D.write(presentation(2),to:file("link"))
try expect(bytes("shelf/state") != linked && FileManager.default.destinationOfSymbolicLink(atPath:file("link").path) == file("shelf/state").path)
refuse { try D.write(presentation(1,rotation:30),to:file("invalid")) }
refuse { try D.write(presentation(1,shapes:[.point(CGPoint(x:-1,y:0))]),to:file("invalid")) }
refuse { try D.write(presentation(1),to:file("absent/empty")) }
try D.write(presentation(1,shapes:[]),to:file("pr-view"))
// An enhanced object says in its functional groups what turns its values into
// the ones the window is in, and what its pixels measure: a frame's own group
// before the shared one, and both before the object itself.
func state(_ name: String, _ frame: Int, _ output: String) throws {
    try D.write(D.Presentation(source:D.Source(url:file(name),frame:frame),level:40,width:400,rotation:0,flipped:false,
        area:CGRect(x:0,y:0,width:64,height:64),magnification:1,graphics:[]).dataSet(),to:file(output))
}
for frame in 1...3 { try state("enhanced-frames",frame,"pr-frames-\(frame)") }
try state("enhanced-shared",2,"pr-shared")
try state("enhanced-single",1,"pr-single")
try state("enhanced-silent",1,"pr-silent")
try state("ct1",1,"pr-classic")
refuse { _ = try D.Source(url:file("enhanced-short"),frame:3) }
// A rescale the viewer applied and the object does not state is not exported.
let silent = try D.Source(url:file("enhanced-silent"),frame:1), stated = try D.Source(url:file("enhanced-frames"),frame:2)
assert(silent.accounts(forSlope:1,intercept:0) && stated.accounts(forSlope:2,intercept:-1000))
assert(!silent.accounts(forSlope:1,intercept:-1024) && !silent.accounts(forSlope:0.5,intercept:0))
// Nor one that is not the object's.
assert(!stated.accounts(forSlope:1,intercept:0) && !stated.accounts(forSlope:2,intercept:-1024))
let scaled = try D.Source(url:file("enhanced-tiny"),frame:1)
assert(scaled.accounts(forSlope:Double(Float(0.0012345678)),intercept:Double(Float(-1024.1))) && !scaled.accounts(forSlope:0.0012,intercept:-1024.1))
// An image shown through the VOI LUT of its file: the state has the table and
// no window, which would be of the output of the table.
// dciodvfy knows depths of 8 and 16 bits alone, where a state has any from 8 to
// 16 (PS 3.3 C.11.2.1.1): the table of 12 is not among the files given to it.
func shown(_ first: Int, _ entries: [UInt32], depth: Int = 12, level: Double, width: Double) throws -> D.LookupTable {
    try D.LookupTable(first:first,depth:depth,entries:entries,shown:(level,width),full:depth == 12 ? (2047.5,4096) : (32767.5,65536))
}
func through(_ table: D.LookupTable, _ output: String) throws {
    try D.write(D.Presentation(source:D.Source(url:file("ct1"),frame:1),level:2047,width:4096,rotation:0,flipped:false,
        area:CGRect(x:0,y:0,width:64,height:64),magnification:1,graphics:[],lookupTable:table).dataSet(),to:file(output))
}
let curve = (0..<4096).map { UInt32(4095-$0) }
try through(shown(-1024,curve,level:2047,width:4096),"table-12")
try through(shown(40000,(0..<65536).map { UInt32($0) },depth:16,level:32767,width:65536),"pr-table-full")
for (level,width) in [(2047.0,2000.0),(1500,4096)] {
    do { _ = try shown(-1024,curve,level:level,width:width); fatalError("the table hides a window of the user") }
    catch { assert(error as? D.Failure == .lookupTableWindow && !error.localizedDescription.hasPrefix("DICOM")) }
}
refuse { _ = try shown(-1024,[],level:2047,width:4096) }
var received = R.Journal()
func add(_ name: String) throws -> Bool {
    let bytes = try Data(contentsOf:file(name))
    return try received.add(R.decode(bytes),data:bytes)
}
for name in ["unit","code","relation","zero-frame"] { refuse { _ = try add(name) } }
let first = try add("incoming-1")
let second = try add("incoming-1")
assert(first && !second && received.tracks.count == 1)
let original = received.entries[0].document
let track = original.measurements[0].trackingUID
assert(track == "1.2.826.0.1.3680043.10.511.88.23")
let token = received.tracks[track]!
assert(received.importedTracks == [token])
for name in ["collision","patient","fork"] { refuse { _ = try add(name) } }
assert(received.entries.count == 1 && received.tracks[track] == token)
_ = try add("incoming-2")
_ = try add("incoming-3")
assert(received.entries.count == 3 && received.tracks.count == 1)
assert(received.entries[0].document == original && received.entries[1].document.measurements[0].mm == 16)
assert(received.entries[2].document.predecessors == [received.entries[1].document.document])
_ = try add("incoming-4")
_ = try add("incoming-5")
_ = try add("unavailable")
assert(received.tracks.count == 4 && received.entries.count == 6)
let missing = received.entries.last!.document.measurements[0]
refuse { try missing.validate(source:single) }
let horizontal = original.measurements[0]
let vertical = received.entries[4].document.measurements[0]
let third = received.entries[3].document.measurements[0]
assert(third.reference.frame == 3)
refuse { try third.validate(source:single) }
refuse { try horizontal.validate(source:multi) }
let values = [(horizontal,single),(vertical,single),(third,multi)]
let bindings = Dictionary(uniqueKeysWithValues:values.map { ($0.0.trackingUID, received.tracks[$0.0.trackingUID]!) })
let storage = folder.appendingPathComponent("store")
let fresh = try R.Archive(folder:storage)
refuse { try fresh.publish([],bindings:[:],to:file("invalid")) }
refuse { try fresh.publish(values,bindings:bindings,to:file("absent/report")) }
refuse { try fresh.publish([(horizontal,single),(third,single)],bindings:bindings,to:file("invalid")) }
try fresh.publish(values,bindings:bindings,to:file("sr-1"))
refuse { try fresh.publish(values,bindings:bindings,to:file("stale")) }
let reopened = try R.Archive(folder:storage)
assert(reopened.journal.uid(for:token) == track)
try reopened.publish(values,bindings:bindings,to:file("sr-2"))
let latest = try R.Archive(folder:storage)
assert(latest.journal.importedTracks.isEmpty)
assert(latest.journal.entries.count == 2 && latest.journal.tracks.count == 3)
// A report goes with its history. When the history cannot be written, the file
// that was replaced is back, and none stays where there was none.
let history = folder.appendingPathComponent("history")
func permissions(_ value: Int) throws { try FileManager.default.setAttributes([.posixPermissions:value],ofItemAtPath:history.path) }
func export(_ name: String) throws { try R.Archive(folder:history).publish(values,bindings:bindings,to:file(name)) }
try export("shelf/report")
let firstReport = bytes("shelf/report")!
try permissions(0o500)
refuse { try export("shelf/report") }
refuse { try export("shelf/other") }
try expect(bytes("shelf/report") == firstReport && shelved() == ["report.dcm","state.dcm"])
try permissions(0o700)
try expect(R.Archive(folder:history).journal.entries.count == 1)
try export("shelf/report")
try expect(R.decode(bytes("shelf/report")!).predecessors == [R.decode(firstReport).document])
try expect(R.Archive(folder:history).journal.entries.count == 2 && shelved() == ["report.dcm","state.dcm"])
try expect(stages() == stagesBefore)
// A reviewed ruler is found by the key the application gives it now.
var reviewed = received
try reviewed.review(vertical,document:received.entries[4].document,revision:"with the patient ID")
let bound = reviewed.origin(revision:"with the patient ID")
let unrelated = reviewed.move(["other":"without it"]), moved = reviewed.move(["with the patient ID":"without it"])
assert(bound != nil && !unrelated && moved)
assert(reviewed.origin(revision:"without it") == bound && reviewed.origin(revision:"with the patient ID") == nil)
let index = folder.appendingPathComponent("received")
var incoming = try R.Archive(folder:index)
let originalBytes = try Data(contentsOf:file("incoming-1"))
try incoming.journal.add(original,data:originalBytes)
try incoming.commit(received:originalBytes)
let persisted = try R.Archive(folder:index)
let inbound = persisted.journal.tracks[track]!
try persisted.publish([(horizontal,single)],bindings:[track:inbound],to:file("successor"))
// The documents received stay as they came: no export takes the place of one.
let kept = try FileManager.default.contentsOfDirectory(at:index,includingPropertiesForKeys:nil).first { $0.pathExtension == "dcm" }!
refuse { try R.Archive(folder:index).publish([(horizontal,single)],bindings:[track:inbound],to:kept) }
try expect(Data(contentsOf:kept) == originalBytes)
// Past 256 pixels a coordinate has more digits than FL holds. The file keeps
// the nearest value, and the ruler read back is still the one of the image.
let wide = try D.Source(url:file("ct4"),frame:1)
func ruler(_ number: Int, _ points: [CGPoint], error: Double = 0) -> R.Measurement {
    let mm = hypot((points[1].x-points[0].x)*0.5,(points[1].y-points[0].y)*0.8)
    return R.Measurement(trackingUID:"1.2.826.0.1.3680043.10.511.88.4\(number)",identifier:"Wide \(number)",
        kind:.distance,mm:mm.isFinite ? mm+error : 10,points:points,
        reference:R.Reference(series:wide.series,sopClass:wide.sopClass,sop:wide.sop,frame:wide.frame))
}
let rulers = [ruler(0,[CGPoint(x:300.1234567,y:411.7654321),CGPoint(x:351.9876543,y:280.3333333)]),
              ruler(1,[CGPoint(x:700.1234567,y:900.7654321),CGPoint(x:1023.3333333,y:612.9)])]
for value in rulers {
    assert(value.points.contains { abs($0.x-Double(Float($0.x))) > 0.00001 }, "coordinates FL cannot hold")
}
let ends = rulers[1].points
let wideStore = folder.appendingPathComponent("wide")
func publish(_ values: [R.Measurement], _ name: String) throws {
    try R.Archive(folder:wideStore).publish(values.map { ($0,wide) },
        bindings:Dictionary(uniqueKeysWithValues:values.map { ($0.trackingUID,UUID()) }),to:file(name))
}
for bad in [ruler(2,[CGPoint(x:Double.nan,y:4),ends[1]]),ruler(2,[CGPoint(x:-0.5,y:4),ends[1]]),
            ruler(2,[CGPoint(x:1024.5,y:4),ends[1]]),ruler(2,ends,error:0.01),
            ruler(2,[ends[0],CGPoint(x:ends[0].x+1e-9,y:ends[0].y)])] {
    refuse { try publish(rulers+[bad],"invalid") }
}
try publish(rulers,"sr-wide")
let reread = try R.decode(Data(contentsOf:file("sr-wide"))).measurements
assert(reread.count == rulers.count)
for (value,original) in zip(reread,rulers) {
    assert(value.points == original.points.map { CGPoint(x:Double(Float($0.x)),y:Double(Float($0.y))) })
    assert(abs(value.mm-original.mm) < 1e-6)
    try value.validate(source:wide)
}
'''


def enhanced(folder, name, shared, frames, root_values=False):
    """ct3 with its rescale and spacing in functional groups: (slope, intercept, type, spacing) or None."""
    ds = dcmread(folder / 'ct3.dcm')

    def group(values):
        row = Dataset()
        if values:
            slope, intercept, kind, spacing = values
            transformation, measures = Dataset(), Dataset()
            transformation.RescaleSlope, transformation.RescaleIntercept, transformation.RescaleType = slope, intercept, kind
            measures.PixelSpacing = spacing
            row.PixelValueTransformationSequence, row.PixelMeasuresSequence = [transformation], [measures]
        return row
    if not root_values:
        for keyword in ('RescaleSlope', 'RescaleIntercept', 'RescaleType', 'PixelSpacing'):
            delattr(ds, keyword)
    ds.SharedFunctionalGroupsSequence = [group(shared)]
    ds.PerFrameFunctionalGroupsSequence = [group(values) for values in frames]
    count = 1 if len(frames) == 1 else 3
    ds.PixelData = ds.PixelData[:len(ds.PixelData) // 3 * count]
    ds.NumberOfFrames = count
    ds.save_as(folder / f'enhanced-{name}.dcm', enforce_file_format=True)


products = root / 'build/Build/Products/Debug'
if not (products / 'DicomData.o').exists():
    print('requires the Debug DicomData build product')
    sys.exit(2)
with tempfile.TemporaryDirectory(prefix='measurement-') as temp:
    folder = Path(temp)
    subprocess.run([python, root / 'tools/follow_up_documents.py', folder], check=True)
    expected = json.loads((folder / 'expected.json').read_text())
    hashes = {p: hashlib.sha256(p.read_bytes()).hexdigest() for p in folder.glob('ct*.dcm')}
    shared, second = (1, -512, 'HU', [0.75, 0.55]), (2, -1000, 'HU', [0.7, 0.6])
    enhanced(folder, 'frames', shared, [None, second, (0.5, 3, 'US', [0.9, 0.4])], root_values=True)
    enhanced(folder, 'shared', second, [None] * 3)
    enhanced(folder, 'single', None, [second])
    enhanced(folder, 'silent', None, [None] * 3)
    enhanced(folder, 'short', None, [second] * 2)
    enhanced(folder, 'tiny', None, [('0.0012345678', '-1024.1', 'US', [0.7, 0.6])])
    (folder / 'main.swift').write_text(harness)
    shutil.copytree(products / 'DICOMSwift_DicomData.bundle', folder / 'DICOMSwift_DicomData.bundle')
    subprocess.run(['xcrun', 'swiftc', '-I', products, products / 'DicomData.o',
                    root / 'Horos/Sources/DICOMDerivedDocument.swift', root / 'Horos/Sources/DICOMLinearReport.swift',
                    folder / 'main.swift', '-o', folder / 'author'], check=True)
    subprocess.run([folder / 'author', folder], check=True, env=dict(os.environ, TZ='Pacific/Auckland'))
    for path, digest in hashes.items():
        assert hashlib.sha256(path.read_bytes()).hexdigest() == digest
    assert not list(folder.glob('*.partial')) and not (folder / 'invalid.dcm').exists()
    assert not (folder / 'stale.dcm').exists()
    for pattern in ('pr-*', 'sr-*', 'incoming-*', 'successor'):
        for path in folder.glob(pattern + '.dcm'):
            subprocess.run([root / 'Binaries/dciodvfy', path], check=True)
    instances = set()
    for i in range(4):
        pr = dcmread(folder / f'pr-{i}.dcm')
        assert pr.SOPInstanceUID not in instances
        instances.add(pr.SOPInstanceUID)
        assert 'PixelData' not in pr
        ref = pr.ReferencedSeriesSequence[0].ReferencedImageSequence[0]
        assert ref.ReferencedSOPInstanceUID == dcmread(folder / 'ct3.dcm').SOPInstanceUID
        assert ref.get('ReferencedFrameNumber') == (i or None)
        assert pr.ImageRotation == 90 and pr.ImageHorizontalFlip == 'Y'
        area = pr.DisplayedAreaSelectionSequence[0]
        assert list(area.DisplayedAreaTopLeftHandCorner) == [2, 3]
        assert list(area.DisplayedAreaBottomRightHandCorner) == [27, 29]
        assert area.PresentationPixelMagnificationRatio == 2
        window = pr.SoftcopyVOILUTSequence[0]
        assert window.WindowCenter == 20 and window.WindowWidth == 400
        row = pr.GraphicAnnotationSequence[0]
        assert row.ReferencedImageSequence[0].get('ReferencedFrameNumber') == (i or None)
        assert row.TextObjectSequence[0].UnformattedTextValue == 'Régua'
        assert list(row.TextObjectSequence[0].AnchorPoint) == [4, 6]
        graphics = {shape.GraphicType: list(shape.GraphicData) for shape in row.GraphicObjectSequence}
        assert graphics == {'POINT': [8,9], 'POLYLINE': [2,3,10,3], 'CIRCLE': [12,12,12,16],
                            'ELLIPSE': [34,32,46,48,36,43,44,37]}
    assert 'GraphicAnnotationSequence' not in dcmread(folder / 'pr-view.dcm')
    classic, third = (1, -1024, 'HU', [0.8, 0.5]), (0.5, 3, 'US', [0.9, 0.4])
    for name, values in (('frames-1', shared), ('frames-2', second), ('frames-3', third), ('shared', second),
                         ('single', second), ('silent', None), ('classic', classic)):
        pr = dcmread(folder / f'pr-{name}.dcm')
        window, area = pr.SoftcopyVOILUTSequence[0], pr.DisplayedAreaSelectionSequence[0]
        assert (window.WindowCenter, window.WindowWidth) == (40, 400), name
        if values:
            assert (pr.RescaleSlope, pr.RescaleIntercept, pr.RescaleType) == values[:3], (name, pr)
            assert list(area.PresentationPixelSpacing) == values[3] and 'PresentationPixelAspectRatio' not in area, (name, area)
        else:
            assert not {'RescaleSlope', 'RescaleIntercept', 'RescaleType'} & set(pr.dir()), (name, pr)
            assert list(area.PresentationPixelAspectRatio) == [1, 1] and 'PresentationPixelSpacing' not in area, (name, area)
    for name, first, depth, table in (('table-12', -1024, 12, [4095 - i for i in range(4096)]),
                                      ('pr-table-full', 40000, 16, list(range(65536)))):
        pr = dcmread(folder / f'{name}.dcm')
        item, = pr.SoftcopyVOILUTSequence
        assert not {'WindowCenter', 'WindowWidth'} & set(item.dir()), (name, item)
        lut, = item.VOILUTSequence
        assert list(lut.LUTDescriptor) == [len(table) % 65536, first, depth] and lut['LUTDescriptor'].VR == ('SS' if first < 0 else 'US'), name
        assert lut.LUTData == b''.join(value.to_bytes(2, 'little') for value in table), name
        # The input of the table is the output of the rescale.
        assert (pr.RescaleSlope, pr.RescaleIntercept) == (1, -1024), name
    sr1, sr2 = (dcmread(folder / f'sr-{n}.dcm') for n in [1, 2])
    assert sr1.SOPInstanceUID != sr2.SOPInstanceUID
    for sr in [sr1, sr2]:
        assert sr.PatientBirthDate == '20000223' and sr.PatientID == 'SYNTHETIC-FOLLOW-UP'
        assert sr.ContentTemplateSequence[0].TemplateIdentifier == '1500'
        assert sr.ContentSequence[0].ConceptCodeSequence[0].CodeValue == '121007'
        assert sr.ContentSequence[1].UID == sr1.ContentSequence[1].UID
        assert sr.VerificationFlag == 'UNVERIFIED' and sr.CompletionFlag == 'COMPLETE'
        groups = sr.ContentSequence[2].ContentSequence
        assert len(groups) == len(expected)
        for group, oracle in zip(groups, expected):
            identifier, tracking, number = group.ContentSequence
            assert tracking.UID == oracle['track'] and identifier.TextValue == 'Régua'
            assert number.ConceptNameCodeSequence[0].CodeValue == oracle['concept']
            assert number.ConceptNameCodeSequence[0].CodingSchemeDesignator == 'SCT'
            reading = number.MeasuredValueSequence[0]
            assert reading.NumericValue == oracle['mm']
            units = reading.MeasurementUnitsCodeSequence[0]
            assert units.CodingSchemeDesignator == 'UCUM' and units.CodeValue == 'mm'
            shape = number.ContentSequence[0]
            assert shape.GraphicType == 'POLYLINE' and shape.RelationshipType == 'INFERRED FROM'
            assert list(shape.GraphicData) == oracle['coordinates']
            image = shape.ContentSequence[0]
            assert image.RelationshipType == 'SELECTED FROM'
            reference = image.ReferencedSOPSequence[0]
            assert reference.get('ReferencedFrameNumber') == oracle.get('frame')
            target = 'ct3.dcm' if 'frame' in oracle else 'ct1.dcm'
            assert reference.ReferencedSOPInstanceUID == dcmread(folder / target).SOPInstanceUID
    successor = dcmread(folder / 'successor.dcm')
    assert successor.ContentSequence[2].ContentSequence[0].ContentSequence[1].UID == expected[0]['track']
    for earlier, later in [(sr1, sr2), (dcmread(folder / 'incoming-1.dcm'), successor)]:
        prior = later.PredecessorDocumentsSequence[0].ReferencedSeriesSequence[0]
        assert prior.ReferencedSOPSequence[0].ReferencedSOPInstanceUID == earlier.SOPInstanceUID
print('PASS: independent GSPS and Comprehensive SR, frame scope, rescale and spacing of the frame, coordinates, identity and atomic output')
