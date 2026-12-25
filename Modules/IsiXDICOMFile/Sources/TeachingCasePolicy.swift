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

/// The allowlist for local teaching copies. One instance belongs to one
/// patient in one job, so references can precede the instances they name.
/// No UID mapping or temporal offset leaves this instance.
public final class TeachingCasePolicy {
    public enum Action: Equatable {
        case remove, keep, replace(String), refuse
    }

    private let caseID: String
    private let preserveAge: Bool
    private let preserveWeight: Bool
    private let dayOffset: Int
    private enum UIDRole {
        case study, series, instance, frame, acquisition, concatenation, dimension

        init?(tag: UInt32) {
            switch tag {
            case 0x0020000D: self = .study
            case 0x0020000E: self = .series
            case 0x00080018, 0x00081155, 0x00081167, 0x00200242: self = .instance
            case 0x00200052, 0x00200200, 0x00209312, 0x00209313: self = .frame
            case 0x00080017: self = .acquisition
            case 0x00209161: self = .concatenation
            case 0x00209164: self = .dimension
            default: return nil
            }
        }
    }
    private var remapped: [String: (role: UIDRole, value: String)] = [:]
    private var seriesStudy: [String: String] = [:]
    private var instanceSeries: [String: String] = [:]
    private var stacks: [String: String] = [:]
    private enum Insert {
        case uid(String), series(String), instance(String), stack(String)
    }
    private var inserts: [Insert]?

    /// A rejected file cannot reserve a UID or a parent for the next file.
    /// Record only new keys, without copying a study's entire map per image.
    public func withFileMappings<T>(_ write: () throws -> T) rethrows -> T {
        precondition(inserts == nil)
        inserts = []
        defer { inserts = nil }
        do {
            return try write()
        } catch {
            for entry in inserts ?? [] {
                switch entry {
                case .uid(let source): remapped[source] = nil
                case .series(let series): seriesStudy[series] = nil
                case .instance(let instance): instanceSeries[instance] = nil
                case .stack(let label): stacks[label] = nil
                }
            }
            throw error
        }
    }

    public init(caseID: String, preserveAge: Bool, preserveWeight: Bool) {
        self.caseID = caseID
        self.preserveAge = preserveAge
        self.preserveWeight = preserveWeight
        dayOffset = -Int.random(in: 731...7305)
    }

    public static func isDocument(modality: String?, sopClass: String) -> Bool {
        if let modality, ["DOC", "SR", "PR", "KO", "PDF"].contains(modality) { return true }
        let prefix = "1.2.840.10008.5.1.4.1.1."
        return ["88.", "11.", "104."].contains { sopClass.hasPrefix(prefix + $0) }
    }

    public static func isUID(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return text.utf8.count <= 64 && parts.count > 1 && parts.allSatisfy {
            !$0.isEmpty && ($0.count == 1 || $0.first != "0") && $0.utf8.allSatisfy { (48...57).contains($0) }
        }
    }

    private func uid(_ source: String, as role: UIDRole) -> String? {
        guard Self.isUID(source) else { return nil }
        if let existing = remapped[source] { return existing.role == role ? existing.value : nil }
        let number = withUnsafeBytes(of: UUID().uuid) {
            UInt128(bigEndian: $0.loadUnaligned(as: UInt128.self))
        }
        let new = "2.25.\(number)"
        inserts?.append(.uid(source))
        remapped[source] = (role, new)
        return new
    }

    /// Input dates are interpreted as calendar days without a time zone.
    private static let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    private func date(_ input: String?) -> Date? {
        guard let input, input.utf8.count == 8, input.utf8.allSatisfy({ (48...57).contains($0) }),
              let year = Int(input.prefix(4)), let month = Int(input.dropFirst(4).prefix(2)),
              let day = Int(input.suffix(2)), year > 0 else { return nil }
        let parts = DateComponents(year: year, month: month, day: day)
        guard parts.isValidDate(in: Self.calendar) else { return nil }
        return Self.calendar.date(from: parts)
    }

    private func shifted(_ source: Date) -> String? {
        guard let shifted = Self.calendar.date(byAdding: .day, value: dayOffset, to: source) else { return nil }
        let parts = Self.calendar.dateComponents([.year, .month, .day], from: shifted)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              year > 0, Self.calendar.component(.era, from: shifted) == 1 else { return nil }
        return String(format: "%04d%02d%02d", year, month, day)
    }

    /// Only retain actual time components. An unrestricted numeric suffix
    /// could preserve an identifier after an otherwise valid date.
    private static func validTime(_ time: Substring) -> Bool {
        var clock = time
        if let sign = clock.firstIndex(where: { $0 == "+" || $0 == "-" }) {
            let zone = clock[clock.index(after: sign)...]
            guard zone.utf8.count == 4, zone.utf8.allSatisfy({ (48...57).contains($0) }),
                  let offset = Int(zone), offset % 100 < 60,
                  offset <= (clock[sign] == "+" ? 1400 : 1200) else { return false }
            clock = clock[..<sign]
        }
        if let dot = clock.firstIndex(of: ".") {
            let fraction = clock[clock.index(after: dot)...]
            clock = clock[..<dot]
            guard clock.utf8.count == 6, (1...6).contains(fraction.utf8.count),
                  fraction.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
        }
        guard [0, 2, 4, 6].contains(clock.utf8.count),
              clock.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
        for limit in [23, 59, 60] {
            if clock.isEmpty { return true }
            guard let number = Int(clock.prefix(2)), number <= limit else { return false }
            clock = clock.dropFirst(2)
        }
        return true
    }

    /// A TM value: hours, minutes and seconds, without an offset.
    private static func isTimeOfDay(_ text: String) -> Bool {
        !text.isEmpty && !text.contains { "+-".contains($0) } && validTime(Substring(text))
    }

    private func age(birth: Date, study: Date) -> String? {
        guard !(study < birth) else { return nil }
        let parts = Self.calendar.dateComponents([.year, .month, .day], from: birth, to: study)
        guard let years = parts.year, let months = parts.month, let days = parts.day, years <= 130 else { return nil }
        if years >= 2 { return String(format: "%03dY", years) }
        if years + months > 0 { return String(format: "%03dM", years * 12 + months) }
        return String(format: "%03dD", days)
    }

    /// Discard any root descriptive text, including comments, even if it
    /// originally looked anonymous. Recreate required empty attributes.
    public func rootValues(study: String, series: String, instance: String,
                           studyDate: String?, studyTime: String?, birthDate: String?) -> [UInt32: String]? {
        guard !caseID.isEmpty, caseID.utf8.count <= 64,
              caseID.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                      (97...122).contains($0) || $0 == 45 || $0 == 95 }),
              Set([study, series, instance]).count == 3,
              seriesStudy[series].map({ $0 == study }) ?? true,
              instanceSeries[instance].map({ $0 == series }) ?? true,
              let studyUID = uid(study, as: .study), let seriesUID = uid(series, as: .series),
              let instanceUID = uid(instance, as: .instance) else { return nil }
        if seriesStudy[series] == nil {
            inserts?.append(.series(series))
            seriesStudy[series] = study
        }
        if instanceSeries[instance] == nil {
            inserts?.append(.instance(instance))
            instanceSeries[instance] = series
        }
        var values: [UInt32: String] = [
            0x00080018: instanceUID, 0x0020000D: studyUID, 0x0020000E: seriesUID,
            0x00100010: caseID, 0x00100020: caseID, 0x00100030: "", 0x00100040: "",
            0x00080020: "", 0x00080030: "", 0x00080050: "", 0x00080070: "", 0x00080090: "",
            0x00200010: "", 0x00201040: "", 0x00120062: "NO"
        ]
        if let day = date(studyDate), let newDay = shifted(day) {
            values[0x00080020] = newDay
            if let studyTime, Self.isTimeOfDay(studyTime) { values[0x00080030] = studyTime }
            if preserveAge, let birth = date(birthDate), let age = age(birth: birth, study: day),
               let newBirth = shifted(birth) {
                values[0x00100030] = newBirth
                values[0x00101010] = age
            }
        }
        return values
    }

    // Limit the tree to image geometry, dimensions, acquisition parameters,
    // pixel transforms and references. All items of every retained sequence
    // pass through the very same policy, including functional groups.
    private static let sequences: Set<UInt32> = [
        0x00081110, 0x00081115, 0x00081140, 0x0008114A, 0x00081199, 0x00081200, 0x00081250, 0x00082112,
        0x00089092, 0x00089124, 0x00186011, 0x00189112, 0x00189114, 0x00189117, 0x00189119, 0x00189125,
        0x00189126, 0x00189147, 0x00189226, 0x00189301, 0x00189304, 0x00189308, 0x00189312, 0x00189314,
        0x00189321, 0x00189325, 0x00189326, 0x00189329, 0x00209071, 0x00209111, 0x00209113, 0x00209116,
        0x00209221, 0x00209222, 0x0020930E, 0x0020930F, 0x00209310, 0x00209450, 0x00209529, 0x00283000,
        0x00283010, 0x00289110, 0x00289132, 0x00289145, 0x00289443, 0x00409096, 0x0048021A, 0x00540016,
        0x00540022, 0x52009229, 0x52009230
    ]

    /// Image Orientation (Patient) and the sequences that hold it. A copy that
    /// lost it would not tell left from right, so it is refused instead.
    public static func statesOrientation(_ tag: UInt32) -> Bool {
        [0x00200037, 0x00209116, 0x00540022].contains(tag)
    }

    private static let numericVRs: Set<String> = ["AT", "FL", "FD", "SS", "SL", "SV", "US", "UL", "UV", "xs"]

    // Narrow numeric attributes too. Other Study Numbers, Original Image
    // Identification and report identifiers can themselves be integers.
    private static func imageNumber(_ tag: UInt32) -> Bool {
        switch tag {
        case 0x00081160, 0x00180000...0x0018FFFF, 0x00200011...0x00200019,
             0x00200030...0x00200050, 0x00200100...0x00200110, 0x00201041,
             0x00209000...0x00209536, 0x00280002...0x00280034, 0x00280100...0x00280125,
             0x00281040...0x00281113, 0x00282112, 0x00283002, 0x00289001...0x00289520,
             0x0040072A...0x0040074A, 0x00409211...0x00409225, 0x00480001...0x00480303,
             0x00540010...0x00541330: return true
        default: return false
        }
    }

    private static let allowedCodes: [UInt32: Set<String>] = [
        0x00080060: ["CT", "MR", "CR", "DX", "MG", "US", "IVUS", "NM", "OT", "PT", "RF", "XA", "XC", "IO", "PX",
                     "OP", "OPT", "OCT", "SM", "VL", "GM", "ES", "RTIMAGE", "SC", "BMD", "XRF", "IVOCT", "DG"],
        0x00080064: ["DV", "DI", "DF", "WSD", "SD", "SI", "DRW", "SYN"],
        // The radiographic and the mammographic views.
        0x00185101: ["AP", "PA", "LL", "RL", "RLD", "LLD", "RLO", "LLO",
                     "CC", "MLO", "ML", "LM", "LMO", "FB", "SIO", "ISO", "XCC", "XCCL", "XCCM"],
        0x00185100: ["HFS", "HFP", "FFS", "FFP", "HFDR", "HFDL", "FFDR", "FFDL"],
        0x00200060: ["R", "L"], 0x00200062: ["R", "L", "U", "B"], 0x00209072: ["R", "L", "U", "B"],
        0x00209311: ["3D", "3D_TEMPORAL", "TILED_FULL", "TILED_SPARSE"],
        0x00280004: ["MONOCHROME1", "MONOCHROME2", "RGB", "YBR_FULL", "YBR_FULL_422",
                     "YBR_PARTIAL_422", "YBR_PARTIAL_420", "YBR_ICT", "YBR_RCT"],
        0x00280301: ["YES", "NO"], 0x00280302: ["YES", "NO"], 0x00282110: ["00", "01"],
        0x00281054: ["HU", "HU_MOD", "US", "OD", "MGML", "Z_EFF", "ED", "EDW"],
        0x00281056: ["LINEAR", "LINEAR_EXACT", "SIGMOID"],
        0x00541001: ["CNTS", "NONE", "CM2", "CM2ML", "PCNT", "CPS", "BQML", "MGMINML", "UMOLMINML", "MLMING", "MLG",
                     "1CM", "UMOLML", "PROPCNTS", "PROPCPS", "MLMINML", "MLML", "GML", "STDDEV"],
        0x00541006: ["BSA", "BW", "LBM", "LBMJAMES128", "LBMJANMA", "IBW"],
        0x00541102: ["NONE", "START", "ADMIN"],
        0x20500020: ["IDENTITY", "INVERSE"]
    ]

    /// Whether the object's SUV Type, `text`, is one the copy would lose. The
    /// unit goes with it: values in g/ml without a type are read as SUV by
    /// body weight, which the original does not say.
    public static func losesSUVType(_ text: String?) -> Bool {
        guard let text, !text.isEmpty else { return false }
        return allowedCodes[0x00541006]?.contains(text) != true
    }

    /// Each value names at most one direction of each axis of the patient, so
    /// a word made of the same letters is not taken for one.
    private static func isPatientOrientation(_ text: String) -> Bool {
        if text.isEmpty { return true }
        let axes: [Character: Int] = ["A": 0, "P": 0, "R": 1, "L": 1, "H": 2, "F": 2]
        let directions = text.components(separatedBy: "\\").map { $0.trimmingCharacters(in: .whitespaces) }
        return directions.count == 2 && directions.allSatisfy { direction in
            let named = direction.compactMap { axes[$0] }
            return named.count == direction.count && Set(named).count == named.count
        }
    }

    /// The volume, times, dose and half-life of a radiopharmaceutical. The
    /// image does not depend on them: a malformed one is left out, and with it
    /// the SUV, instead of refusing the copy.
    private static func describesInjection(_ tag: UInt32) -> Bool {
        (0x00181070...0x00181079).contains(tag)
    }

    /// One DS value.
    private static func decimal(_ text: String) -> Double? {
        let number = text.trimmingCharacters(in: .whitespaces)
        guard number.count <= 16, let value = Double(number), value.isFinite,
              number.utf8.allSatisfy({ (48...57).contains($0) || [43, 45, 46, 69, 101].contains($0) }) else { return nil }
        return value
    }

    public func action(tag: UInt32, vr: String, ascii: String?, root: Bool) -> Action {
        let group = tag >> 16
        if group & 1 == 1 || tag & 0xffff == 0 || tag == 0xFFFCFFFC { return .remove }
        if tag == 0x7FE00010 { return root ? .keep : .remove }
        if vr == "UN" || vr == "??" { return .refuse }
        if vr == "SQ" { return Self.sequences.contains(tag) ? .keep : .remove }
        if Self.sequences.contains(tag) { return .refuse }
        if tag == 0x00209056 {
            // Enhanced multiframe Stack ID is SH. Preserve grouping without
            // copying the text used to label the stack on the scanner.
            guard let ascii, !ascii.isEmpty else { return .refuse }
            if let newID = stacks[ascii] { return .replace(newID) }
            let newID = "S\(stacks.count + 1)"
            inserts?.append(.stack(ascii))
            stacks[ascii] = newID
            return .replace(newID)
        }
        if vr == "UI" {
            guard let ascii else { return .refuse }
            switch tag {
            case 0x00080016, 0x00081150:
                return Self.isUID(ascii) && ascii.hasPrefix("1.2.840.10008.") ? .keep : .refuse
            default:
                guard let role = UIDRole(tag: tag) else { return .remove }
                guard let newUID = uid(ascii, as: role) else { return .refuse }
                return .replace(newUID)
            }
        }
        if [0x00080020, 0x00080021, 0x00080022, 0x00080023].contains(tag), vr == "DA" {
            guard let day = date(ascii), let newDay = shifted(day) else { return .replace("") }
            return .replace(newDay)
        }
        // The times of a PET series and of its injection: the decay between
        // them is part of the SUV.
        if [0x00080031, 0x00080032, 0x00080033, 0x00181072].contains(tag), vr == "TM" {
            return ascii.map(Self.isTimeOfDay) == true ? .keep : .remove
        }
        // An offset that only one of the date-times states is read with this one.
        if tag == 0x00080201 {
            guard vr == "SH", let ascii, ascii.utf8.count == 5, "+-".contains(ascii.prefix(1)),
                  Self.validTime(Substring(ascii)) else { return .remove }
            return .keep
        }
        if tag == 0x00101030 {
            guard root, preserveWeight, vr == "DS", let ascii, let weight = Self.decimal(ascii),
                  weight > 0, weight < 1000 else { return .remove }
            return .keep
        }
        if [0x0008002A, 0x00181078, 0x00189074, 0x00189151].contains(tag), vr == "DT" {
            guard let ascii, let day = date(String(ascii.prefix(8))), let newDay = shifted(day) else { return .remove }
            let time = ascii.dropFirst(8)
            guard Self.validTime(time) else { return Self.describesInjection(tag) ? .remove : .refuse }
            return .replace(newDay + time)
        }
        if let allowed = Self.allowedCodes[tag] {
            if let ascii, allowed.contains(ascii) { return .keep }
            return tag == 0x00080060 || tag == 0x00280004 ? .refuse : .remove
        }
        // The phase of a cardiac acquisition, which the import tells the series
        // of one Series Instance UID apart by, without the text around it.
        if tag == 0x00180022 {
            let phase = DICOMImportRules.cardiacTime(scanOptions: Array((ascii ?? "").utf8))
            return vr == "CS" && phase >= 0 ? .replace("TP" + (phase < 10 ? "0" : "") + String(phase)) : .remove
        }
        if tag == 0x00200020 {
            guard vr == "CS", let ascii, Self.isPatientOrientation(ascii) else { return .remove }
            return .keep
        }
        if tag == 0x00200037 {
            guard vr == "DS", let ascii, ascii.isEmpty || ascii.components(separatedBy: "\\").count == 6 else { return .refuse }
        }
        if tag == 0x00080008 || tag == 0x00089007 {
            guard let ascii else { return .remove }
            let parts = ascii.components(separatedBy: "\\")
            guard parts.count >= 2, ["ORIGINAL", "DERIVED"].contains(parts[0]),
                  ["PRIMARY", "SECONDARY"].contains(parts[1]) else { return .remove }
            let safe = ["", "AXIAL", "LOCALIZER", "VOLUME", "MIXED", "NONE", "RESAMPLED", "M", "P", "R", "I"]
            return .replace(parts.enumerated().map { index, code in
                index < 2 || safe.contains(code) ? code : ""
            }.joined(separator: "\\"))
        }
        // Opaque display tables can hold arbitrary bytes. Omitting a required
        // transform changes the image, so exclude such objects from teaching.
        if [0x00281201, 0x00281202, 0x00281203, 0x00281204, 0x00281221, 0x00281222,
            0x00281223, 0x00281224, 0x00283006].contains(tag) { return .refuse }
        if tag == 0x7FE00001 || tag == 0x7FE00002 { return root ? .keep : .refuse }
        guard Self.imageNumber(tag) else { return .remove }
        if Self.numericVRs.contains(vr) { return .keep }
        if vr == "IS" || vr == "DS" {
            let malformed = Self.describesInjection(tag) ? Action.remove : .refuse
            guard let ascii else { return malformed }
            for value in ascii.components(separatedBy: "\\") {
                let number = value.trimmingCharacters(in: .whitespaces)
                if number.isEmpty { continue }
                if vr == "IS" {
                    guard number.count <= 12, Int32(number) != nil else { return malformed }
                } else if Self.decimal(number) == nil {
                    return malformed
                }
            }
            return .keep
        }
        return .remove
    }
}
