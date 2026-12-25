//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Testing
@testable import IsiXDICOMNetwork

/// How the listener checks a request and turns its keys into the conditions
/// it fetches with. What it answers through the application, against the
/// revision before the conversion, is the in-app comparison recorded with the
/// change; here the rules are checked on their own, with dates written as
/// their text.
struct SCPQueryMatchingTests {

    /// Dates as text. Short values stand for reference-date offsets.
    final class Environment: SCPMatchingEnvironment {
        var logged: [String] = []
        var calendar: Calendar {
            var local = Calendar(identifier: .gregorian)
            local.timeZone = NSTimeZone.default
            return local
        }
        func string(_ bytes: [UInt8], characterSet: String?) -> String? { String(decoding: bytes, as: UTF8.self) }
        func patientNamePredicate(_ name: String?) -> NSPredicate? { NSPredicate(format: "name LIKE[cd] %@", name ?? "") }
        func sopInstanceUIDPredicate(_ uid: String) -> NSPredicate { NSPredicate(format: "uid == %@", uid) }
        func date(_ string: String?) -> String? { string }
        func isQuery(_ value: String) -> Bool { value.contains("-") }
        func queryString(_ value: String) -> String? { value }
        func startOfDay(_ value: String?) -> TimeInterval {
            DICOMDateTime.day(value ?? "", calendar: calendar)?.timeIntervalSinceReferenceDate ?? Double(value ?? "") ?? 0
        }
        func endOfDay(_ value: String?) -> TimeInterval {
            guard let day = DICOMDateTime.day(value ?? "", calendar: calendar) else { return (Double(value ?? "") ?? 0) + 1 }
            return calendar.date(byAdding: .day, value: 1, to: day)!.timeIntervalSinceReferenceDate
        }
        func log(_ message: String) { logged.append(message) }
    }

    static func element(_ tag: DICOMTag, _ value: String?, name: String = "Key") -> SCPIdentifierElement {
        SCPIdentifierElement(tag: tag, value: value.map { Array($0.utf8) }, length: value?.utf8.count ?? 0, name: name)
    }

    @Test func aRequestNeedsTheStudyRootModelAndALevel() {
        let find = QueryRetrieveService.findStudyRoot.rawValue
        let level = Self.element(.queryRetrieveLevel, "STUDY")
        #expect(SCPRequestCheck.check(service: .find, sopClass: find, elements: [level]) == .accepted)
        #expect(SCPRequestCheck.check(service: .find, sopClass: "1.2.840.10008.5.1.4.1.2.1.1", elements: [level]) == .sopClassNotSupported)
        #expect(SCPRequestCheck.check(service: .retrieve, sopClass: find, elements: [level]) == .sopClassNotSupported)
        #expect(SCPRequestCheck.check(service: .retrieve, sopClass: QueryRetrieveService.getStudyRoot.rawValue, elements: [level]) == .accepted)
        #expect(SCPRequestCheck.check(service: .find, sopClass: find, elements: []) == .missingLevel)
        #expect(SCPRequestCheck.check(service: .find, sopClass: find, elements: [Self.element(.queryRetrieveLevel, "study")]) == .accepted)
        #expect(SCPRequestCheck.check(service: .find, sopClass: find, elements: [Self.element(.queryRetrieveLevel, "STUDYX")]) == .accepted)
        #expect(SCPRequestCheck.check(service: .find, sopClass: find, elements: [Self.element(.queryRetrieveLevel, "WORKLIST")]) == .unknownLevel)
        #expect(SCPRequestCheck.check(service: .find, sopClass: find, elements: [Self.element(.queryRetrieveLevel, nil)]) == .unknownLevel)
    }

    @Test func theCharacterSetHasEveryTermOfTheRequests() {
        #expect(SCPQueryMatching.characterSet(ofSpecificCharacterSet: nil) == "ISO_IR 100")
        #expect(SCPQueryMatching.characterSet(ofSpecificCharacterSet: Array("ISO_IR 192".utf8)) == "ISO_IR 192")
        #expect(SCPQueryMatching.characterSet(ofSpecificCharacterSet: Array("\\ISO 2022 IR 87".utf8)) == "\\ISO 2022 IR 87")
        #expect(SCPQueryMatching.characterSet(ofSpecificCharacterSet: [0xFF, 0xFE]) == nil)
    }

    /// A name in kanji or hangul, in the usual declaration of Japan and Korea:
    /// an empty first term, and the characters after the escape sequence of the
    /// second. The text a file has in them is DICOMTextDecodingTests'.
    @Test func aNameInKanjiOrHangulFindsItsStudy() {
        final class Escapes: SCPMatchingEnvironment {
            let base = Environment()
            func string(_ bytes: [UInt8], characterSet: String?) -> String? {
                switch characterSet {
                case "\\ISO 2022 IR 87": return String(data: Data(bytes), encoding: .iso2022JP)
                case "\\ISO 2022 IR 149":
                    // EUC-KR, but for the escape sequence ESC $ ) C.
                    let text = Data(bytes).split(separator: 0x1B).map { $0.starts(with: Array("$)C".utf8)) ? $0.dropFirst(3) : $0 }.joined()
                    return String(data: Data(text), encoding: String.Encoding(rawValue: 0x8000_0940))
                default: return String(data: Data(bytes), encoding: .isoLatin1)
                }
            }
            func patientNamePredicate(_ name: String?) -> NSPredicate? { base.patientNamePredicate(name) }
            func sopInstanceUIDPredicate(_ uid: String) -> NSPredicate { base.sopInstanceUIDPredicate(uid) }
            func date(_ string: String?) -> String? { string }
            func isQuery(_ value: String) -> Bool { base.isQuery(value) }
            func queryString(_ value: String) -> String? { value }
            func startOfDay(_ value: String?) -> TimeInterval { base.startOfDay(value) }
            func endOfDay(_ value: String?) -> TimeInterval { base.endOfDay(value) }
            func log(_ message: String) {}
        }
        let names = ["YAMADA^TAROU=山田^太郎", "HONG^GILDONG=洪^吉洞", "SMITH^JOHN"]
        func found(_ value: [UInt8], _ declared: String?, _ tag: DICOMTag = .patientName, _ field: String = "name") -> [String] {
            let conditions = SCPQueryMatching.predicates(
                level: "STUDY", elements: [SCPIdentifierElement(tag: tag, value: value, length: value.count, name: "Key")],
                characterSet: SCPQueryMatching.characterSet(ofSpecificCharacterSet: declared.map { Array($0.utf8) }), environment: Escapes())
            return names.filter { conditions.predicate?.evaluate(with: [field: $0, "hasDICOM": true]) == true }
        }
        let kanji: [UInt8] = [0x1B, 0x24, 0x42, 0x3B, 0x33, 0x45, 0x44, 0x1B, 0x28, 0x42]
        let hangul: [UInt8] = [0x1B, 0x24, 0x29, 0x43, 0xFB, 0xF3]
        for (tag, field) in [(DICOMTag.patientName, "name"), (.studyDescription, "studyName"), (.referringPhysicianName, "referringPhysician")] {
            #expect(found(Array("*".utf8) + kanji + Array("*".utf8), "\\ISO 2022 IR 87", tag, field) == [names[0]])
            #expect(found(Array("*=".utf8) + kanji + Array("^??".utf8), "\\ISO 2022 IR 87", tag, field) == [names[0]])
            #expect(found(Array("*".utf8) + hangul + Array("^*".utf8), "\\ISO 2022 IR 149", tag, field) == [names[1]])
        }
        for declared in [nil, "ISO_IR 100", "\\ISO 2022 IR 87", "\\ISO 2022 IR 149"] {
            #expect(found(Array("SMITH*".utf8), declared) == [names[2]])
        }
    }

    @Test func identifiersMatchTheEntireValueAndOnlyExplicitWildcardsExpand() {
        for (tag, field) in [(DICOMTag.patientID, "patientID"), (.accessionNumber, "accessionNumber")] {
            let ids = ["P42", "P42X42P42", "p42", "P4", "P2", "Pá2", "X42"]
            func matches(_ key: String?) -> [String] {
                let conditions = SCPQueryMatching.predicates(level: "STUDY", elements: [Self.element(tag, key)],
                                                            characterSet: "ISO_IR 192", environment: Environment())
                return ids.filter { conditions.predicate?.evaluate(with: [field: $0, "hasDICOM": true]) == true }
            }
            #expect(matches("P42") == ["P42"])
            #expect(matches("p42") == ["p42"])
            #expect(matches("P42X") == [])
            #expect(matches("Pa2") == [])
            #expect(matches("Pá2") == ["Pá2"])
            #expect(matches("P4*") == ["P42", "P42X42P42", "P4"])
            #expect(matches("P*2") == ["P42", "P42X42P42", "P2", "Pá2"])
            #expect(matches("P?2") == ["P42", "Pá2"])
            #expect(matches("*42") == ["P42", "P42X42P42", "p42", "X42"])
            #expect(matches("*X?2*") == ["P42X42P42", "X42"])
            #expect(matches("*") == ids)
            #expect(matches("") == ids)
            #expect(matches(nil) == ids)
        }
    }

    @Test func modalitiesMatchIndividualSeriesCodesAtBothLevels() {
        func matches(_ level: String, _ tag: DICOMTag, _ value: String?, _ row: [String: Any]) -> Bool {
            let conditions = SCPQueryMatching.predicates(level: level, elements: [Self.element(tag, value)],
                                                         characterSet: nil, environment: Environment())
            return conditions.predicate?.evaluate(with: row) == true
        }
        let mixed: [String: Any] = ["hasDICOM": true, "modality": "CT\\PT", "series": [["modality": "CT"], ["modality": "PT"]]]
        let oct: [String: Any] = ["hasDICOM": true, "modality": "OCT", "series": [["modality": "OCT"]]]
        for key in [DICOMTag.modalitiesInStudy, .modality] {
            #expect(matches("STUDY", key, "CT", mixed))
            #expect(matches("STUDY", key, "PT", mixed))
            #expect(!matches("STUDY", key, "CT", oct))
            #expect(matches("STUDY", key, "CT\\MR", mixed))
            #expect(!matches("STUDY", key, "CT\\MR", oct))
            #expect(matches("STUDY", key, "*", oct))
        }
        for code in ["CT", "PT"] {
            let row: [String: Any] = ["modality": code, "study": mixed]
            #expect(matches("SERIES", .modality, "CT", row) == (code == "CT"))
            #expect(matches("SERIES", .modality, "PT", row) == (code == "PT"))
            #expect(matches("SERIES", .modality, "CT\\MR", row) == (code == "CT"))
            #expect(matches("SERIES", .modality, nil, row))
        }
    }

    @Test func aStudyRequestKeepsOnlyStudiesWithDICOMFiles() {
        let environment = Environment()
        let none = SCPQueryMatching.predicates(level: "STUDY", elements: [Self.element(.patientName, nil)],
                                               characterSet: "ISO_IR 100", environment: environment)
        #expect(none.predicate?.predicateFormat == "hasDICOM == 1")
        let keyed = SCPQueryMatching.predicates(level: "STUDY", elements: [Self.element(.patientID, "AB*"),
                                                                            Self.element(.studyInstanceUID, "1.2.3")],
                                                characterSet: "ISO_IR 100", environment: environment)
        #expect(keyed.predicate?.predicateFormat == #"(patientID LIKE "AB*" AND studyInstanceUID == "1.2.3") AND hasDICOM == 1"#)
        let series = SCPQueryMatching.predicates(level: "SERIES", elements: [Self.element(.studyInstanceUID, "1.2.3")],
                                                 characterSet: nil, environment: environment)
        #expect(series.predicate?.predicateFormat == #"study.studyInstanceUID == "1.2.3" AND study.hasDICOM == 1"#)
    }

    @Test func dateRangesBoundTheFetch() {
        let environment = Environment()
        let range = SCPQueryMatching.predicates(level: "STUDY", elements: [Self.element(.studyDate, "100-200")],
                                                characterSet: nil, environment: environment)
        #expect(range.predicate?.predicateFormat.contains("date >= CAST(100") == true)
        #expect(range.predicate?.predicateFormat.contains("date < CAST(201") == true)
        #expect(range.predicate?.predicateFormat.hasSuffix("hasDICOM == 1") == true)
        let after = SCPQueryMatching.predicates(level: "STUDY", elements: [Self.element(.studyDate, "100-")],
                                                characterSet: nil, environment: environment)
        #expect(after.predicate?.predicateFormat.contains("date >= CAST(100") == true)
        #expect(after.predicate?.predicateFormat.contains("date <") == false)
        let day = SCPQueryMatching.predicates(level: "STUDY", elements: [Self.element(.studyDate, "100")],
                                              characterSet: nil, environment: environment)
        #expect(day.predicate?.predicateFormat.contains("date >= CAST(100") == true
                && day.predicate?.predicateFormat.contains("date < CAST(101") == true)
    }

    @Test func wallClockUsesTheOffsetOfEachRecordAndIncludesBothBounds() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let clock = SCPQueryMatching.timeFilter("0130-013000.25", timeZone: zone)
        // 01:30 occurs twice on this local day.
        for stamp in ["2026-11-01T05:30:00Z", "2026-11-01T06:30:00Z"] {
            let date = try #require(ISO8601DateFormatter().date(from: stamp))
            #expect(clock.evaluate(with: ["date": date]))
            #expect(clock.evaluate(with: ["date": date.addingTimeInterval(0.25)]))
            #expect(!clock.evaluate(with: ["date": date.addingTimeInterval(0.250001)]))
            #expect(!clock.evaluate(with: ["date": date.addingTimeInterval(-1)]))
        }
        #expect(!clock.evaluate(with: ["date": NSNull()]))
        let utc = TimeZone(secondsFromGMT: 0)!
        let before = ["date": Date(timeIntervalSinceReferenceDate: -1)]
        #expect(SCPQueryMatching.timeFilter("235959", timeZone: utc).evaluate(with: before))
        #expect(!SCPQueryMatching.timeFilter("23-01", timeZone: utc).evaluate(with: before))
        #expect(!SCPQueryMatching.timeFilter("240000-", timeZone: utc).evaluate(with: before))
    }

    @Test func imageRequestsMatchSeriesAndInstances() {
        let environment = Environment()
        let image = SCPQueryMatching.predicates(level: "IMAGE", elements: [Self.element(.studyInstanceUID, "1.2"),
                                                                            Self.element(.seriesInstanceUID, "1.2.3"),
                                                                            Self.element(.sopInstanceUID, "1.2.3.4\\1.2.3.5")],
                                                characterSet: nil, environment: environment)
        #expect(image.seriesLevel?.predicateFormat == #"study.studyInstanceUID == "1.2" AND seriesDICOMUID == "1.2.3""#)
        #expect(image.compressedSOPInstance?.predicateFormat == #"uid == "1.2.3.4" OR uid == "1.2.3.5""#)
        #expect(image.predicate?.predicateFormat == "compressedSopInstanceUID != nil AND series.study.hasDICOM == 1")
    }

    /// A list of instances longer than a UID attribute holds comes with the VR UN, without a text.
    @Test func instancesThatCannotBeReadMatchNoImage() {
        let environment = Environment()
        let unreadable = SCPIdentifierElement(tag: .sopInstanceUID, value: nil, length: 68_400, name: "SOPInstanceUID")
        let image = SCPQueryMatching.predicates(level: "IMAGE", elements: [unreadable, Self.element(.seriesInstanceUID, "1.2.3")],
                                                characterSet: nil, environment: environment)
        #expect(image.predicate?.evaluate(with: ["series": ["study": ["hasDICOM": 1]]]) == false)
        #expect(environment.logged == ["***** DICOM SCP - IMAGE LEVEL: unreadable SOPInstanceUID (68400 bytes): no image matches\r"])
        // Empty, it asks for every image of the series, as before.
        let empty = SCPIdentifierElement(tag: .sopInstanceUID, value: nil, length: 0, name: "SOPInstanceUID")
        let every = SCPQueryMatching.predicates(level: "IMAGE", elements: [empty, Self.element(.seriesInstanceUID, "1.2.3")],
                                                characterSet: nil, environment: environment)
        #expect(every.predicate?.evaluate(with: ["series": ["study": ["hasDICOM": 1]]]) == true && environment.logged.count == 1)
    }

    @Test func unknownKeysAndLevelsAreLogged() {
        let environment = Environment()
        _ = SCPQueryMatching.predicates(level: "STUDY", elements: [Self.element(DICOMTag(0x0009, 0x0010), "X", name: "Private")],
                                        characterSet: nil, environment: environment)
        #expect(environment.logged == ["***** DICOM SCP - STUDY LEVEL: unknown key: Private\r"])
        let none = SCPQueryMatching.predicates(level: "PATIENT", elements: [Self.element(.patientID, "1")],
                                               characterSet: nil, environment: environment)
        #expect(none.predicate == nil)
        #expect(environment.logged.last == "***** DICOM SCP supports ONLY STUDY, SERIES, IMAGE levels ! Current level: PATIENT\r")
    }
}
