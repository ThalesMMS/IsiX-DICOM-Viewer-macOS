//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import IsiXDatabase

/// Whether a Horos Cloud report (Encapsulated PDF / SR) belongs to a study.
///
/// Horos Cloud writes a DICOM object for the report. When that object carries a
/// new Study Instance UID, import used to open a second study. The same patient
/// name is not a reason to join it: two people can share a name. The report
/// belongs to a study when its Study Instance UID matches, or when its
/// references identify one compatible study. The original UID stays on the
/// dictionary so the file on disk is not rewritten.
@objc(HorosCloudReportAssociation)
public final class CloudReportAssociation: NSObject {

    @objc public static let encapsulatedPDFSOPClassUID = "1.2.840.10008.5.1.4.1.1.104.1"
    @objc public static let encapsulatedCDASOPClassUID = "1.2.840.10008.5.1.4.1.1.104.2"
    @objc public static let basicTextSRSOPClassUID = "1.2.840.10008.5.1.4.1.1.88.11"
    @objc public static let enhancedSRSOPClassUID = "1.2.840.10008.5.1.4.1.1.88.22"
    @objc public static let comprehensiveSRSOPClassUID = "1.2.840.10008.5.1.4.1.1.88.33"

    @objc public static let originalStudyUIDKey = "cloudReportOriginalStudyUID"
    @objc public static let decisionKindKey = "kind"
    @objc public static let belongsKey = "belongs"
    @objc public static let rewriteKey = "rewriteStudyID"
    @objc public static let reasonKey = "reason"
    @objc public static let targetStudyUIDKey = "targetStudyUID"
    @objc public static let originalStudyUIDResultKey = "originalStudyUID"
    @objc public static let targetPatientUIDKey = "targetPatientUID"

    @objc public static let kindSameStudy = "same-study"
    @objc public static let kindReferencedStudy = "referenced-study"
    @objc public static let kindReferencedInstance = "referenced-instance"
    @objc public static let kindNameOnly = "name-only"
    @objc public static let kindUnrelated = "unrelated"
    @objc public static let kindNotAReport = "not-a-report"

    private static let osiriXInternalSeries: Set<String> = [
        "OsiriX Annotations SR",
        "OsiriX ROI SR",
        "OsiriX Report SR",
        "OsiriX WindowsState SR",
    ]

    private static let reportSOPClasses: Set<String> = [
        encapsulatedPDFSOPClassUID,
        encapsulatedCDASOPClassUID,
        basicTextSRSOPClassUID,
        enhancedSRSOPClassUID,
        comprehensiveSRSOPClassUID,
        "1.2.840.10008.5.1.4.1.1.88.34", // Comprehensive 3D SR
        "1.2.840.10008.5.1.4.1.1.88.67", // X-Ray Radiation Dose SR
    ]

    @objc(isReportSOPClass:)
    public static func isReportSOPClass(_ uid: String?) -> Bool {
        guard let uid, !uid.isEmpty else { return false }
        return reportSOPClasses.contains(uid)
    }

    @objc(isCloudManufacturer:)
    public static func isCloudManufacturer(_ name: String?) -> Bool {
        guard let name, !name.isEmpty else { return false }
        let folded = name.lowercased().replacingOccurrences(of: " ", with: "")
        return folded.contains("horoscloud")
    }

    /// Only an object Horos Cloud wrote. A report SOP class or a DOC modality is
    /// not enough: a scanner's Dose SR or Enhanced SR carries its own study's UID
    /// and references the images of the exam it was acquired with, often another
    /// study. Joining it there left its own study empty for ever.
    public static func isReportCandidate(_ item: [String: Any]) -> Bool {
        let description = string(item["seriesDescription"])
        if osiriXInternalSeries.contains(description) {
            return false
        }
        if isCloudManufacturer(string(item["manufacturer"])) {
            return true
        }
        if description.lowercased().contains("horos cloud") {
            return true
        }
        return false
    }

    @objc(provenanceLineWithOriginalStudyUID:)
    public static func provenanceLine(originalStudyUID: String) -> String {
        "Horos Cloud report originally StudyInstanceUID \(originalStudyUID)"
    }

    /// Whether the report belongs to a known study, and whether grouping should
    /// take that study's UID. Name alone never rewrites the grouping key.
    @objc(decisionForReport:knownStudies:)
    public static func decision(forReport report: [String: Any],
                                knownStudies: [[String: Any]]) -> [String: Any] {
        let reportUID = string(report["studyID"])
        if !isReportCandidate(report) {
            return [
                belongsKey: false,
                rewriteKey: false,
                decisionKindKey: kindNotAReport,
                reasonKey: "not a report DICOM object",
                originalStudyUIDResultKey: reportUID,
            ]
        }

        let catalog = catalog(for: knownStudies)
        return decision(forReport: report, catalog: catalog, references: Identity.collect(from: report), owners: [:])
    }

    private static func catalog(for studies: [[String: Any]]) -> CloudReportCatalog {
        var catalog = CloudReportCatalog()
        for entry in studies {
            catalog.add(studyUID: string(entry["studyID"]), patientID: string(entry["patientID"]),
                        patientUID: string(entry["patientUID"]), patientName: string(entry["patientName"]),
                        instances: strings(entry["SOPUIDs"]) + strings(entry["SOPUID"]))
        }
        return catalog
    }

    private static func decision(forReport report: [String: Any], catalog: CloudReportCatalog,
                                 references: Identity, owners: [String: String]) -> [String: Any] {
        let reportUID = string(report["studyID"])
        if let match = catalog.target(studyUID: reportUID, patientID: string(report["patientID"]),
                                      referencedStudies: references.referencedStudyUIDs,
                                      referencedInstances: references.referencedSOPUIDs, databaseOwners: owners) {
            let same = match.studyUID == reportUID
            let byStudy = references.referencedStudyUIDs.contains(match.studyUID)
            return [
                belongsKey: true,
                rewriteKey: !same,
                decisionKindKey: same ? kindSameStudy : (byStudy ? kindReferencedStudy : kindReferencedInstance),
                reasonKey: same ? "StudyInstanceUID matches the target study"
                    : (byStudy ? "Referenced Study Instance UID belongs to the target study"
                        : "Referenced SOP Instance UID belongs to the target study"),
                targetStudyUIDKey: match.studyUID,
                targetPatientUIDKey: match.patientUID,
                originalStudyUIDResultKey: reportUID,
            ]
        }

        if catalog.contains(patientName: string(report["patientName"])) {
            return [
                belongsKey: false,
                rewriteKey: false,
                decisionKindKey: kindNameOnly,
                reasonKey: "same patient name is not enough to join a study",
                originalStudyUIDResultKey: reportUID,
            ]
        }

        return [
            belongsKey: false,
            rewriteKey: false,
            decisionKindKey: kindUnrelated,
            reasonKey: "No single compatible study matches the report",
            originalStudyUIDResultKey: reportUID,
        ]
    }

    /// Rewrites the grouping key on report dictionaries that belong by reference.
    /// Dictionaries that are not mutable are left alone. The DICOM file is not
    /// rewritten: the original Study Instance UID remains the provenance.
    @objc(associateReportsInFiles:existingStudies:)
    public static func associateReports(inFiles files: NSArray, existingStudies: [Any]) {
        associateReports(inFiles: files, existingStudies: existingStudies, studyUIDsForSOPInstanceUIDs: nil)
    }

    /// `existingStudies` may leave out SOPUIDs: a database holds millions of
    /// images. Check the referenced instances together before changing a
    /// grouping key, even if a study reference already names a candidate.
    @objc(associateReportsInFiles:existingStudies:studyUIDsForSOPInstanceUIDs:)
    public static func associateReports(inFiles files: NSArray, existingStudies: [Any],
                                        studyUIDsForSOPInstanceUIDs lookup: (([String]) -> [String: String])?) {
        associateReports(inFiles: files, mayBeReport: { _ in true }, existingStudies: { existingStudies },
                         studyUIDsForSOPInstanceUIDs: lookup)
    }

    /// The association of an import's batch, which has the images of whole exams
    /// beside a report. Only the files of `mayBeReport` are read again, for what
    /// the import does not read of them: the manufacturer and the references. The
    /// others are known by what was read already. `existingStudies` is asked only
    /// when one of them is a cloud report: the dose report of a CT is not.
    static func associateReports(inFiles files: NSArray, mayBeReport: (NSDictionary) -> Bool, existingStudies: () -> [Any],
                                 studyUIDsForSOPInstanceUIDs lookup: (([String]) -> [String: String])?,
                                 identity: (String) -> [String: Any]? = { CloudReportAssociation.identity(fromFileAtPath: $0) }) {
        var reports: [NSMutableDictionary] = [], others: [NSMutableDictionary] = []
        for dict in files.compactMap({ $0 as? NSMutableDictionary }) {
            guard mayBeReport(dict) else {
                others.append(dict)
                continue
            }
            mergeFileIdentity(into: dict, identity: identity)
            if isReportCandidate(dictionary(dict)) { reports.append(dict) } else { others.append(dict) }
        }
        guard !reports.isEmpty else { return }
        let studies = existingStudies().compactMap(asStringKeyedDictionary) + others.map(dictionary)
        let catalog = catalog(for: studies)
        let pending = reports.filter { !catalog.contains(studyUID: string($0["studyID"])) }
        let references = pending.map { Identity.collect(from: dictionary($0)) }
        let instances = references.reduce(into: Set<String>()) { $0.formUnion($1.referencedSOPUIDs) }
        let owners = instances.isEmpty ? [:] : lookup?(instances.sorted()) ?? [:]
        for (dict, refs) in zip(pending, references) {
            let decided = decision(forReport: dictionary(dict), catalog: catalog, references: refs, owners: owners)
            let rewrite = (decided[rewriteKey] as? Bool)
                ?? ((decided[rewriteKey] as? NSNumber)?.boolValue ?? false)
            guard rewrite,
                  let target = decided[targetStudyUIDKey] as? String,
                  !target.isEmpty
            else { continue }
            let original = string(dict[originalStudyUIDKey])
            let current = string(dict["studyID"])
            let kept = original.isEmpty ? current : original
            dict[originalStudyUIDKey] = kept
            dict["studyID"] = target
            if let patientUID = decided[targetPatientUIDKey] as? String, !patientUID.isEmpty {
                dict["patientUID"] = patientUID
            }
            if dict["comment"] == nil {
                dict["comment"] = provenanceLine(originalStudyUID: kept)
            }
            NSLog("HorosCloudReportAssociation: grouping %@ under %@ (%@)",
                  kept, target, string(decided[reasonKey]))
        }
    }

    /// Study Instance UID, references and identity tags from a Part 10 file.
    @objc(identityFromFileAtPath:)
    public static func identity(fromFileAtPath path: String) -> [String: Any]? {
        // Mapped: the reader stops at the Pixel Data, and the rest is not read.
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
        return DICOMUIDReader.identity(from: data)
    }

    private static func mergeFileIdentity(into dict: NSMutableDictionary, identity: (String) -> [String: Any]?) {
        let path = string(dict["filePath"])
        guard !path.isEmpty, let identity = identity(path) else { return }
        if string(dict["studyID"]).isEmpty, let study = identity["studyID"] {
            dict["studyID"] = study
        }
        if dict["SOPClassUID"] == nil, let sop = identity["SOPClassUID"] {
            dict["SOPClassUID"] = sop
        }
        if dict["SOPUID"] == nil, let sop = identity["SOPUID"] {
            dict["SOPUID"] = sop
        }
        if dict["manufacturer"] == nil, let manufacturer = identity["manufacturer"] {
            dict["manufacturer"] = manufacturer
        }
        if dict["modality"] == nil, let modality = identity["modality"] {
            dict["modality"] = modality
        }
        if dict["seriesDescription"] == nil, let description = identity["seriesDescription"] {
            dict["seriesDescription"] = description
        }
        if dict["patientName"] == nil, let name = identity["patientName"] {
            dict["patientName"] = name
        }
        if string(dict["patientID"]).isEmpty, let patientID = identity["patientID"] {
            dict["patientID"] = patientID
        }
        dict["referencedSOPInstanceUIDs"] = union(
            dict["referencedSOPInstanceUIDs"], identity["referencedSOPInstanceUIDs"])
        dict["referencedStudyUIDs"] = union(
            dict["referencedStudyUIDs"], identity["referencedStudyUIDs"])
    }

    private static func dictionary(_ dict: NSMutableDictionary) -> [String: Any] {
        asStringKeyedDictionary(dict) ?? [:]
    }

    private static func asStringKeyedDictionary(_ item: Any) -> [String: Any]? {
        if let typed = item as? [String: Any] {
            return typed
        }
        guard let ns = item as? NSDictionary else { return nil }
        var mapped: [String: Any] = [:]
        ns.enumerateKeysAndObjects { key, value, _ in
            if let key = key as? String {
                mapped[key] = value
            }
        }
        return mapped
    }

    fileprivate static func string(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    fileprivate static func strings(_ value: Any?) -> [String] {
        if let text = value as? String, !text.isEmpty { return [text] }
        if let array = value as? [String] { return array.filter { !$0.isEmpty } }
        if let array = value as? [Any] {
            return array.map { string($0) }.filter { !$0.isEmpty }
        }
        return []
    }

    private static func union(_ first: Any?, _ second: Any?) -> [String] {
        Array(Set(strings(first) + strings(second))).sorted()
    }
}

private struct Identity {
    var referencedStudyUIDs: Set<String> = []
    var referencedSOPUIDs: Set<String> = []

    static func collect(from dictionary: [String: Any]) -> Identity {
        var identity = Identity()
        identity.referencedStudyUIDs.formUnion(CloudReportAssociation.strings(dictionary["referencedStudyUIDs"]))
        identity.referencedSOPUIDs.formUnion(CloudReportAssociation.strings(dictionary["referencedSOPInstanceUIDs"]))
        identity.referencedSOPUIDs.formUnion(CloudReportAssociation.strings(dictionary["referencedSOPInstanceUID"]))
        return identity
    }
}

/// Enough of a Part 10 reader to recover Study Instance UID and references.
/// Explicit VR little endian is the transfer syntax of the synthetic fixtures;
/// implicit VR little endian is accepted for the dataset after the meta header.
private enum DICOMUIDReader {
    static func identity(from data: Data) -> [String: Any]? {
        guard data.count > 132,
              data[128..<132] == Data("DICM".utf8)
        else { return nil }
        var reader = Reader(data: data, offset: 132, explicit: true, littleEndian: true)
        var transferSyntax = "1.2.840.10008.1.2.1"
        var tags = CollectedTags()
        guard reader.readDataset(into: &tags, inSequence: 0, stopGroup: 0x0003, onElement: { tag, _, bytes in
            if tag == 0x0002_0010 {
                transferSyntax = decodeUI(bytes)
            }
        }) else { return nil }
        reader.explicit = transferSyntax != "1.2.840.10008.1.2"
        reader.littleEndian = transferSyntax != "1.2.840.10008.1.2.2"
        guard reader.readDataset(into: &tags, inSequence: 0, stopGroup: nil, onElement: nil) else { return nil }
        guard !tags.studyUID.isEmpty || !tags.sopClassUID.isEmpty else { return nil }
        var result: [String: Any] = [:]
        if !tags.studyUID.isEmpty { result["studyID"] = tags.studyUID }
        if !tags.sopClassUID.isEmpty { result["SOPClassUID"] = tags.sopClassUID }
        if !tags.sopInstanceUID.isEmpty { result["SOPUID"] = tags.sopInstanceUID }
        if !tags.patientName.isEmpty { result["patientName"] = tags.patientName }
        if !tags.patientID.isEmpty { result["patientID"] = tags.patientID }
        if !tags.modality.isEmpty { result["modality"] = tags.modality }
        if !tags.manufacturer.isEmpty { result["manufacturer"] = tags.manufacturer }
        if !tags.seriesDescription.isEmpty { result["seriesDescription"] = tags.seriesDescription }
        if !tags.referencedStudyUIDs.isEmpty {
            result["referencedStudyUIDs"] = Array(tags.referencedStudyUIDs).sorted()
        }
        if !tags.referencedSOPUIDs.isEmpty {
            result["referencedSOPInstanceUIDs"] = Array(tags.referencedSOPUIDs).sorted()
        }
        return result
    }

    private static func decodeUI(_ bytes: Data) -> String {
        String(data: bytes, encoding: .ascii)?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
            ?? ""
    }
}

private struct CollectedTags {
    var studyUID = ""
    var sopClassUID = ""
    var sopInstanceUID = ""
    var patientName = ""
    var patientID = ""
    var modality = ""
    var manufacturer = ""
    var seriesDescription = ""
    var referencedStudyUIDs = Set<String>()
    var referencedSOPUIDs = Set<String>()
}

private struct Reader {
    let data: Data
    let limit: Int
    var offset: Int
    var explicit: Bool
    var littleEndian: Bool
    /// How many sequences and items are open around what is read.
    let depth: Int

    init(data: Data, offset: Int, explicit: Bool, littleEndian: Bool, limit: Int? = nil, depth: Int = 0) {
        self.data = data
        self.limit = min(data.count, limit ?? data.count)
        self.offset = offset
        self.explicit = explicit
        self.littleEndian = littleEndian
        self.depth = depth
    }

    /// Sequences and items are read by recursion, on the 512 KB stack of the
    /// import's thread: a file of a few kilobytes that nests thousands of them
    /// took the application down. No report comes near 32 sequences, each with
    /// its item, one inside the other.
    private static let deepestNesting = 64
    private let pixelData: UInt32 = 0x7FE0_0010
    private let undefinedLength = 0xFFFF_FFFF

    private let itemStart: UInt32 = 0xFFFE_E000
    private let itemDelim: UInt32 = 0xFFFE_E00D
    private let seqDelim: UInt32 = 0xFFFE_E0DD
    private static let longExplicit: Set<String> = [
        "OB", "OD", "OF", "OL", "OV", "OW", "SQ", "SV", "UC", "UN", "UR", "UT", "UV",
    ]

    /// False when the file nests deeper than is read: what was collected until
    /// there does not say what the file refers to.
    mutating func readDataset(into tags: inout CollectedTags,
                               inSequence: UInt32,
                               stopGroup: UInt16?,
                               onElement: ((UInt32, String, Data) -> Void)?) -> Bool {
        while offset + 8 <= limit {
            let tag = peekTag()
            if let stopGroup, UInt16(tag >> 16) >= stopGroup {
                return true
            }
            if tag == itemDelim || tag == seqDelim {
                _ = readTag()
                _ = readUInt32()
                if tag == seqDelim || inSequence != 0 {
                    return true
                }
                continue
            }
            if tag == itemStart {
                _ = readTag()
                let length = Int(readUInt32())
                guard readNested(length, into: &tags, inSequence: inSequence, stopGroup: stopGroup, onElement: onElement)
                else { return false }
                continue
            }

            _ = readTag()
            let vr: String
            let length: Int
            if explicit && !isDelimitation(tag) {
                vr = readVR()
                if Self.longExplicit.contains(vr) {
                    offset += 2
                    length = Int(readUInt32())
                } else {
                    length = Int(readUInt16())
                }
            } else {
                vr = ""
                length = Int(readUInt32())
            }

            // Before the sequences: compressed Pixel Data has no length either, and
            // what its fragments hold is an image, not elements. Nothing looked for
            // comes after that of the file; one inside a sequence is an icon's.
            if tag == pixelData {
                if depth == 0 { return true }
                skipPixelData(length)
                continue
            }

            if length == undefinedLength || vr == "SQ" || isSequenceTag(tag) {
                guard readNested(length, into: &tags, inSequence: tag, stopGroup: stopGroup, onElement: onElement)
                else { return false }
                continue
            }

            if tag == 0x0042_0011 {
                skip(length)
                continue
            }

            let bytes = consume(length)
            onElement?(tag, vr, bytes)
            record(tag, inSequence: inSequence, bytes: bytes, into: &tags)
        }
        return true
    }

    /// Reads the sequence or item that begins here, and goes past it.
    private mutating func readNested(_ length: Int, into tags: inout CollectedTags, inSequence: UInt32, stopGroup: UInt16?,
                                     onElement: ((UInt32, String, Data) -> Void)?) -> Bool {
        guard depth < Self.deepestNesting else { return false }
        let bounded = length != undefinedLength
        let end = bounded ? min(limit, offset + length) : limit
        var nested = Reader(data: data, offset: offset, explicit: explicit, littleEndian: littleEndian, limit: end, depth: depth + 1)
        guard nested.readDataset(into: &tags, inSequence: inSequence, stopGroup: stopGroup, onElement: onElement) else { return false }
        offset = bounded ? end : nested.offset
        return true
    }

    /// Goes past Pixel Data, or past its fragments when it has no length.
    private mutating func skipPixelData(_ length: Int) {
        guard length == undefinedLength else { return skip(length) }
        while offset + 8 <= limit, peekTag() == itemStart {
            _ = readTag()
            skip(Int(readUInt32()))
        }
        if peekTag() == seqDelim { skip(8) }
    }

    private func isSequenceTag(_ tag: UInt32) -> Bool {
        tag == 0x0008_1110 || tag == 0x0008_1115 || tag == 0x0008_1140
            || tag == 0x0008_1199 || tag == 0x0040_A375
    }

    private func isDelimitation(_ tag: UInt32) -> Bool {
        tag == itemStart || tag == itemDelim || tag == seqDelim
    }

    private mutating func record(_ tag: UInt32, inSequence: UInt32, bytes: Data,
                                  into tags: inout CollectedTags) {
        let text = String(data: bytes, encoding: .ascii)?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
            ?? ""
        guard !text.isEmpty else { return }
        switch tag {
        case 0x0020_000D:
            if inSequence == 0 && tags.studyUID.isEmpty {
                tags.studyUID = text
            } else if inSequence != 0 {
                tags.referencedStudyUIDs.insert(text)
            }
        case 0x0008_0016:
            if inSequence == 0 { tags.sopClassUID = text }
        case 0x0008_0018:
            if inSequence == 0 { tags.sopInstanceUID = text }
        case 0x0010_0010:
            if inSequence == 0 { tags.patientName = text }
        case 0x0010_0020:
            if inSequence == 0 { tags.patientID = text }
        case 0x0008_0060:
            if inSequence == 0 { tags.modality = text }
        case 0x0008_0070:
            if inSequence == 0 { tags.manufacturer = text }
        case 0x0008_103E:
            if inSequence == 0 { tags.seriesDescription = text }
        case 0x0008_1155:
            if inSequence == 0x0008_1110 {
                tags.referencedStudyUIDs.insert(text)
            } else {
                tags.referencedSOPUIDs.insert(text)
            }
        default:
            break
        }
    }

    private func peekTag() -> UInt32 {
        guard offset + 4 <= limit else { return 0 }
        let group = readUInt16(at: offset)
        let element = readUInt16(at: offset + 2)
        return (UInt32(group) << 16) | UInt32(element)
    }

    private mutating func readTag() -> UInt32 {
        let tag = peekTag()
        offset += 4
        return tag
    }

    private mutating func readVR() -> String {
        guard offset + 2 <= limit else { return "" }
        let vr = String(data: data[offset..<offset + 2], encoding: .ascii) ?? ""
        offset += 2
        return vr
    }

    private mutating func readUInt16() -> UInt16 {
        let value = readUInt16(at: offset)
        offset += 2
        return value
    }

    private mutating func readUInt32() -> UInt32 {
        let value = readUInt32(at: offset)
        offset += 4
        return value
    }

    private func readUInt16(at position: Int) -> UInt16 {
        guard position + 2 <= limit else { return 0 }
        let lo = UInt16(data[position])
        let hi = UInt16(data[position + 1])
        return littleEndian ? lo | (hi << 8) : (lo << 8) | hi
    }

    private func readUInt32(at position: Int) -> UInt32 {
        guard position + 4 <= limit else { return 0 }
        let b0 = UInt32(data[position])
        let b1 = UInt32(data[position + 1])
        let b2 = UInt32(data[position + 2])
        let b3 = UInt32(data[position + 3])
        if littleEndian {
            return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
        }
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    private mutating func skip(_ length: Int) {
        offset = max(offset, min(limit, offset + length))
    }

    private mutating func consume(_ length: Int) -> Data {
        guard length >= 0, offset <= limit else { return Data() }
        let end = min(limit, offset + length)
        let slice = data.subdata(in: offset..<end)
        offset = end
        return slice
    }
}
