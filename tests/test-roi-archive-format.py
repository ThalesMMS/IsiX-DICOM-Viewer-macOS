#!/usr/bin/env python3
"""rois_series / JSON format diagnosis: incompatible or empty is never a silent success.

A file of ROIs that cannot be written, in a folder that is missing or read-only
or for values it cannot hold, is told with its name and the reason, for each of
the four saves; one that can is, byte for byte, what it was."""
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
import roi_edit_harness  # noqa: E402  - takes declarations out of the sources
import isix_modules  # noqa: E402  - ROIInterchange.swift writes IsiXROI's ROIInterchangeDocument
import json
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
fixture = root / 'tests/fixtures/roi-association/axial-length.json'
code = r'''
import Foundation
import AppKit

// The historical writer preserves Foundation's typedstream rather than
// silently changing released .roi and pasteboard contracts to keyed archives.
let archiveObject: NSDictionary = ["name": "synthetic archive", "values": ["one", "two", "three"]]
let archiveWriter = NSClassFromString("NSArchiver") as! NSObject.Type
let archiveSelector = NSSelectorFromString("archivedDataWithRootObject:")
precondition(archiveWriter.responds(to: archiveSelector))
let foundationArchive = archiveWriter.perform(archiveSelector, with: archiveObject)!.takeUnretainedValue() as! Data
let bridgedArchive = try HistoricalArchive.archivedData(withRootObject: archiveObject)
precondition(bridgedArchive == foundationArchive)
precondition(ROIArchiveFormat.classify(bridgedArchive) == .typedstream)
let decodedArchive = try RestrictedUnarchiver.unarchiveObject(
    with: bridgedArchive, allowedClassNames: RestrictedUnarchiver.propertyListClassNames)
precondition((decodedArchive as! NSDictionary).isEqual(archiveObject))
let archiveFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: archiveFolder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: archiveFolder) }
let archiveFile = archiveFolder.appendingPathComponent("synthetic.roi")
try HistoricalArchive.archiveRootObject(archiveObject, toFile: archiveFile.path)
let archiveReadBack = try Data(contentsOf: archiveFile)
precondition(archiveReadBack == foundationArchive)

// A save that fails says why, whichever the kind of file, and leaves none; one that succeeds says nothing.
let lockedFolder = archiveFolder.appendingPathComponent("locked")
try FileManager.default.createDirectory(at: lockedFolder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o555])
MainActor.assumeIsolated {
    let list: NSArray = [archiveObject]
    @MainActor func alerts(_ save: @MainActor () -> Void) -> [String] {
        HorosAlertPanel.told = []
        save()
        precondition(HorosAlertPanel.told.isEmpty, "the alert opened inside the save panel's answer")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        return HorosAlertPanel.told
    }
    for (folder, code) in [(archiveFolder.appendingPathComponent("missing"), CocoaError.fileNoSuchFile), (lockedFolder, .fileWriteNoPermission)] {
        let url = folder.appendingPathComponent("lesion.roi")
        do {
            try HistoricalArchive.archiveRootObject(list, toFile: url.path)
            preconditionFailure("no error for \(url.path)")
        } catch {
            precondition((error as? CocoaError)?.code == code, "\(error)")
            let expected = ["ROIs Save Error: lesion.roi was not saved.\n\n" + (error as NSError).localizedDescription]
            let archive = alerts { ViewerROIInterchange.saveArchive(list, toFile: url.path) }, xml = alerts { ViewerROIInterchange.saveXML(archiveObject, to: url) }
            precondition(archive == expected && xml == expected, "\(archive), \(xml)")
        }
        precondition(!FileManager.default.fileExists(atPath: url.path))
    }
    // The values cannot be written at all: no file either.
    let unwritable = archiveFolder.appendingPathComponent("unwritable.xml")
    precondition(alerts { ViewerROIInterchange.saveXML(["ROI": NSObject()], to: unwritable) }.count == 1)
    precondition(!FileManager.default.fileExists(atPath: unwritable.path))

    let saved = archiveFolder.appendingPathComponent("saved.rois_series"), values = archiveFolder.appendingPathComponent("saved.xml")
    precondition(alerts { ViewerROIInterchange.saveArchive(list, toFile: saved.path); ViewerROIInterchange.saveXML(archiveObject, to: values) }.isEmpty)
    let former = archiveWriter.perform(archiveSelector, with: list)!.takeUnretainedValue() as! Data
    precondition((try! Data(contentsOf: saved)) == former, "the archive is not the one of before")
    let formerXML = archiveFolder.appendingPathComponent("former.xml")
    precondition(archiveObject.write(to: formerXML, atomically: true))
    precondition((try! Data(contentsOf: values)) == (try! Data(contentsOf: formerXML)), "the XML is not the one of before")
}

@objc(HorosArchiveFormatMarker)
final class ArchiveMarker: NSObject, NSCoding {
    nonisolated(unsafe) static var decodes = 0
    override init() { super.init() }
    init?(coder: NSCoder) { Self.decodes += 1; super.init() }
    func encode(with coder: NSCoder) {}
}
let markerArchive = try HistoricalArchive.archivedData(withRootObject: ArchiveMarker())
do {
    _ = try RestrictedUnarchiver.unarchiveObject(with: markerArchive,
        allowedClassNames: RestrictedUnarchiver.propertyListClassNames)
    preconditionFailure("Unexpected class decoded")
} catch {}
precondition(ArchiveMarker.decodes == 0)

@objc(HorosArchiveFormatException)
final class ArchiveException: NSObject, NSCoding {
    init?(coder: NSCoder) { super.init() }
    override init() { super.init() }
    func encode(with coder: NSCoder) {
        NSException(name: .invalidArgumentException, reason: "synthetic coder failure").raise()
    }
}
do {
    _ = try HistoricalArchive.archivedData(withRootObject: ArchiveException())
    preconditionFailure("Coder exception was lost")
} catch {
    precondition((error as NSError).domain == HorosObjCExceptionErrorDomain)
}

func close(_ a: Double, _ b: Double, _ e: Double = 1e-9) {
    precondition(abs(a - b) < e, "\(a) != \(b)")
}

precondition(ROIArchiveFormat.persistedROIArchiveFields.contains("name"))
precondition(ROIArchiveFormat.persistedROIArchiveFields.contains("color"))
precondition(ROIArchiveFormat.persistedROIArchiveFields.contains("type"))
precondition(ROIArchiveFormat.persistedROIArchiveFields.contains("points"))
precondition(ROIArchiveFormat.absentROIArchiveIdentityFields.contains("sopInstanceUID"))
precondition(ROIArchiveFormat.absentROIArchiveIdentityFields.contains("seriesInstanceUID"))
precondition(ROIArchiveFormat.absentROIArchiveIdentityFields.contains("frame"))
precondition(ROIArchiveFormat.absentROIArchiveIdentityFields.contains("imageOrientationPatient"))

precondition(ROIArchiveFormat.classify(Data()) == .empty)
precondition(ROIArchiveFormat.classify(Data([0, 1, 2, 3])) == .unknown)
precondition(ROIArchiveFormat.classify(Data("bplist00".utf8)) == .keyedArchive)
precondition(ROIArchiveFormat.classify(Data("{}\n".utf8)) == .jsonInterchange)
var typed = Data([0x04, 0x0b])
typed.append(contentsOf: Data("streamtyped".utf8))
precondition(ROIArchiveFormat.classify(typed) == .typedstream)

let emptyJSON = ROIArchiveFormat.inspectJSON(Data("{}\n".utf8))
precondition(!emptyJSON.canImport)
precondition(emptyJSON.payload == .incompatible)
precondition(emptyJSON.reason.lowercased().contains("format") || emptyJSON.reason.lowercased().contains("missing"))

let garbage = ROIArchiveFormat.inspectJSON(Data("{not json".utf8))
precondition(!garbage.canImport)
precondition(garbage.payload == .incompatible)

let keyed = ROIArchiveInspection()
// Keyed archives are refused at classify time; unarchive is not attempted as success.
precondition(ROIArchiveFormat.classify(Data("bplist00".utf8)) == .keyedArchive)

let nothing = ROIArchiveFormat.inspectUnarchived(nil)
precondition(!nothing.canImport)
precondition(nothing.payload == .empty)
precondition(nothing.reason.lowercased().contains("no") || nothing.reason.lowercased().contains("nothing"))

let emptyList = ROIArchiveFormat.inspectUnarchived(NSArray())
precondition(!emptyList.canImport)
precondition(emptyList.payload == .empty)
precondition(emptyList.reason.contains("no ROI"))

let emptySeries = ROIArchiveFormat.inspectUnarchived([[]])
precondition(!emptySeries.canImport)
precondition(emptySeries.reason.contains("no ROI"))

let emptyNested = ROIArchiveFormat.inspectUnarchived([[[]]])
precondition(!emptyNested.canImport)
precondition(emptyNested.reason.contains("no ROI"))

let wrongRoot = ROIArchiveFormat.inspectUnarchived("rois_series")
precondition(!wrongRoot.canImport)
precondition(wrongRoot.payload == .incompatible)

let strings = ROIArchiveFormat.inspectUnarchived(["a", "b"])
precondition(!strings.canImport)
precondition(strings.payload == .incompatible)

let roiLike = NSObject()
let roiFile = ROIArchiveFormat.inspectUnarchived([roiLike])
precondition(roiFile.canImport)
precondition(roiFile.payload == .roiList)
precondition(roiFile.roiCount == 1)

let series = ROIArchiveFormat.inspectUnarchived([[[roiLike, NSObject()], [roiLike]]])
precondition(series.canImport)
precondition(series.payload == .roisSeries)
precondition(series.movieCount == 1)
precondition(series.sliceCount == 2)
precondition(series.roiCount == 3)

let seriesStrings = ROIArchiveFormat.inspectUnarchived([[["nope"]]])
precondition(!seriesStrings.canImport)
precondition(seriesStrings.payload == .incompatible)

let jsonURL = URL(fileURLWithPath: CommandLine.arguments[1])
let jsonData = try Data(contentsOf: jsonURL)
let jsonInspect = ROIArchiveFormat.inspectJSON(jsonData)
precondition(jsonInspect.canImport)
precondition(jsonInspect.payload == .jsonInterchange)
precondition(jsonInspect.roiCount == 1)

let decoded = try ROIInterchange.decode(jsonData)
let encoded = try ROIInterchange.encode(decoded, generator: "test")
let again = try ROIInterchange.decode(encoded)
precondition(again.images.count == 1)
let roi = again.images[0].rois[0]
precondition(roi.name == "QA Length")
precondition(roi.typeCode == ROIInterchangeType.length.rawValue)
close(roi.red, 0)
close(roi.green, 1)
close(roi.blue, 0)
precondition(roi.points.count == 2)
close(Double(roi.points[0].pointValue.x), 10)
close(Double(roi.points[0].pointValue.y), 20)
close(Double(roi.points[1].pointValue.x), 40)
close(Double(roi.points[1].pointValue.y), 20)
precondition(roi.patientPoints.count == 2)
close(roi.patientPoints[0][0], 10)
close(roi.patientPoints[0][1], 20)
close(roi.patientPoints[0][2], 0)

print("PASS: archive metadata audit, empty/incompatible diagnosis, JSON round-trip of geometry/color/name/type")
'''
# The four saves of ROIs into a file tell when it is not written.
for name, call, count in (('ViewerController+ROI.swift', 'ViewerROIInterchange.saveArchive(archive, toFile: path)', 1),
                          ('ViewROIEditing.swift', 'ViewerROIInterchange.saveArchive(NSMutableArray(array: selected), toFile: path)', 1),
                          ('ROIWindow.swift', 'ViewerROIInterchange.saveArchive(selectedROIs, toFile: path)', 1),
                          ('ROIWindow.swift', 'ViewerROIInterchange.saveXML(xml, to: url)', 1)):
    if (root / 'Horos/Sources' / name).read_text(encoding='utf-8').count(call) != count:
        sys.exit(f'FAIL: {name} no longer saves with {call}')
dropped = [path.name for path in (root / 'Horos/Sources').glob('*.swift')
           if 'try? HistoricalArchive.archiveRootObject' in path.read_text(encoding='utf-8')]
if dropped:
    sys.exit(f'FAIL: the error of archiveRootObject is dropped in {dropped}')
SAVES = '''
import AppKit
@MainActor enum HorosAlertPanel {
    static var told: [String] = []
    @discardableResult
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        told.append(title + ": " + message)
        return 1
    }
}
@MainActor enum ViewerROIInterchange {
''' + roi_edit_harness.members('ViewerROIInterchange.swift', 'static func saveArchive(', 'static func saveXML(', 'private static func telling(') \
    + '}\n' + roi_edit_harness.members('MainActorCallbacks.swift', 'func onMainRunLoop(')
fixture.parent.mkdir(parents=True, exist_ok=True)
document = {
    'format': 'org.horosproject.roi-interchange',
    'version': 1,
    'coordinateSystems': {
        'pixel': 'image pixels: x right, y down, origin at the top-left corner of pixel (0,0), one unit per pixel',
        'patient': 'DICOM patient coordinates (LPS), millimetres',
    },
    'series': {
        'studyInstanceUID': '1.2.826.0.1.3680043.8.498.231',
        'seriesInstanceUID': '1.2.826.0.1.3680043.8.498.231.1',
        'frameOfReferenceUID': '1.2.826.0.1.3680043.8.498.231.for',
        'modality': 'CT',
        'seriesDescription': 'Synthetic axial QA',
    },
    'images': [{
        'index': 0,
        'temporalIndex': 0,
        'sopInstanceUID': '1.2.826.0.1.3680043.8.498.231.sop.a',
        'frame': 0,
        'rows': 256,
        'columns': 256,
        'pixelSpacing': [1.0, 1.0],
        'imagePositionPatient': [0.0, 0.0, 0.0],
        'imageOrientationPatient': [1.0, 0.0, 0.0, 0.0, 1.0, 0.0],
        'rois': [{
            'name': 'QA Length',
            'type': 'length',
            'typeCode': 5,
            'points': [[10.0, 20.0], [40.0, 20.0]],
            'pointsPatient': [[10.0, 20.0, 0.0], [40.0, 20.0, 0.0]],
            'color': [0.0, 1.0, 0.0],
            'thickness': 2.0,
            'opacity': 1.0,
        }],
    }],
}
if not fixture.exists():
    fixture.write_text(json.dumps(document, indent=2, sort_keys=True) + '\n')
with tempfile.TemporaryDirectory(prefix='horos-roi-archive-') as d:
    p = Path(d)
    (p / 'main.swift').write_text(code)
    (p / 'saves.swift').write_text(SAVES)
    (p / 'Bridge.h').write_text('#import "HorosObjCException.h"\n')
    subprocess.run(['xcrun', 'clang', '-c', '-fobjc-exceptions',
                    '-target', 'arm64-apple-macos26.0', '-Werror',
                    str(root / 'Horos/Sources/HorosObjCException.m'),
                    '-o', str(p / 'HorosObjCException.o')], check=True)
    subprocess.run([
        'xcrun', 'swiftc', '-warnings-as-errors', '-swift-version', '6',
        '-strict-concurrency=complete', '-default-isolation', 'nonisolated',
        '-target', 'arm64-apple-macos26.0',
        '-import-objc-header', str(p / 'Bridge.h'), '-I', str(root / 'Horos/Sources'),
        *isix_modules.module_flags('IsiXROI', p / 'modules', ('-target', 'arm64-apple-macos26.0')),
        str(root / 'Horos/Sources/HistoricalArchive.swift'),
        str(root / 'Horos/Sources/RestrictedUnarchiver.swift'),
        str(root / 'Horos/Sources/ROIIntersliceGeometry.swift'),
        str(root / 'Horos/Sources/ROIInterchange.swift'),
        str(root / 'Horos/Sources/ROIArchiveFormat.swift'),
        str(root / 'Horos/Sources/ROIAssociation.swift'),
        str(p / 'saves.swift'), str(p / 'main.swift'), str(p / 'HorosObjCException.o'), '-o', str(p / 'test')
    ], check=True)
    subprocess.run([str(p / 'test'), str(fixture)], check=True)
