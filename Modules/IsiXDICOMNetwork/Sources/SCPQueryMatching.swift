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

/// The attributes the listener answers with besides those the query nodes use.
public extension DICOMTag {
    static let acquisitionDate = DICOMTag(0x0008, 0x0022)
    static let contentDate = DICOMTag(0x0008, 0x0023)
    static let acquisitionTime = DICOMTag(0x0008, 0x0032)
    static let contentTime = DICOMTag(0x0008, 0x0033)
    static let patientSex = DICOMTag(0x0010, 0x0040)
    static let numberOfStudyRelatedSeries = DICOMTag(0x0020, 0x1206)
    static let sliceLocation = DICOMTag(0x0020, 0x1041)
    static let numberOfFrames = DICOMTag(0x0028, 0x0008)
}

/// The level of a C-FIND, C-MOVE or C-GET the listener answers from its
/// database: the Query/Retrieve Level value exactly as it came. Any other
/// value finds nothing.
public enum SCPQueryLevel: String, Sendable {
    case study = "STUDY", series = "SERIES", image = "IMAGE"

    /// The entity of the database the level reads.
    public var entityName: String {
        switch self {
        case .study: return "Study"
        case .series: return "Series"
        case .image: return "Image"
        }
    }

    /// The level of a database object of entity `type` ("Study", "Series",
    /// "Image"), nil for any other.
    public init?(entityType: String?) {
        switch entityType {
        case "Study": self = .study
        case "Series": self = .series
        case "Image": self = .image
        default: return nil
        }
    }
}

/// One attribute of a request identifier as the listener reads it: its tag,
/// its value as DCMTK holds it (all values, nil when DCMTK gives none), its
/// length and its name in DCMTK's dictionary, which the log uses.
public struct SCPIdentifierElement: Sendable {
    public let tag: DICOMTag
    public let value: [UInt8]?
    public let length: Int
    public let name: String

    public init(tag: DICOMTag, value: [UInt8]?, length: Int, name: String) {
        self.tag = tag
        self.value = value
        self.length = length
        self.name = name
    }
}

/// What the listener checks of a request before it reads the database.
public enum SCPRequestCheck {

    public enum Service: Sendable { case find, retrieve }

    public enum Outcome: Int, Sendable {
        case accepted = 0
        /// Only the Study Root model is answered.
        case sopClassNotSupported
        /// The identifier has no Query/Retrieve Level.
        case missingLevel
        /// Its Query/Retrieve Level is none of PATIENT, STUDY, SERIES and IMAGE.
        case unknownLevel
    }

    /// The outcome for a request of `service` in the model `sopClass` whose
    /// identifier holds `elements`. The level is compared without case and by
    /// its start, as DCMTK's index database did ("study" and "STUDYX" pass this
    /// check; the database then answers only "STUDY", "SERIES" and "IMAGE").
    public static func check(service: Service, sopClass: String, elements: [SCPIdentifierElement]) -> Outcome {
        switch service {
        case .find:
            guard sopClass == QueryRetrieveService.findStudyRoot.rawValue else { return .sopClassNotSupported }
        case .retrieve:
            guard sopClass == QueryRetrieveService.moveStudyRoot.rawValue
                    || sopClass == QueryRetrieveService.getStudyRoot.rawValue else { return .sopClassNotSupported }
        }
        guard let level = elements.first(where: { $0.tag == .queryRetrieveLevel }) else { return .missingLevel }
        // Of the value, what fits the 50-byte buffer the index database read it in.
        let bytes = (level.value ?? []).prefix(min(level.length, 49)).prefix { $0 != 0 }
        guard !bytes.isEmpty else { return .unknownLevel }
        let upper = bytes.map { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") ? $0 - 32 : $0 }
        for name in ["PATIENT", "STUDY", "SERIES", "IMAGE"] where upper.starts(with: Array(name.utf8)) {
            return .accepted
        }
        return .unknownLevel
    }
}

/// What the application supplies to the listener's matching: the DICOM
/// character sets and dates, which DCM.framework reads, and the browser's
/// patient name search.
public protocol SCPMatchingEnvironment {
    /// A date as the application reads it.
    associatedtype CalendarValue

    /// `bytes` read in the Specific Character Set `characterSet`, with all its
    /// terms, as the text of a file is; nil when they cannot be. The set is
    /// nil for a value that has none.
    func string(_ bytes: [UInt8], characterSet: String?) -> String?
    /// The browser's condition for the patient name `name`; nil when there is
    /// no browser.
    func patientNamePredicate(_ name: String?) -> NSPredicate?
    /// The condition that an image's compressed SOP Instance UID is `uid`.
    func sopInstanceUIDPredicate(_ uid: String) -> NSPredicate
    /// +[DCMCalendarDate dicomDate:].
    func date(_ string: String?) -> CalendarValue?
    func isQuery(_ value: CalendarValue) -> Bool
    func queryString(_ value: CalendarValue) -> String?
    /// The start of the given day and of the next day, as reference-date intervals.
    func startOfDay(_ value: CalendarValue?) -> TimeInterval
    func endOfDay(_ value: CalendarValue?) -> TimeInterval
    /// Writes a line of the listener's diagnostics.
    func log(_ message: String)
}

/// The conditions a request identifier sets on the database: one on the
/// level's entity, one on the series when an IMAGE request names its study or
/// series (the images are then those of the matching series), and conditions
/// evaluated in memory before counting or limiting matches.
public struct SCPFetchPredicates {
    public var predicate: NSPredicate?
    public var seriesLevel: NSPredicate?
    public var compressedSOPInstance: NSPredicate?
    var timeOfDay: NSPredicate?
}

/// How the listener turns a request identifier into conditions on its database.
public enum SCPQueryMatching {

    /// The character set a request's values are read in: its Specific
    /// Character Set (raw value `value`) with every term, since a value goes
    /// from one to another at an escape sequence, ISO_IR 100 when it has none.
    /// nil when the value is not UTF-8.
    public static func characterSet(ofSpecificCharacterSet value: [UInt8]?) -> String? {
        guard let value else { return "ISO_IR 100" }
        return NSString(bytes: value, length: value.count, encoding: String.Encoding.utf8.rawValue) as String?
    }

    /// LIKE preserves every '*' and '?' and matches the whole value. Descriptive
    /// text retains the listener's folding of case and accents. Identifiers and
    /// codes distinguish them, including the literal parts of a pattern.
    public static func wildcardPredicate(_ text: String?, field: String, any: Bool = false,
                                         caseSensitive: Bool = false) -> NSPredicate {
        guard let text, !text.allSatisfy({ $0 == "*" }) else { return NSPredicate(value: true) }
        let comparison = text.contains("*") || text.contains("?") ? "LIKE" : "=="
        let options = caseSensitive ? "" : "[cd]"
        return predicate("\(any ? "ANY " : "")%K \(comparison)\(options) %@", field, text)
    }

    /// The conditions of a request whose Query/Retrieve Level value is
    /// `level`, its attributes `elements` in the identifier's order, read in
    /// `characterSet`.
    public static func predicates<Environment: SCPMatchingEnvironment>(
        level: String?, elements: [SCPIdentifierElement], characterSet: String?,
        environment: Environment) -> SCPFetchPredicates {
        let queryLevel = level.flatMap(SCPQueryLevel.init(rawValue:))
        var result = SCPFetchPredicates()
        var compound: NSPredicate?

        func text(_ element: SCPIdentifierElement, _ set: String?) -> String? {
            element.value.flatMap { environment.string($0, characterSet: set) }
        }
        func identifier(_ element: SCPIdentifierElement, field: String) -> NSPredicate {
            guard let value = text(element, characterSet) else { return NSPredicate(value: false) }
            return wildcardPredicate(value, field: field, caseSensitive: true)
        }
        func modalities(_ element: SCPIdentifierElement, study: Bool) -> NSPredicate {
            let codes = text(element, nil)?.split(separator: "\\").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
            if codes.contains(where: { $0.contains("*") || $0.contains("?") }) {
                return NSCompoundPredicate(orPredicateWithSubpredicates: codes.map {
                    wildcardPredicate($0, field: study ? "series.modality" : "modality", any: study, caseSensitive: true)
                })
            }
            return predicate(study ? "ANY series.modality IN %@" : "modality IN %@", codes)
        }
        func unknown(_ element: SCPIdentifierElement, _ name: String) {
            if element.length > 0 { environment.log("***** DICOM SCP - \(name) LEVEL: unknown key: \(element.name)\r") }
        }

        for element in elements {
            let tag = element.tag
            if tag == .specificCharacterSet || tag == .queryRetrieveLevel || tag == .numberOfStudyRelatedInstances { continue }
            var condition: NSPredicate?
            let present = element.length > 0 && element.value != nil
            switch queryLevel {
            case .study:
                switch tag {
                case .patientName:
                    if present {
                        condition = environment.patientNamePredicate(text(element, characterSet))
                        // "*" alone narrows nothing: universal matching, as an empty value.
                        if let compoundCondition = condition as? NSCompoundPredicate, compoundCondition.subpredicates.isEmpty { condition = nil }
                    }
                case .patientID: if present { condition = identifier(element, field: "patientID") }
                case .accessionNumber: if present { condition = identifier(element, field: "accessionNumber") }
                case .studyInstanceUID:
                    if present {
                        let uids = text(element, nil)?.split(separator: "\\").map(String.init) ?? []
                        condition = uids.count == 1 ? predicate("studyInstanceUID == %@", uids[0])
                                                    : predicate("studyInstanceUID IN %@", uids)
                    }
                case .studyID: if present { condition = predicate("id == %@", text(element, nil)) }
                case .studyDescription: if present { condition = wildcardPredicate(text(element, characterSet), field: "studyName") }
                case .interpretationStatusID: if present { condition = predicate("stateText == %@", text(element, nil)) }
                case .imageComments, .studyComments:
                    if present {
                        let comment = text(element, characterSet)
                        condition = NSCompoundPredicate(orPredicateWithSubpredicates: [
                            wildcardPredicate(comment, field: "comment"),
                            wildcardPredicate(comment, field: "series.comment", any: true)])
                    }
                case .institutionName: if present { condition = wildcardPredicate(text(element, characterSet), field: "institutionName") }
                case .referringPhysicianName: if present { condition = wildcardPredicate(text(element, characterSet), field: "referringPhysician") }
                case .performingPhysicianName: if present { condition = wildcardPredicate(text(element, characterSet), field: "performingPhysician") }
                case .modalitiesInStudy, .modality: if present { condition = modalities(element, study: true) }
                case .patientBirthDate:
                    let value = present ? environment.date(text(element, nil)) : nil
                    condition = datePredicate(value, field: "dateOfBirth", environment)
                case .studyDate: if present { condition = datePredicate(environment.date(text(element, nil)), field: "date", environment) }
                case .studyTime: if present { result.timeOfDay = timeFilter(text(element, nil)) }
                default: unknown(element, "STUDY")
                }
            case .series:
                switch tag {
                case .studyInstanceUID: if present { condition = predicate("study.studyInstanceUID == %@", text(element, nil)) }
                case .seriesInstanceUID:
                    if present {
                        let uids = text(element, nil)?.components(separatedBy: "\\") ?? []
                        condition = NSCompoundPredicate(orPredicateWithSubpredicates: uids.map { predicate("seriesDICOMUID == %@", $0) })
                    }
                case .seriesDescription: if present { condition = wildcardPredicate(text(element, characterSet), field: "name") }
                case .seriesNumber: if present { condition = predicate("id == %@", text(element, characterSet)) }
                case .modality: if present { condition = modalities(element, study: false) }
                case .seriesDate: if present { condition = datePredicate(environment.date(text(element, nil)), field: "date", environment) }
                case .seriesTime: if present { result.timeOfDay = timeFilter(text(element, nil)) }
                default: unknown(element, "SERIES")
                }
            case .image:
                switch tag {
                case .studyInstanceUID:
                    if present {
                        let study = predicate("study.studyInstanceUID == %@", text(element, nil))
                        result.seriesLevel = result.seriesLevel.map { NSCompoundPredicate(andPredicateWithSubpredicates: [study, $0]) } ?? study
                    }
                case .seriesInstanceUID:
                    if present {
                        let series = predicate("seriesDICOMUID == %@", text(element, nil))
                        result.seriesLevel = result.seriesLevel.map { NSCompoundPredicate(andPredicateWithSubpredicates: [$0, series]) } ?? series
                    }
                case .sopInstanceUID:
                    if present {
                        let uids = text(element, nil)?.components(separatedBy: "\\") ?? []
                        condition = NSPredicate(format: "compressedSopInstanceUID != NIL")
                        result.compressedSOPInstance = NSCompoundPredicate(orPredicateWithSubpredicates: uids.map(environment.sopInstanceUIDPredicate))
                    } else if element.length > 0 {
                        // A list too long for the VR UI comes as UN, without a
                        // text: the request named images, not the whole series.
                        environment.log("***** DICOM SCP - IMAGE LEVEL: unreadable \(element.name) (\(element.length) bytes): no image matches\r")
                        condition = NSPredicate(value: false)
                    }
                case .instanceNumber:
                    if present { condition = NSPredicate(format: "instanceNumber == %d", intValue(text(element, nil))) }
                case .numberOfFrames:
                    if present { condition = NSPredicate(format: "numberOfFrames == %d", intValue(text(element, nil))) }
                default: unknown(element, "IMAGE")
                }
            case nil:
                environment.log("***** DICOM SCP supports ONLY STUDY, SERIES, IMAGE levels ! Current level: \(level ?? "(null)")\r")
            }
            if let condition {
                compound = compound.map { NSCompoundPredicate(andPredicateWithSubpredicates: [$0, condition]) } ?? condition
            }
        }

        // Only studies with DICOM files: with no other condition, this one alone.
        let hasDICOM: NSPredicate?
        switch queryLevel {
        case .study: hasDICOM = NSPredicate(format: "hasDICOM == %d", Int32(1))
        case .series: hasDICOM = NSPredicate(format: "study.hasDICOM == %d", Int32(1))
        case .image: hasDICOM = NSPredicate(format: "series.study.hasDICOM == %d", Int32(1))
        case nil: hasDICOM = nil
        }
        if let hasDICOM {
            compound = compound.map { NSCompoundPredicate(andPredicateWithSubpredicates: [$0, hasDICOM]) } ?? hasDICOM
        }

        result.predicate = compound
        return result
    }

    /// DA restricts the fetch to whole local days. The upper bound is the
    /// start of the next calendar day, including on daylight saving transitions.
    private static func datePredicate<Environment: SCPMatchingEnvironment>(
        _ value: Environment.CalendarValue?, field: String, _ environment: Environment) -> NSPredicate? {
        guard let value else { return nil }
        var lower: Environment.CalendarValue? = value, upper: Environment.CalendarValue? = value
        if environment.isQuery(value) {
            guard let bounds = environment.queryString(value)?.components(separatedBy: "-"), bounds.count == 2 else { return nil }
            lower = bounds[0].isEmpty ? nil : environment.date(bounds[0])
            upper = bounds[1].isEmpty ? nil : environment.date(bounds[1])
        }
        var days: [NSPredicate] = []
        if let lower {
            days.append(NSPredicate(format: "%K >= CAST(%lf, \"NSDate\")", field, environment.startOfDay(lower)))
        }
        if let upper {
            days.append(NSPredicate(format: "%K < CAST(%lf, \"NSDate\")", field, environment.endOfDay(upper)))
        }
        return days.count == 2 ? NSCompoundPredicate(andPredicateWithSubpredicates: days) : days.first
    }

    /// Without combined date/time negotiation, the inclusive TM interval
    /// applies on each matching day. Both entities store the instant in "date".
    static func timeFilter(_ text: String?, timeZone: TimeZone = NSTimeZone.default) -> NSPredicate {
        func microseconds(_ bound: String) -> Int? {
            let parts = bound.components(separatedBy: ".")
            guard parts.count <= 2, let clock = DICOMDateTime.time(parts[0]) else { return nil }
            let seconds = (clock.hour * 60 + clock.minute) * 60 + clock.second
            var fraction = 0
            if parts.count == 2 {
                guard (1...6).contains(parts[1].count), parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
                      let digits = Int(parts[1].padding(toLength: 6, withPad: "0", startingAt: 0)) else { return nil }
                fraction = digits
            }
            return seconds * 1_000_000 + fraction
        }
        let bounds = text?.trimmingCharacters(in: .whitespaces).components(separatedBy: "-") ?? []
        let lower: Int?, upper: Int?
        switch bounds.count {
        case 1:
            lower = microseconds(bounds[0])
            upper = lower
        case 2:
            lower = bounds[0].isEmpty ? 0 : microseconds(bounds[0])
            upper = bounds[1].isEmpty ? 86_400_000_000 - 1 : microseconds(bounds[1])
        default: return NSPredicate(value: false)
        }
        guard let lower, let upper, lower <= upper else { return NSPredicate(value: false) }
        let timestamp = NSExpression(forKeyPath: "date")
        return NSPredicate { record, _ in
            guard let date = timestamp.expressionValue(with: record, context: nil) as? Date else { return false }
            // Use the offset at this instant. Elapsed time since local midnight
            // can differ from wall time when the clock skips or repeats an hour.
            let local = date.timeIntervalSinceReferenceDate + Double(timeZone.secondsFromGMT(for: date))
            let seconds = local - floor(local / 86_400) * 86_400
            return (lower...upper).contains(Int((seconds * 1_000_000).rounded()))
        }
    }

    /// -[NSString intValue] of a value, 0 for none.
    private static func intValue(_ text: String?) -> Int32 {
        text.map { ($0 as NSString).intValue } ?? 0
    }

    /// A predicate whose %@ arguments may be nil, as Objective-C passed them: a
    /// nil argument is the constant nil (NSNull in an argument array would be
    /// another constant).
    static func predicate(_ format: String, _ arguments: Any?...) -> NSPredicate {
        var text = "", values: [Any] = [], index = 0
        var scanner = format.makeIterator()
        while let character = scanner.next() {
            guard character == "%" else { text.append(character); continue }
            guard let specifier = scanner.next() else { text.append(character); break }
            if specifier == "@" || specifier == "K", index < arguments.count {
                if let value = arguments[index] { text += "%" + String(specifier); values.append(value) } else { text += "nil" }
                index += 1
            } else {
                text += "%" + String(specifier)
            }
        }
        return NSPredicate(format: text, argumentArray: values)
    }
}
