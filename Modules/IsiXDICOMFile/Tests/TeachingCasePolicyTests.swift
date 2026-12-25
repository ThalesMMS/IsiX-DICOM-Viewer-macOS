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
import IsiXDICOMFile
import IsiXImaging
import Testing

/// What the copy of a teaching case keeps of each element.
struct TeachingCasePolicyTests {
    let policy = TeachingCasePolicy(caseID: "Case-1", preserveAge: false, preserveWeight: false)

    func action(_ tag: UInt32, _ vr: String, _ text: String?, root: Bool = true) -> TeachingCasePolicy.Action {
        policy.action(tag: tag, vr: vr, ascii: text, root: root)
    }

    // MARK: - geometry

    @Test func theDetectorOfNuclearMedicineKeepsItsGeometryAndLosesItsTexts() {
        #expect(action(0x00540022, "SQ", nil) == .keep)
        #expect(action(0x00200032, "DS", "-150\\-100\\50", root: false) == .keep)
        #expect(action(0x00200037, "DS", "1\\0\\0\\0\\1\\0", root: false) == .keep)
        #expect(action(0x00181180, "SH", "SECRET", root: false) == .remove)
        #expect(action(0x00540220, "SQ", nil, root: false) == .remove)
        #expect(action(0x00111011, "LO", "SECRET", root: false) == .remove)
    }

    @Test(arguments: [("LO", "1\\0\\0\\0\\1\\0"), ("UN", nil), ("DS", "1\\0\\0"), ("DS", nil), ("DS", "1\\0\\0\\0\\1\\x")])
    func anOrientationThatCannotBeKeptRefusesTheImage(vr: String, text: String?) {
        #expect(action(0x00200037, vr, text) == .refuse)
        #expect(TeachingCasePolicy.statesOrientation(0x00200037))
    }

    @Test func anEmptyOrientationStatesNothingAndStaysEmpty() {
        #expect(action(0x00200037, "DS", "") == .keep)
        #expect(action(0x00540022, "UN", nil) == .refuse)
        #expect(TeachingCasePolicy.statesOrientation(0x00540022))
    }

    @Test(arguments: ["MLO", "CC", "AP", "LLD"]) func aStandardViewIsKept(view: String) {
        #expect(action(0x00185101, "CS", view) == .keep)
    }

    @Test(arguments: ["SECRET", "mlo", "MLO SECRET", "", nil]) func anyOtherViewIsRemoved(view: String?) {
        #expect(action(0x00185101, "CS", view) == .remove)
    }

    @Test(arguments: ["A\\F", "P\\FR", "HLA\\F", "\\F", ""]) func thePatientDirectionsAreKept(directions: String) {
        #expect(action(0x00200020, "CS", directions) == .keep)
    }

    /// RALPH and ALF have only letters of directions, and opposite or repeated ones.
    @Test(arguments: ["RALPH\\ALF", "A", "A\\F\\H", "AA\\F", "a\\f", "A\\X", nil])
    func anyOtherTextInThePatientOrientationIsRemoved(directions: String?) {
        #expect(action(0x00200020, "CS", directions) == .remove)
    }

    /// The import reads the same phase from the copy, and no other text of the field goes in it.
    @Test(arguments: [("TP40", "TP40"), ("TP00", "TP00"), ("TP3x", "TP03"), ("TP10\\SECRET", "TP10"), ("TP123456", "TP12"),
                      ("SECRET", nil), ("HELICAL MODE", nil), ("TPx1", nil), ("TP1", nil), ("", nil), (nil, nil)])
    func onlyThePhaseOfTheScanOptionsIsKept(text: String?, kept: String?) {
        #expect(action(0x00180022, "CS", text) == kept.map { .replace($0) } ?? .remove)
        #expect(action(0x00180022, "LO", text) == .remove)
        if let text, let kept {
            #expect(DICOMImportRules.cardiacTime(scanOptions: Array(text.utf8)) == DICOMImportRules.cardiacTime(scanOptions: Array(kept.utf8)))
        }
    }

    // MARK: - PET

    @Test func theTermsOfThePETAreKeptAndAnyOtherTextIsRemoved() {
        for (tag, terms) in [(0x00541001, ["BQML", "CNTS", "GML"]), (0x00541006, ["BW", "LBM"]), (0x00541102, ["START", "ADMIN", "NONE"])] as [(UInt32, [String])] {
            for term in terms { #expect(action(tag, "CS", term) == .keep) }
            #expect(action(tag, "CS", "SECRET") == .remove)
        }
        #expect(TeachingCasePolicy.losesSUVType("SECRET"))
        #expect(!TeachingCasePolicy.losesSUVType("BW") && !TeachingCasePolicy.losesSUVType("") && !TeachingCasePolicy.losesSUVType(nil))
    }

    @Test func theRadiopharmaceuticalLosesItsNamesAndCodes() {
        #expect(action(0x00540016, "SQ", nil) == .keep)
        #expect(action(0x00180031, "LO", "SECRET", root: false) == .remove)
        #expect(action(0x00540300, "SQ", nil, root: false) == .remove)
        #expect(action(0x00540304, "SQ", nil, root: false) == .remove)
        #expect(action(0x00083012, "UI", "1.2.3", root: false) == .remove)
    }

    /// The image is still good for teaching without them.
    @Test func aMalformedInjectionIsLeftOutAndDoesNotRefuseTheImage() {
        for text in ["3.700000000000000E+08", "SECRET", nil] as [String?] {
            #expect(action(0x00181074, "DS", text, root: false) == .remove)
            #expect(action(0x00180050, "DS", text, root: false) == .refuse)
        }
        #expect(action(0x00181078, "DT", "20240301123456789012345678", root: false) == .remove)
        #expect(action(0x0008002A, "DT", "20240301123456789012345678") == .refuse)
    }

    @Test(arguments: [("142500", true), ("1425", true), ("142500.123456", true), ("142500+0100", false), ("256000", false),
                      ("12345678", false), ("SECRET", false), ("", false)])
    func onlyATimeOfDayIsKept(text: String, valid: Bool) {
        for tag in [0x00080031, 0x00080032, 0x00080033, 0x00181072] as [UInt32] {
            #expect(action(tag, "TM", text) == (valid ? .keep : .remove))
        }
    }

    @Test(arguments: [("+0530", true), ("-0300", true), ("0530", false), ("+1500", false), ("+05:30", false), ("SECRET", false)])
    func onlyAnOffsetIsKept(text: String, valid: Bool) {
        #expect(action(0x00080201, "SH", text) == (valid ? .keep : .remove))
    }

    @Test func theWeightIsKeptOnlyOnRequest() {
        let keeping = TeachingCasePolicy(caseID: "Case-1", preserveAge: false, preserveWeight: true)
        #expect(action(0x00101030, "DS", "70.5") == .remove)
        #expect(keeping.action(tag: 0x00101030, vr: "DS", ascii: "70.5", root: true) == .keep)
        for text in ["123456", "0", "SECRET", "0x1F", ""] {
            #expect(keeping.action(tag: 0x00101030, vr: "DS", ascii: text, root: true) == .remove)
        }
        #expect(keeping.action(tag: 0x00101030, vr: "DS", ascii: "70.5", root: false) == .remove)
    }

    /// Whichever time the preference puts first, and whether the injection has
    /// a date or only a time of day.
    @Test(arguments: 0...3, [true, false]) func theSUVOfTheCopyIsThatOfTheOriginal(field: Int, dated: Bool) throws {
        let original = PETObject.inBecquerels(dated: dated)
        let copy = original.copied(by: TeachingCasePolicy(caseID: "Case-1", preserveAge: false, preserveWeight: true))
        let expected = try #require(try original.scale(timeField: field))
        #expect(try copy.scale(timeField: field) == expected)
        #expect(original.root[0x00080021] != copy.root[0x00080021])
        #expect(original.statesSUV && copy.statesSUV)

        // Without the weight only the weight is missing: the sheet opens, and takes it.
        let light = original.copied(by: policy)
        #expect(light.root[0x00101030] == nil && light.statesSUV)
        #expect(try light.scale(timeField: field, typedWeight: 70.5) == expected)
    }

    @Test func aCopyWithoutItsScaleOrItsTimesHasNoSUV() {
        var counts = PETObject.inBecquerels(dated: true)
        counts.root[0x00541001]?.text = "CNTS"
        counts.root[0x70531000] = .init("DS", "0.000523")
        #expect(counts.statesSUV && !counts.copied(by: policy).statesSUV)

        var untimed = PETObject.inBecquerels(dated: true)
        untimed.root[0x0008002A] = nil
        untimed.root[0x00080032]?.text = "14:30:00"
        #expect(untimed.statesSUV && !untimed.copied(by: policy).statesSUV)
        untimed.root[0x00541102]?.text = "ADMIN"
        #expect(untimed.copied(by: policy).statesSUV)
    }

    /// The viewer reads the number a malformed dose starts with, and shows an SUV.
    @Test func aCopyWithoutItsMalformedDoseLosesTheSUV() throws {
        var object = PETObject.inBecquerels(dated: true)
        object.administration[0x00181074]?.text = "3.7.00000000"
        #expect(try object.scale(timeField: 0) != nil && object.statesSUV)
        let copy = object.copied(by: policy)
        #expect(copy.administration[0x00181074] == nil && !copy.statesSUV)
        object.administration[0x00181074]?.text = "SECRET"
        #expect(try object.scale(timeField: 0) == nil && !object.statesSUV)
    }

    @Test func anObjectWithoutSUVLosesNone() {
        var object = PETObject.inBecquerels(dated: true)
        object.administration[0x00181074] = nil
        #expect(!object.statesSUV)
        object = .inBecquerels(dated: true)
        object.root[0x00541006]?.text = "LBM"
        #expect(!object.statesSUV)
        #expect(!TeachingCasePolicy.hasSUV({ PETObject.inBecquerels(dated: true).root[$0]?.text }, administrations: { _ in ["1", "1"] }))
        #expect(!TeachingCasePolicy.hasSUV({ _ in nil }, administrations: { _ in [] }))
    }
}

/// A PET object with one administration, filtered as the writer filters a file
/// and read by the viewer's own reader.
private struct PETObject {
    struct Element: Equatable {
        let vr: String
        var text: String
        init(_ vr: String, _ text: String) { (self.vr, self.text) = (vr, text) }
    }
    var root: [UInt32: Element]
    var administration: [UInt32: Element]

    /// Injected before midnight, with a different time in each attribute.
    static func inBecquerels(dated: Bool) -> PETObject {
        var administration: [UInt32: Element] = [
            0x00181072: .init("TM", "233000"), 0x00181074: .init("DS", "370000000"), 0x00181075: .init("DS", "6586.2")
        ]
        if dated { administration[0x00181078] = .init("DT", "20240229233000+0000") }
        return PETObject(root: [
            0x00080020: .init("DA", "20240301"), 0x00080030: .init("TM", "001000"),
            0x00080021: .init("DA", "20240301"), 0x00080031: .init("TM", "001500"),
            0x00080022: .init("DA", "20240301"), 0x00080032: .init("TM", "003000"),
            0x00080023: .init("DA", "20240301"), 0x00080033: .init("TM", "002000"),
            0x0008002A: .init("DT", "20240301003000.5+0000"), 0x00080201: .init("SH", "+0000"),
            0x00101030: .init("DS", "70.5"), 0x00280004: .init("CS", "MONOCHROME2"),
            0x00541001: .init("CS", "BQML"), 0x00541006: .init("CS", "BW"), 0x00541102: .init("CS", "START")
        ], administration: administration)
    }

    func copied(by policy: TeachingCasePolicy) -> PETObject {
        func filtered(_ elements: [UInt32: Element], root: Bool) -> [UInt32: Element] {
            var kept: [UInt32: Element] = [:]
            for (tag, element) in elements {
                switch policy.action(tag: tag, vr: element.vr, ascii: element.text, root: root) {
                case .keep: kept[tag] = element
                case .replace(let text): kept[tag] = Element(element.vr, text)
                case .remove, .refuse: break
                }
            }
            return kept
        }
        var copy = PETObject(root: filtered(root, root: true), administration: filtered(administration, root: false))
        let values = policy.rootValues(study: "1.2.3", series: "1.2.4", instance: "1.2.5", studyDate: root[0x00080020]?.text,
                                       studyTime: root[0x00080030]?.text, birthDate: nil) ?? [:]
        copy.root[0x00080020] = Element("DA", values[0x00080020] ?? "")
        copy.root[0x00080030] = Element("TM", values[0x00080030] ?? "")
        return copy
    }

    var statesSUV: Bool {
        TeachingCasePolicy.hasSUV({ root[$0]?.text }, administrations: { [administration[$0]?.text ?? ""] })
    }

    /// What the pixels are multiplied by to be SUV, nil when there is no dose for it.
    func scale(timeField: Int, typedWeight: Float? = nil) throws -> Double? {
        var context = ImageAttributeReadingContext()
        context.suvAcquisitionTimeField = timeField
        var reader = ImageAttributeReader(attributes: ImageAttributes(), context: context)
        try reader.readSUVParameters(from: Item(root, items: [Item(administration)]))
        let read = reader.attributes.suv
        let date = { (text: String) in DICOMCalendarDate.dicomDateTime(text) as Date? }
        guard let reference = SUVDecayReference.references(for: [read], parse: date)[0] else { return nil }
        let injection = read.injection(for: reference, parse: date) ?? read.radiopharmaceuticalStartDateTime.flatMap(date)
        let dose = SUVComputation.correctedDose(decayCorrection: read.decayCorrection, dose: read.radionuclideTotalDose, halflife: read.halflife,
                                                injection: injection, acquisition: reference.date).dose
        guard dose > 0 else { return nil }
        return PETSUVConversion.factor(units: read.units, philipsFactor: 0, patientsWeight: typedWeight ?? read.patientsWeight,
                                       radionuclideTotalDoseCorrected: dose, decayFactor: 1)
    }

    private final class Item: NSObject, DICOMAttributeSource {
        static let names: [String: UInt32] = [
            "PatientsWeight": 0x00101030, "Units": 0x00541001, "DecayCorrection": 0x00541102,
            "StudyDate": 0x00080020, "StudyTime": 0x00080030, "SeriesDate": 0x00080021, "SeriesTime": 0x00080031,
            "AcquisitionDate": 0x00080022, "AcquisitionTime": 0x00080032, "ContentDate": 0x00080023, "ContentTime": 0x00080033,
            "RadiopharmaceuticalStartTime": 0x00181072, "RadionuclideTotalDose": 0x00181074, "RadionuclideHalfLife": 0x00181075
        ]
        let elements: [UInt32: Element], items: [Item]
        init(_ elements: [UInt32: Element], items: [Item] = []) { (self.elements, self.items) = (elements, items) }

        private func value(_ tag: UInt32?) -> Any? {
            guard let element = tag.flatMap({ elements[$0] }), !element.text.isEmpty else { return nil }
            switch element.vr {
            case "DA": return DICOMCalendarDate.dicomDate(element.text)
            case "TM": return DICOMCalendarDate.dicomTime(element.text)
            case "DT": return DICOMCalendarDate.dicomDateTime(element.text)
            default: return element.text
            }
        }
        func attributeValue(withName name: String) -> Any? { value(Self.names[name]) }
        func attributeArray(withName name: String) -> [Any]? { value(Self.names[name]).map { [$0] } }
        func attributeValue(forKey key: String) -> Any? { value(UInt32(key.replacing(",", with: ""), radix: 16)) }
        func attributeArray(forKey key: String) -> [Any]? { attributeValue(forKey: key).map { [$0] } }
        func sequenceItems(withName name: String) -> Any? {
            name == "RadiopharmaceuticalInformationSequence" && !items.isEmpty ? items as NSArray : nil
        }
    }
}
