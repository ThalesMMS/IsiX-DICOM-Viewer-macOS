#!/usr/bin/env python3
"""A Cloud report joins a study by UID or reference, never by patient name."""
from pathlib import Path
import json
import re
import subprocess
import sys
import tempfile
from sources import source_text
import sources
import isix_modules

root = Path(__file__).resolve().parents[1]
failures = []

swift = root / 'Horos/Sources/CloudReportAssociation.swift'
cloud_access = root / 'Horos/Sources/CloudFileAccess.swift'
pages = root / 'Horos/Sources/PagesPDFConversion.swift'
plugin = root / 'Horos/Sources/PluginUpdateRecovery.swift'
database = sources.class_text('DicomDatabase')  # DicomDatabase is Swift
# The DicomStudy (Report) category is Swift; comments do not count.
report_mm = re.sub(r'//[^\n]*', '', source_text('DicomStudy+Report'))
pbx = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
generator = root / 'tools/generate-cloud-report-fixture.py'

if not swift.is_file():
    print('FAIL: CloudReportAssociation.swift is missing')
    sys.exit(1)
if not cloud_access.is_file():
    failures.append('CloudFileAccess.swift is missing')
if not pages.is_file():
    failures.append('PagesPDFConversion.swift is missing')
if not plugin.is_file():
    failures.append('PluginUpdateRecovery.swift is missing')
if 'CloudReportAssociation.swift' not in pbx:
    failures.append('CloudReportAssociation.swift is not in the Xcode project')
if 'CloudFileAccess.swift' not in pbx:
    failures.append('CloudFileAccess.swift is no longer in the Xcode project')
if 'PagesPDFConversion.swift' not in pbx:
    failures.append('PagesPDFConversion.swift is no longer in the Xcode project')
if '@objc(HorosCloudFileAccess)' not in cloud_access.read_text():
    failures.append('CloudFileAccess lost its production ObjC name')
if 'associationAttributesWithStudyInstanceUID' not in pages.read_text():
    failures.append('PagesPDFConversion no longer exposes association attributes')
if 'HorosPagesPDFConversion' not in report_mm and 'PagesPDFConversion.' not in report_mm:
    failures.append('DicomStudy+Report no longer uses HorosPagesPDFConversion')
if 'associateCloudReports(dicomFilesArray, allStudies: {' not in database:
    failures.append('addFilesDescribedInDictionaries does not associate the Cloud reports')
if 'CloudReportAssociation.associateReports(inFiles: dicomFilesArray, mayBeReport: incomingLooksLikeCloudReport, existingStudies: {' not in database:
    failures.append('the import path does not ask Swift to associate Cloud reports')
# The importer is Swift: it calls CloudReportAssociation directly, as a
# class the Objective-C++ could only look up by name.
if 'NSClassFromString' in database[database.index('private func associateCloudReports('):][:database[database.index('private func associateCloudReports('):].index('\n}\n')]:
    failures.append('the import path still looks CloudReportAssociation up by name')
associate = database[database.index('private func associateCloudReports('):]
associate = associate[:associate.index('\n}\n')]
if '@"images"' in associate or 'sopInstanceUID' in associate:
    failures.append('the Cloud report catalog faults every image in the database again')
if 'studyUIDsForSOPInstanceUIDs:' not in database:
    failures.append('the import path no longer looks up referenced SOP Instances on demand')
if 'cloudReportOriginalStudyUID' not in database:
    failures.append('the original Cloud StudyInstanceUID is not stored as provenance')

DRIVER = r'''
import Foundation
import IsiXDatabase

func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

func emit(_ key: String, _ value: String) { print("\(key)\t\(value)") }

func bool(_ decision: [String: Any], _ key: String) -> Bool {
    if let flag = decision[key] as? Bool { return flag }
    return (decision[key] as? NSNumber)?.boolValue ?? false
}

let pdf = CloudReportAssociation.encapsulatedPDFSOPClassUID
let study = "2.25.160.1"
let image = "2.25.160.2"
let cloudStudy = "2.25.160.9"
let patient = "CLOUD^REPORT"
let patientUID = "cloud-report-160-id-"

let target: [String: Any] = [
    "studyID": study,
    "patientUID": patientUID,
    "patientName": patient,
    "patientID": "CLOUD-160",
    "SOPUIDs": [image],
]

let same = CloudReportAssociation.decision(forReport: [
    "studyID": study,
    "patientUID": patientUID,
    "patientName": patient,
    "SOPClassUID": pdf,
    "seriesDescription": "Horos Cloud Report",
], knownStudies: [target])
emit("same-kind", same["kind"] as? String ?? "")
emit("same-belongs", bool(same, "belongs") ? "yes" : "no")
emit("same-rewrite", bool(same, "rewriteStudyID") ? "yes" : "no")

let referenced = CloudReportAssociation.decision(forReport: [
    "studyID": cloudStudy,
    "patientUID": "cloud-other",
    "patientName": patient,
    "SOPClassUID": pdf,
    "seriesDescription": "Horos Cloud Report",
    "manufacturer": "Horos Cloud",
    "referencedStudyUIDs": [study],
    "referencedSOPInstanceUIDs": [image],
], knownStudies: [target])
emit("ref-kind", referenced["kind"] as? String ?? "")
emit("ref-belongs", bool(referenced, "belongs") ? "yes" : "no")
emit("ref-rewrite", bool(referenced, "rewriteStudyID") ? "yes" : "no")
emit("ref-target", referenced["targetStudyUID"] as? String ?? "")
emit("ref-original", referenced["originalStudyUID"] as? String ?? "")

let nameOnly = CloudReportAssociation.decision(forReport: [
    "studyID": "2.25.160.8",
    "patientUID": "someone-else",
    "patientName": patient,
    "SOPClassUID": pdf,
    "seriesDescription": "Horos Cloud Report",
    "manufacturer": "Horos Cloud",
], knownStudies: [target])
emit("name-kind", nameOnly["kind"] as? String ?? "")
emit("name-belongs", bool(nameOnly, "belongs") ? "yes" : "no")
emit("name-rewrite", bool(nameOnly, "rewriteStudyID") ? "yes" : "no")

let ct = CloudReportAssociation.decision(forReport: [
    "studyID": "2.25.160.7",
    "patientName": patient,
    "SOPClassUID": "1.2.840.10008.5.1.4.1.1.2",
    "modality": "CT",
    "referencedSOPInstanceUIDs": [image],
], knownStudies: [target])
emit("ct-kind", ct["kind"] as? String ?? "")
emit("ct-rewrite", bool(ct, "rewriteStudyID") ? "yes" : "no")

let osirix = CloudReportAssociation.decision(forReport: [
    "studyID": cloudStudy,
    "patientName": patient,
    "SOPClassUID": CloudReportAssociation.basicTextSRSOPClassUID,
    "seriesDescription": "OsiriX Report SR",
    "referencedStudyUIDs": [study],
], knownStudies: [target])
emit("osirix-kind", osirix["kind"] as? String ?? "")

let imageDict = NSMutableDictionary()
imageDict["studyID"] = study
imageDict["patientUID"] = patientUID
imageDict["patientName"] = patient
imageDict["patientID"] = "CLOUD-160"
imageDict["SOPClassUID"] = "1.2.840.10008.5.1.4.1.1.2"
imageDict["SOPUID"] = image
imageDict["modality"] = "CT"

let sameDict = NSMutableDictionary()
sameDict["studyID"] = study
sameDict["patientUID"] = patientUID
sameDict["patientName"] = patient
sameDict["SOPClassUID"] = pdf
sameDict["seriesDescription"] = "Horos Cloud Report"

let referencedDict = NSMutableDictionary()
referencedDict["studyID"] = cloudStudy
referencedDict["patientUID"] = "cloud-other"
referencedDict["patientName"] = patient
referencedDict["SOPClassUID"] = pdf
referencedDict["seriesDescription"] = "Horos Cloud Report"
referencedDict["manufacturer"] = "Horos Cloud"
referencedDict["referencedStudyUIDs"] = [study]
referencedDict["referencedSOPInstanceUIDs"] = [image]

let nameDict = NSMutableDictionary()
nameDict["studyID"] = "2.25.160.8"
nameDict["patientUID"] = "someone-else"
nameDict["patientName"] = patient
nameDict["SOPClassUID"] = pdf
nameDict["seriesDescription"] = "Horos Cloud Report"
nameDict["manufacturer"] = "Horos Cloud"

CloudReportAssociation.associateReports(
    inFiles: [imageDict, sameDict, referencedDict, nameDict],
    existingStudies: [])

func groups(_ files: [NSMutableDictionary]) -> Set<String> {
    Set(files.map { ($0["studyID"] as? String ?? "") + "|" + ($0["patientUID"] as? String ?? "") })
}

emit("group-same", sameDict["studyID"] as? String == study ? "yes" : "no")
emit("group-ref", referencedDict["studyID"] as? String == study ? "yes" : "no")
emit("group-ref-patient", referencedDict["patientUID"] as? String == patientUID ? "yes" : "no")
emit("group-ref-original", referencedDict[CloudReportAssociation.originalStudyUIDKey] as? String ?? "")
emit("group-name", nameDict["studyID"] as? String == "2.25.160.8" ? "yes" : "no")
emit("group-name-patient", nameDict["patientUID"] as? String == "someone-else" ? "yes" : "no")
emit("groups", "\(groups([imageDict, sameDict, referencedDict]).count)")
emit("groups-with-name", "\(groups([imageDict, sameDict, referencedDict, nameDict]).count)")
emit("provenance", referencedDict["comment"] as? String ?? "")
var lookups: [[String]] = []
let lookupSame = NSMutableDictionary(dictionary: sameDict)
let lookupRef = NSMutableDictionary()
lookupRef["studyID"] = cloudStudy
lookupRef["patientUID"] = "cloud-other"
lookupRef["patientName"] = patient
lookupRef["SOPClassUID"] = pdf
lookupRef["manufacturer"] = "Horos Cloud"
lookupRef["referencedSOPInstanceUIDs"] = [image]
var studyOnly = target
studyOnly.removeValue(forKey: "SOPUIDs")
CloudReportAssociation.associateReports(
    inFiles: [lookupSame, lookupRef], existingStudies: [studyOnly],
    studyUIDsForSOPInstanceUIDs: { uids in
        lookups.append(uids)
        return uids.contains(image) ? [image: study] : [:]
    })
emit("lookup-calls", "\(lookups.count)")
emit("lookup-uids", lookups.first?.joined(separator: ",") ?? "")
emit("lookup-grouped", lookupRef["studyID"] as? String == study ? "yes" : "no")
emit("lookup-same-kept", lookupSame["studyID"] as? String == study ? "yes" : "no")

let secondStudy = "2.25.160.3"
let secondImage = "2.25.160.4"
let second: [String: Any] = [
    "studyID": secondStudy, "patientID": "CLOUD-161", "patientUID": "patient2", "SOPUIDs": [secondImage]
]

func checkGrouping(_ label: String, _ studies: [[String: Any]], references: [String] = [],
                   instances: [String] = [], patientID: String = "CLOUD-160", owners: [String: String] = [:],
                   joins: Bool = false) {
    let report = NSMutableDictionary(dictionary: [
        "studyID": cloudStudy, "patientID": patientID, "patientUID": "source", "SOPClassUID": pdf,
        "manufacturer": lookupRef["manufacturer"]!, "referencedStudyUIDs": references,
        "referencedSOPInstanceUIDs": instances,
    ])
    var requested: [String] = []
    CloudReportAssociation.associateReports(inFiles: [report], existingStudies: studies,
        studyUIDsForSOPInstanceUIDs: { requested = $0; return owners })
    guard requested == Set(instances).sorted(),
          report["studyID"] as? String == (joins ? study : cloudStudy),
          report["patientUID"] as? String == (joins ? patientUID : "source"),
          report["patientID"] as? String == patientID,
          report[CloudReportAssociation.originalStudyUIDKey] as? String == (joins ? cloudStudy : nil),
          (report["comment"] != nil) == joins else { fail(label) }
}

for catalog in [[target, second], [second, target]] {
    checkGrouping("two referenced studies", catalog, references: [study, secondStudy])
    checkGrouping("two referenced instances", catalog, instances: [image, secondImage])
    checkGrouping("incompatible patient", catalog, references: [secondStudy])
    checkGrouping("incompatible SOP patient", catalog, instances: [secondImage])
    checkGrouping("study and database image disagree", catalog, references: [study],
                  instances: [secondImage], owners: [secondImage: secondStudy])
    checkGrouping("database and local image disagree", catalog, instances: [image], owners: [image: secondStudy])
    checkGrouping("unresolved image", catalog, references: [study], instances: ["2.25.160.404"])
    checkGrouping("unique compatible study", catalog, references: [study], instances: [image], joins: true)
}
var samePatient = second
samePatient["patientID"] = "CLOUD-160"
samePatient["patientUID"] = patientUID
checkGrouping("two studies of one patient", [target, samePatient], references: [study, secondStudy])
var collision = second
collision["studyID"] = study
checkGrouping("reused study UID", [target, collision], instances: [image])
checkGrouping("reused study UID reversed", [collision, target], references: [study])
checkGrouping("duplicate compatible rows", [studyOnly, target], references: [study, study],
              instances: [image, image], owners: [image: study], joins: true)
checkGrouping("same study only via images", [studyOnly], instances: [image, secondImage],
              owners: [image: study, secondImage: study], joins: true)
var ambiguous: [String: String] = [:]
for uid in [study, secondStudy, study] { CloudReportCatalog.record(studyUID: uid, for: image, in: &ambiguous) }
checkGrouping("multiple database owners", [target], references: [study], instances: [image], owners: ambiguous)

emit("cloud-mfr", CloudReportAssociation.isCloudManufacturer("Horos Cloud") ? "yes" : "no")
emit("not-cloud-mfr", CloudReportAssociation.isCloudManufacturer("ACME") ? "yes" : "no")

// A scanner's Dose SR and Enhanced SR for a second exam of the same acquisition:
// their own study, referencing the first one's study and images.
var scannerLookups = 0
let scannerSRs = [("1.2.840.10008.5.1.4.1.1.88.67", "Dose Report"),
                  (CloudReportAssociation.enhancedSRSOPClassUID, "Examination Report")].map { sop, description -> NSMutableDictionary in
    let dict = NSMutableDictionary()
    dict["studyID"] = "2.25.835.1"
    dict["patientUID"] = patientUID
    dict["patientName"] = patient
    dict["SOPClassUID"] = sop
    dict["modality"] = "SR"
    dict["manufacturer"] = "SIEMENS"
    dict["seriesDescription"] = description
    dict["referencedStudyUIDs"] = [study]
    dict["referencedSOPInstanceUIDs"] = [image]
    return dict
}
let scannerDecision = CloudReportAssociation.decision(forReport: scannerSRs[0] as! [String: Any], knownStudies: [target])
emit("scanner-kind", scannerDecision["kind"] as? String ?? "")
emit("scanner-rewrite", bool(scannerDecision, "rewriteStudyID") ? "yes" : "no")
CloudReportAssociation.associateReports(
    inFiles: scannerSRs as NSArray, existingStudies: [studyOnly],
    studyUIDsForSOPInstanceUIDs: { uids in
        scannerLookups += 1
        return [image: study]
    })
emit("scanner-kept", scannerSRs.allSatisfy { $0["studyID"] as? String == "2.25.835.1" } ? "yes" : "no")
emit("scanner-no-provenance", scannerSRs.allSatisfy { $0[CloudReportAssociation.originalStudyUIDKey] == nil && $0["comment"] == nil } ? "yes" : "no")
emit("scanner-lookups", "\(scannerLookups)")

// The batch of an exam: the images are not opened again for the report beside
// them, and the database is asked for its studies only for a cloud report.
func batch(_ report: [String: Any]) -> (reads: [String], studyReads: Int, report: NSMutableDictionary) {
    let images = (0..<50).map { number -> NSMutableDictionary in
        let dict = NSMutableDictionary(dictionary: imageDict)
        dict["SOPUID"] = number == 0 ? image : "2.25.160.5\(number)"
        dict["filePath"] = "/exam/\(number).dcm"
        return dict
    }
    let last: NSMutableDictionary = ["filePath": "/exam/report.dcm", "studyID": cloudStudy, "patientUID": "cloud-other",
                                     "patientID": "CLOUD-160", "SOPClassUID": "1.2.840.10008.5.1.4.1.1.88.67"]
    var reads: [String] = [], studyReads = 0
    CloudReportAssociation.associateReports(
        inFiles: (images + [last]) as NSArray,
        mayBeReport: { CloudReportAssociation.isReportSOPClass($0["SOPClassUID"] as? String) },
        existingStudies: { studyReads += 1; return [] }, studyUIDsForSOPInstanceUIDs: nil,
        identity: { path in reads.append(path); return path == "/exam/report.dcm" ? report : ["manufacturer": "Horos Cloud"] })
    return (reads, studyReads, last)
}
let doseBatch = batch(["manufacturer": "SIEMENS", "referencedSOPInstanceUIDs": [image]])
emit("dose-batch-reads", doseBatch.reads.joined(separator: ","))
emit("dose-batch-study-reads", "\(doseBatch.studyReads)")
emit("dose-batch-kept", doseBatch.report["studyID"] as? String == cloudStudy ? "yes" : "no")
let cloudBatch = batch(["manufacturer": "Horos Cloud", "referencedSOPInstanceUIDs": [image]])
emit("cloud-batch-reads", cloudBatch.reads.joined(separator: ","))
emit("cloud-batch-study-reads", "\(cloudBatch.studyReads)")
emit("cloud-batch-grouped", cloudBatch.report["studyID"] as? String == study ? "yes" : "no")

let fixture = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""
if !fixture.isEmpty {
    let identitySame = CloudReportAssociation.identity(fromFileAtPath: fixture + "/report-same-uid.dcm")
        ?? [:]
    let identityRef = CloudReportAssociation.identity(fromFileAtPath: fixture + "/report-referenced.dcm")
        ?? [:]
    let identityName = CloudReportAssociation.identity(fromFileAtPath: fixture + "/report-name-only.dcm")
        ?? [:]
    let identityImage = CloudReportAssociation.identity(fromFileAtPath: fixture + "/image.dcm")
        ?? [:]
    emit("file-same-study", identitySame["studyID"] as? String ?? "")
    emit("file-same-sop", identitySame["SOPClassUID"] as? String ?? "")
    emit("file-ref-study", identityRef["studyID"] as? String ?? "")
    emit("file-ref-mfr", identityRef["manufacturer"] as? String ?? "")
    let refStudies = (identityRef["referencedStudyUIDs"] as? [String]) ?? []
    let refSOPs = (identityRef["referencedSOPInstanceUIDs"] as? [String]) ?? []
    emit("file-ref-has-study", refStudies.contains(identityImage["studyID"] as? String ?? "missing") ? "yes" : "no")
    emit("file-ref-has-sop", refSOPs.contains(identityImage["SOPUID"] as? String ?? "missing") ? "yes" : "no")
    emit("file-name-study", identityName["studyID"] as? String ?? "")
    emit("file-name-refs", "\(((identityName["referencedSOPInstanceUIDs"] as? [String]) ?? []).count)")

    let existing: [String: Any] = [
        "studyID": identityImage["studyID"] as? String ?? "",
        "patientUID": patientUID,
        "patientName": identityImage["patientName"] as? String ?? "",
        "patientID": identityImage["patientID"] as? String ?? "",
        "SOPUIDs": [identityImage["SOPUID"] as? String ?? ""],
    ]
    let fromFile = NSMutableDictionary()
    fromFile["filePath"] = fixture + "/report-referenced.dcm"
    fromFile["studyID"] = identityRef["studyID"]
    fromFile["patientUID"] = "cloud-other"
    fromFile["patientName"] = identityRef["patientName"]
    fromFile["SOPClassUID"] = identityRef["SOPClassUID"]
    fromFile["seriesDescription"] = identityRef["seriesDescription"]
    fromFile["manufacturer"] = identityRef["manufacturer"]
    CloudReportAssociation.associateReports(inFiles: [fromFile], existingStudies: [existing])
    emit("file-grouped", fromFile["studyID"] as? String == (identityImage["studyID"] as? String) ? "yes" : "no")
    emit("file-original", fromFile[CloudReportAssociation.originalStudyUIDKey] as? String ?? "")
}
'''

results = {}
fixture_dir = None
with tempfile.TemporaryDirectory(prefix='horos-cloud-report-') as directory:
    # Exercise the gate before it faults every study's SOPs: the importer's own
    # incomingLooksLikeCloudReport (DicomFileIndexer.swift) over IsiXDatabase's
    # CloudReportCandidate, which says no for nil and empty metadata as the
    # Objective-C did for a message to nil.
    gate = database[database.index('private func incomingLooksLikeCloudReport('):]
    gate = gate[:gate.index('\n}\n') + 3].replace('private func', 'func', 1)
    gate_source = Path(directory) / 'main.swift'
    gate_source.write_text('import Foundation\nimport IsiXDatabase\nimport IsiXDICOMFile\n' + gate + r'''
let ct: [String: String] = ["SOPClassUID": "1.2.840.10008.5.1.4.1.1.2",
    "modality": "CT", "seriesDescription": "Axial", "manufacturer": "Siemens"]
precondition(!incomingLooksLikeCloudReport([:] as NSDictionary), "absent metadata is not a report")
precondition(!incomingLooksLikeCloudReport(ct as NSDictionary), "ordinary CT is not a report")
for key in ct.keys {
    var missing = ct
    missing.removeValue(forKey: key)
    precondition(!incomingLooksLikeCloudReport(missing as NSDictionary), "missing \(key) triggered a catalog scan")
    missing[key] = ""
    precondition(!incomingLooksLikeCloudReport(missing as NSDictionary), "empty \(key) triggered a catalog scan")
}
let reports: [[String: String]] = [
    ["SOPClassUID": "1.2.840.10008.5.1.4.1.1.104.1"],
    ["SOPClassUID": "1.2.840.10008.5.1.4.1.1.88.11"],
    ["modality": "doc"], ["seriesDescription": "Horos CLOUD report"],
    ["manufacturer": "Horos Cloud"]]
for report in reports {
    precondition(incomingLooksLikeCloudReport(report as NSDictionary), "report was skipped: \(report)")
}
''')
    # The SOP classes are the IsiXDICOMFile module's.
    modules = Path(directory) / 'modules'
    isix_modules.build_module('IsiXImaging', modules)
    gate_binary = Path(directory) / 'gate'
    subprocess.run(['xcrun', 'swiftc', *isix_modules.module_flags('IsiXDatabase', modules),
                    *isix_modules.module_flags('IsiXDICOMFile', modules, ['-I', str(modules)]), '-lIsiXImaging',
                    str(gate_source), '-framework', 'Cocoa', '-o', str(gate_binary)],
                   check=True, capture_output=True)
    subprocess.run([str(gate_binary)], check=True, capture_output=True, timeout=10)
    gate_source.unlink()
    fixture = Path(directory) / 'fixture'
    try:
        subprocess.run([sys.executable, str(generator), str(fixture)], check=True,
                       capture_output=True, text=True)
        fixture_dir = fixture
    except subprocess.CalledProcessError as error:
        failures.append('generate-cloud-report-fixture.py failed: %s' % (error.stderr or error.stdout))

    (Path(directory) / 'main.swift').write_text(DRIVER)
    binary = Path(directory) / 'associate'
    built = subprocess.run(
        ['xcrun', '--sdk', 'macosx', 'swiftc', *isix_modules.module_flags('IsiXDatabase', modules), '-o', str(binary),
         str(swift), str(Path(directory) / 'main.swift')],
        capture_output=True, text=True)
    if built.returncode != 0:
        failures.append('CloudReportAssociation.swift did not compile:\n%s' % built.stderr[-2000:])
    else:
        ran = subprocess.run(
            [str(binary), str(fixture) if fixture.is_dir() else ''],
            capture_output=True, text=True, timeout=30)
        if ran.returncode != 0:
            failures.append('the association driver failed: %s%s' % (ran.stderr[-800:], ran.stdout[-400:]))
        for line in ran.stdout.splitlines():
            key, _, value = line.partition('\t')
            results[key] = value

    if fixture.is_dir() and (fixture / 'manifest.json').is_file():
        manifest = json.loads((fixture / 'manifest.json').read_text())
        if results.get('file-same-study') != manifest['study']:
            failures.append('same-UID report StudyInstanceUID %s != %s' % (
                results.get('file-same-study'), manifest['study']))
        if results.get('file-ref-study') != manifest['cloud_study_referenced']:
            failures.append('referenced report StudyInstanceUID was not the Cloud UID')
        if results.get('file-original') != manifest['cloud_study_referenced']:
            failures.append('file grouping provenance %s != %s' % (
                results.get('file-original'), manifest['cloud_study_referenced']))

expected = {
    'same-kind': 'same-study',
    'same-belongs': 'yes',
    'same-rewrite': 'no',
    'ref-kind': 'referenced-study',
    'ref-belongs': 'yes',
    'ref-rewrite': 'yes',
    'ref-target': '2.25.160.1',
    'ref-original': '2.25.160.9',
    'name-kind': 'name-only',
    'name-belongs': 'no',
    'name-rewrite': 'no',
    'ct-kind': 'not-a-report',
    'ct-rewrite': 'no',
    'osirix-kind': 'not-a-report',
    'group-same': 'yes',
    'group-ref': 'yes',
    'group-ref-patient': 'yes',
    'group-ref-original': '2.25.160.9',
    'group-name': 'yes',
    'group-name-patient': 'yes',
    'groups': '1',
    'groups-with-name': '2',
    'lookup-calls': '1',
    'lookup-uids': '2.25.160.2',
    'lookup-grouped': 'yes',
    'lookup-same-kept': 'yes',
    'cloud-mfr': 'yes',
    'not-cloud-mfr': 'no',
    'scanner-kind': 'not-a-report',
    'scanner-rewrite': 'no',
    'scanner-kept': 'yes',
    'scanner-no-provenance': 'yes',
    'scanner-lookups': '0',
    'dose-batch-reads': '/exam/report.dcm',
    'dose-batch-study-reads': '0',
    'dose-batch-kept': 'yes',
    'cloud-batch-reads': '/exam/report.dcm',
    'cloud-batch-study-reads': '1',
    'cloud-batch-grouped': 'yes',
}
for key, value in expected.items():
    if results.get(key) != value:
        failures.append('%s: expected %r, got %r' % (key, value, results.get(key)))

if 'Horos Cloud report originally StudyInstanceUID 2.25.160.9' not in results.get('provenance', ''):
    failures.append('provenance comment was not kept: %s' % results.get('provenance'))

if results.get('file-same-sop') not in (None, ''):
    if results.get('file-same-sop') != '1.2.840.10008.5.1.4.1.1.104.1':
        failures.append('same-UID report is not Encapsulated PDF: %s' % results.get('file-same-sop'))
    if results.get('file-ref-has-study') != 'yes':
        failures.append('referenced report did not name the target StudyInstanceUID')
    if results.get('file-ref-has-sop') != 'yes':
        failures.append('referenced report did not name the target SOP Instance UID')
    if results.get('file-name-study') == results.get('file-same-study'):
        failures.append('name-only report reused the target StudyInstanceUID')
    if results.get('file-name-refs') not in (None, '0'):
        failures.append('name-only report unexpectedly carried SOP references')
    if results.get('file-grouped') != 'yes':
        failures.append('file-based referenced report was not grouped with the study')
    if results.get('file-ref-mfr') != 'Horos Cloud':
        failures.append('Cloud manufacturer was not read from the fixture: %s' % results.get('file-ref-mfr'))
elif not any('generate-cloud-report-fixture.py failed' in item for item in failures):
    failures.append('the DICOM fixtures were not read')

if failures:
    print('FAIL: ' + '; '.join(failures))
    sys.exit(1)
print('PASS: Cloud reports require one compatible study across batch and database references')
