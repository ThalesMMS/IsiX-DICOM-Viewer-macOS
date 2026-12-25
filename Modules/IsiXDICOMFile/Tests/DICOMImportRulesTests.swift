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
import XCTest
import IsiXImaging
@testable import IsiXDICOMFile

// Values worked out by hand; the comparison with the Objective-C++ reader these
// rules came from runs on files, outside the package, in tests/.
@Suite struct DICOMImportRulesTests {
    fileprivate final class Header: NSObject, DICOMAttributeSource {
        var tags: [String: Any] = ["0020,000E": "1.2.3", "0020,0011": 4, "0008,0060": "MR",
                                  "0008,0008": ["ORIGINAL","PRIMARY","AXIAL"], "0008,103E": "Scan"]
        func attributeValue(forKey key: String) -> Any? { tags[key] }
        func attributeArray(forKey key: String) -> [Any]? { tags[key] as? [Any] }
        func attributeValue(withName name: String) -> Any? { tags[name] }
        func attributeArray(withName name: String) -> [Any]? { nil }
        func sequenceItems(withName name: String) -> Any? { tags[name] }
        func evidence(_ key: String) -> SeriesGroupingEvidence? {
            SeriesGroupingEvidence(header: self, uid: "1.2.3", key: key)
        }
    }

    @Test func aMaskSavedHereIsToldFromOneOfAnotherProgram() {
        func isMadeHere(_ modality: String?, _ manufacturer: String?, _ model: String?) -> Bool {
            DICOMImportRules.isMaskMadeHere(modality: modality, manufacturer: manufacturer, modelName: model)
        }
        #expect(isMadeHere("SEG", "IsiX DICOM Viewer", "IsiX DICOM Viewer"))
        #expect(isMadeHere("SEG", "IsiX DICOM Viewer Development ", "IsiX DICOM Viewer Development"))
        #expect(!isMadeHere("SEG", "Scanner Company", "Scanner"))
        #expect(!isMadeHere("SEG", "IsiX DICOM Viewer", "Scanner"))
        #expect(!isMadeHere("SEG", "IsiX DICOM Viewer", nil))
        #expect(!isMadeHere("SEG", nil, nil))
        #expect(!isMadeHere("SC", "IsiX DICOM Viewer", "IsiX DICOM Viewer"))
    }

    @Test func suvUsesTheAdministrationDateAndOffset() throws {
        func check(acquisition: String, dateTime: String? = nil, start: String?, time: String?, zone: String? = nil,
                   infersOffset: Bool = false, elapsed: TimeInterval, dose: Double) throws {
            let header = Header(), item = Header()
            // A conflicting series date cannot substitute for acquisition.
            header.tags["SeriesDate"] = DICOMCalendarDate.dicomDate("20261218")
            header.tags["SeriesTime"] = DICOMCalendarDate.dicomTime("100000")
            header.tags["AcquisitionDate"] = DICOMCalendarDate.dicomDate("20261219")
            header.tags["AcquisitionTime"] = DICOMCalendarDate.dicomTime(acquisition)
            header.tags["0008,002A"] = DICOMCalendarDate.dicomDateTime(dateTime)
            header.tags["0008,0201"] = zone
            header.tags["DecayCorrection"] = "START"
            header.tags["PatientsWeight"] = "70"
            header.tags["Units"] = "BQML"
            item.tags["0018,1078"] = DICOMCalendarDate.dicomDateTime(start)
            item.tags["RadiopharmaceuticalStartTime"] = DICOMCalendarDate.dicomTime(time)
            item.tags["RadionuclideTotalDose"] = "100000000"
            item.tags["RadionuclideHalfLife"] = "43200"
            header.tags["RadiopharmaceuticalInformationSequence"] = [item]
            var reader = ImageAttributeReader(attributes: ImageAttributes(), context: ImageAttributeReadingContext())
            try reader.readSUVParameters(from: header)
            let suv = reader.attributes.suv
            let injection = try #require(DICOMCalendarDate.dicomDateTime(suv.radiopharmaceuticalStartDateTime))
            let scan = try #require(DICOMCalendarDate.dicomDateTime(suv.acquisitionDateTime))
            #expect(abs(scan.timeIntervalSince(injection as Date) - elapsed) < 0.000001)
            if let zone { #expect(suv.acquisitionDateTime?.hasSuffix(zone) == true) }
            #expect(suv.utcOffsetIsInferred == infersOffset)
            let corrected = SUVComputation.correctedDose(decayCorrection: suv.decayCorrection, dose: suv.radionuclideTotalDose,
                                                         halflife: suv.halflife, injection: injection as Date, acquisition: scan as Date)
            #expect(abs(Double(corrected.dose) - dose) < 16)
            let factor = PETSUVConversion.factor(units: suv.units, philipsFactor: 0, patientsWeight: suv.patientsWeight,
                                                  radionuclideTotalDoseCorrected: corrected.dose, decayFactor: suv.decayFactor)
            #expect(abs(factor * 1000 - 70_000_000 / dose) < 0.00001)
        }
        try check(acquisition: "093000", start: "20261218083000", time: "083000", elapsed: 90_000, dose: 23_596_858)
        try check(acquisition: "003000", start: "20261218233000", time: nil, elapsed: 3600, dose: 94_387_432)
        try check(acquisition: "003000.75", start: "20261218223000.25-0400", time: "223000", zone: "-0300",
                  elapsed: 3600.5, dose: 94_386_674)
        try check(acquisition: "003000.75", start: "20261218233000.25", time: nil, zone: "+0530",
                  elapsed: 3600.5, dose: 94_386_674)
        // A date without a clock cannot override an available TM.
        try check(acquisition: "093000", start: "20261219", time: "083000", elapsed: 3600, dose: 94_387_432)
        try check(acquisition: "093000", start: "20261219+0200", time: "083000", elapsed: 3600, dose: 94_387_432)
        let clockOnly = try #require(DICOMCalendarDate.dicomTime("083000"))
        #expect(clockOnly.dicomDateTimeString(defaultOffset: "") == nil)
        try check(acquisition: "010000.5", start: nil, time: "000000.25", elapsed: 3600.25, dose: 94_387_053)
        // An offset that only one of the times states is the other's too, in
        // whatever time zone this runs (SUVTimeZoneTests changes it).
        try check(acquisition: "093000", start: "20261219083000+0100", time: nil, infersOffset: true, elapsed: 3600, dose: 94_387_432)
        try check(acquisition: "120000", dateTime: "20261219093000+0100", start: nil, time: "083000", infersOffset: true,
                  elapsed: 3600, dose: 94_387_432)
        try check(acquisition: "120000", dateTime: "20261219093000", start: "20261219083000-0400", time: nil, infersOffset: true,
                  elapsed: 3600, dose: 94_387_432)
        // Two offsets of their own.
        try check(acquisition: "120000", dateTime: "20261219093000+0100", start: "20261219063000-0100", time: nil, elapsed: 3600, dose: 94_387_432)
    }

    @Test func groupingEvidenceRequiresTheWholeStoredDecision() throws {
        let h = Header(), key = "00000004 1.2.3"
        let plain = try #require(h.evidence(key))
        let typed = try #require(h.evidence(key + " AXIAL Scan"))
        h.tags["0008,0008"] = ["ORIGINAL","PRIMARY","OTHER"]
        let other = try #require(h.evidence(key + " OTHER Scan"))
        #expect(typed.difference(from: other) == .imageType)
        #expect(h.evidence(key)?.difference(from: plain) == nil)
        h.tags["0008,103E"] = "Second acquisition"
        #expect(h.evidence(key + " OTHER Second acquisition")?.difference(from: other) == .description)
        #expect(h.evidence("LOCALIZER")?.difference(from: plain) == .localizer)
        h.tags["0018,0022"] = "TP01"
        let cardiac = try #require(h.evidence(key + " 01"))
        h.tags["0018,0022"] = "TP08"
        #expect(h.evidence(key + " 08")?.difference(from: cardiac) == .cardiac)
        #expect(h.evidence(key + " 01") == nil)
        h.tags["0018,0081"] = "80"
        let echo = try #require(h.evidence(key + " TE-80"))
        h.tags["0018,0081"] = "45"
        #expect(h.evidence(key + " TE-45")?.difference(from: echo) == .echo)
        #expect(h.evidence(key + " TE-45 extra") == nil)
        h.tags["0020,0011"] = 5
        #expect(h.evidence("00000005 1.2.3")?.difference(from: plain) == .number)
        h.tags["0020,000E"] = "1.2.4"
        #expect(h.evidence("00000005 1.2.3") == nil)
        #expect(h.evidence("LOCALIZER") == nil)
        // A free-text description can look exactly like another rule.
        h.tags["0020,0011"] = 4
        h.tags["0020,000E"] = "1.2.3"
        h.tags["0008,0008"] = nil
        h.tags["0008,103E"] = "08"
        #expect(h.evidence(key + " 08") == nil)
    }

    @Test func groupingEvidenceRecognizesBothMultiframeKeys() throws {
        let h = Header(), key = "00000004 1.2.3"
        h.tags["0008,0016"] = "1.2.840.10008.5.1.4.1.1.4.1"
        h.tags["0028,0008"] = 2
        h.tags["0028,0010"] = 64
        h.tags["0028,0011"] = 64
        h.tags["0020,0013"] = 8
        h.tags["0008,0018"] = "1.2.3.8"
        let old = try #require(h.evidence(key + "-    8-1.2.3.8"))
        let shared = try #require(h.evidence(key + "-volume-64x64x2-1234567890abcdef"))
        #expect(shared.difference(from: old) == .multiframe)
        #expect(h.evidence(key + "-volume-64x64x2-abcdef1234567890")?.difference(from: shared) == .multiframe)
        #expect(h.evidence(key + "-volume-64x64x3-1234567890abcdef") == nil)
        #expect(h.evidence(key + "-    8-1.2.3.9") == nil)
    }

    /// The files of every class the app takes in can have their tags edited.
    @Test func keptClassesAreEditable() {
        #expect(DICOMSOPClass.defaultImageSyntaxes.filter { !DICOMSOPClass.isEditableStorage($0) } == [])
        let vendorRoot = "1.3.46.670589"
        #expect(DICOMSOPClass.allSupportedSyntaxes().filter { !DICOMSOPClass.isEditableStorage($0) } == [vendorRoot])
        #expect(!DICOMSOPClass.isEditableStorage(vendorRoot + ".99"))
        for uid in [nil, "", "1.2.3", "1.2.840.10008.5.1.4.1.1.77.1.5.7", "1.2.840.10008.5.1.4.1.1.4.1.9"] {
            #expect(!DICOMSOPClass.isEditableStorage(uid))
        }
    }

    /// The classes the editor took when it had a list of its own: with that
    /// list, breast tomosynthesis and Enhanced PET were not among them.
    @Test(arguments: [
        "1.2.840.10008.1.3.10", "1.2.840.10008.3.1.2.3.3", "1.2.840.10008.5.1.4.38.1", "1.2.392.200036.9125.1.1.2",
        "1.2.392.200036.9125.1.1.4", "1.3.12.2.1107.5.9.1",
    ] + ["1", "1.1", "1.1.1", "1.2", "1.2.1", "1.3", "1.3.1", "2", "2.1", "3", "3.1", "4", "4.1", "4.2", "5", "6", "6.1", "7", "7.1", "7.2",
         "7.3", "7.4", "9.1.1", "9.1.2", "9.1.3", "9.2.1", "9.3.1", "9.4.1", "11.1", "12.1", "12.1.1", "12.2", "13.1.1", "13.1.2", "20", "66",
         "66.1", "66.2", "66.4", "66.7", "77.1.1", "77.1.1.1", "77.1.2", "77.1.4", "88.11", "88.22", "88.33", "88.50", "88.59", "88.67",
         "104.1", "104.2", "128", "481.1", "481.2", "481.3", "481.5", "481.7", "481.8", "481.9"].map { "1.2.840.10008.5.1.4.1.1." + $0 })
    func formerlyEditableClassesStayEditable(uid: String) {
        #expect(DICOMSOPClass.isEditableStorage(uid))
    }

    /// A picture class that is not in the list is kept in the database and shown
    /// nowhere, the 2D projection of a tomosynthesis among them.
    @Test(arguments: [("13.1.4", true), ("13.1.5", true), ("14.1", true), ("14.2", true), ("4.3", true), ("77.1.6", true),
                      ("77.1.5.5", false), ("77.1.5.6", false), ("77.1.7", false)])
    func pictureClassesOfNewerEquipmentAreShown(root: String, isMultiframe: Bool) {
        let uid = "1.2.840.10008.5.1.4.1.1." + root
        #expect(DICOMSOPClass.isImageStorage(uid))
        #expect(DICOMSOPClass.isMultiframe(uid) == isMultiframe)
        #expect(!DICOMSOPClass.isNonImageStorage(uid) && !DICOMSOPClass.isUnrecognized(uid))
    }

    /// What the lists leave out on purpose stays out, and is told from a class
    /// nobody knows, such as the en face OCT or a vendor's picture.
    @Test func whatIsLeftOutOnPurposeIsNotUnrecognized() {
        let root = "1.2.840.10008.5.1.4.1.1."
        for end in ["66.4", "66.7", "11.1", "11.2", "11.3", "11.4", "88.59"] { // SEG, presentation states, key objects
            #expect(!DICOMSOPClass.isImageStorage(root + end) && !DICOMSOPClass.isUnrecognized(root + end))
        }
        for uid in [nil, "", root + "2", root + "88.11", root + "481.3", root + "66", "1.3.46.670589.99", "1.3.12.2.1107.5.9.1"] {
            #expect(!DICOMSOPClass.isUnrecognized(uid))
        }
        for uid in [root + "77.1.5.7", "1.2.392.200036.9125.1.1.4", "1.2.3"] {
            #expect(!DICOMSOPClass.isImageStorage(uid) && DICOMSOPClass.isUnrecognized(uid))
        }
    }

    /// A report of any class is a document, those newer than the list too; a
    /// key object document is told on its own, and a picture is no report.
    @Test(arguments: ["11", "22", "33", "34", "35", "40", "50", "65", "67", "68", "69", "70", "71", "72", "73", "74", "75", "76", "99"])
    func everyStructuredReportIsOne(end: String) {
        let uid = "1.2.840.10008.5.1.4.1.1.88." + end
        #expect(DICOMSOPClass.isStructuredReport(uid) && DICOMSOPClass.isNonImageStorage(uid))
        #expect(!DICOMSOPClass.isImageStorage(uid) && !DICOMSOPClass.isUnrecognized(uid))
        #expect(DICOMSOPClass.structuredReportSyntaxes().contains(uid) == (end != "99") && DICOMSOPClass.allSupportedSyntaxes().contains(uid) == (end != "99"))
    }

    @Test func otherClassesAreNoStructuredReport() {
        let keyObject = "1.2.840.10008.5.1.4.1.1.88.59"
        #expect(!DICOMSOPClass.isStructuredReport(keyObject) && !DICOMSOPClass.isNonImageStorage(keyObject) && DICOMSOPClass.isKeyObjectDocument(keyObject))
        #expect(!DICOMSOPClass.structuredReportSyntaxes().contains(keyObject) && DICOMSOPClass.allSupportedSyntaxes().contains(keyObject))
        for uid in [nil, "", "1.2.840.10008.5.1.4.1.1.88", "1.2.840.10008.5.1.4.1.1.2", "1.2.840.10008.5.1.4.1.1.104.1", "1.2.840.10008.5.1.4.1.1.66.4"] {
            #expect(!DICOMSOPClass.isStructuredReport(uid))
        }
    }

    @Test func parametricMapsNeedCompleteNativeFrames() {
        let uid = "1.2.840.10008.5.1.4.1.1.30"
        #expect(DICOMSOPClass.defaultImageSyntaxes.contains(uid))
        #expect(DICOMSOPClass.isMultiframe(uid))
        for bits: UInt16 in [32, 64] {
            func problem(_ length: UInt, _ allocated: UInt16) -> String? {
                DICOMImportRules.pixelDataProblem(columns: 2, rows: 3, bitsAllocated: allocated, samplesPerPixel: 1,
                                                  photometricInterpretation: "MONOCHROME2", frames: 2,
                                                  pixels: .floating(bits: bits, length: length))
            }
            let length = UInt(bits / 8) * 12
            #expect(problem(length, bits) == nil)
            #expect(problem(length - 2, bits) != nil)
            #expect(problem(length + 2, bits) != nil)
            #expect(problem(length, 16) != nil)
        }
    }

    @Test func sliceLocationFollowsTheDominantAxis() {
        let origin = [10.0, 20.0, 30.0]
        #expect(DICOMImportRules.sliceLocation(origin: origin, orientation: [1, 0, 0, 0, 1, 0]) == 30)   // axial
        #expect(DICOMImportRules.sliceLocation(origin: origin, orientation: [1, 0, 0, 0, 0, -1]) == 20)  // coronal
        #expect(DICOMImportRules.sliceLocation(origin: origin, orientation: [0, 1, 0, 0, 0, -1]) == 10)  // sagittal
        #expect(DICOMImportRules.sliceLocation(origin: origin, orientation: [0, 0, 0, 0, 0, 0]) == 0)    // no axis wins
        #expect(DICOMImportRules.sliceLocation(origin: [1], orientation: [1, 0, 0, 0, 1, 0]) == 0)
    }

    /// Planes tilted by exactly 45° between each pair of axes, with the cosines
    /// as files write them, and one at the same angle to the three axes.
    @Test(arguments: [
        ([0.707107, 0.707107, 0, 0, 0, -1], 1),
        ([0.7071, -0.7071, 0, 0, 0, -1], 1),
        ([1, 0, 0, 0, 0.707107, 0.707107], 2),
        ([0, 1, 0, 0.70710678, 0, -0.70710678], 2),
        ([0.707107, -0.707107, 0, 0.408248, 0.408248, -0.816497], 2),
        ([0.707107, 0.707106, 0, 0, 0, -1], 1),   // equal but for the rounding of the last decimal
        ([0.707106, 0.707107, 0, 0, 0, -1], 1)
    ] as [([Double], Int)])
    func slicesHalfwayBetweenAxesHaveLocations(orientation: [Double], axis: Int) {
        let normal = Array(ImagePlaneGeometry.normalizedOrientation(orientation)[6...])
        let origins = (0..<5).map { slice in (0..<3).map { [10.0, 20, 30][$0] + Double(slice) * 3 * normal[$0] } }
        let locations = origins.map { DICOMImportRules.sliceLocation(origin: $0, orientation: orientation) }
        #expect(locations == origins.map { $0[axis] })
        let steps = zip(locations.dropFirst(), locations).map { $0 - $1 }
        #expect(steps.allSatisfy { $0 > 1 } || steps.allSatisfy { $0 < -1 })

        // The viewer, which measures at the centre of the image (its origin here, with no spacing), agrees.
        for (origin, location) in zip(origins, locations) {
            var geometry = ImagePlaneGeometry()
            geometry.orientation = ImagePlaneGeometry.normalizedOrientation(orientation)
            (geometry.originX, geometry.originY, geometry.originZ) = (origin[0], origin[1], origin[2])
            (geometry.pixelSpacingX, geometry.pixelSpacingY) = (0, 0)
            geometry.computeSliceLocation(width: 2, height: 2)
            #expect(geometry.sliceLocation == Double(Float(location)))
        }
    }

    @Test func imageIdentifiersArePaddedNumbers() {
        #expect(DICOMImportRules.imageIdentifier(instanceNumber: 7) == "    7")
        #expect(DICOMImportRules.imageIdentifier(instanceNumber: 123456) == "123456")
        #expect(DICOMImportRules.imageIdentifier(sliceLocation: -12.34) == " 9876")
        #expect(DICOMImportRules.imageIdentifier(sliceLocation: .nan) == "    0")
        #expect(DICOMImportRules.needsLocationIdentifier(nil))
        #expect(DICOMImportRules.needsLocationIdentifier("99999"))
        #expect(!DICOMImportRules.needsLocationIdentifier("   12"))
        #expect(DICOMImportRules.cInt(1e20) == Int32.max)
        #expect(DICOMImportRules.cInt(-3.9) == -3)
    }

    @Test func cardiacTimeComesFromScanOptions() {
        func time(_ text: String) -> Int { DICOMImportRules.cardiacTime(scanOptions: Array(text.utf8)) }
        #expect(time("TP12") == 12)
        #expect(time("TP3x") == 3)
        #expect(time("TPx1") == -1)
        #expect(time("TP1") == -1)        // shorter than four
        #expect(time("XP12") == -1)
    }

    /// (0028,6022) as this application writes it: the frames, from 0.
    @Test func keyFramesAreTheFramesListedInTheFile() {
        #expect(DICOMImportRules.keyFrames(in: "2\\5\\11 ", frames: 12) == [2, 5, 11])
        #expect(DICOMImportRules.keyFrames(in: "0", frames: 1) == [0])
        // A file whose number of frames is not known has one.
        #expect(DICOMImportRules.keyFrames(in: "0 ", frames: 0) == [0])
        // Of the frames a cut file still has.
        #expect(DICOMImportRules.keyFrames(in: "2\\5\\8", frames: 6) == [2, 5])
        for value in [nil, "", "12", "-1", "LESION", "LESION\\2", "2\\", "1.5", "3 mm"] {
            #expect(DICOMImportRules.keyFrames(in: value, frames: 12) == [], "\(value ?? "nil")")
        }
    }

    @Test func seriesGroupingIsBuiltInOrder() {
        var grouping = DICOMImportRules.SeriesGrouping()
        grouping.seriesInstanceUID = "1.2.3"
        grouping.seriesNumber = "4"
        #expect(grouping.identifier == "00000004 1.2.3")
        grouping.cardiacTime = 5
        grouping.separateCardiac4D = true
        grouping.modality = "CT"
        grouping.imageType = "AXIAL"
        grouping.seriesDescription = "Chest"
        grouping.useSeriesDescription = true
        grouping.hiddenSOPClassUID = "1.2.840.10008.5.1.4.1.1.7"
        grouping.echoTime = "90"
        grouping.splitMultiEchoMR = true
        #expect(grouping.identifier == "00000004 1.2.3 05 AXIAL Chest 1.2.840.10008.5.1.4.1.1.7 TE-90")
        grouping.modality = "SC"
        grouping.seriesNumber = nil
        grouping.seriesInstanceUID = nil
        grouping.patientName = "DOE"
        #expect(grouping.identifier == "DOE AXIAL Chest 1.2.840.10008.5.1.4.1.1.7 TE-90")
    }

    @Test func pixelProblemsAreNamed() {
        typealias Rules = DICOMImportRules
        #expect(Rules.pixelDataProblem(columns: 0, rows: 10, bitsAllocated: 8, samplesPerPixel: 1, frames: 1,
                                       pixels: .encapsulated) == "it declares a picture of 0 x 10")
        #expect(Rules.pixelDataProblem(columns: 4, rows: 4, bitsAllocated: 16, samplesPerPixel: 1, frames: 2,
                                       pixels: .native(length: 63)) == "its pixel data is 63 bytes where 64 are needed for 4x4")
        #expect(Rules.pixelDataProblem(columns: 4, rows: 4, bitsAllocated: 16, samplesPerPixel: 1, frames: 2,
                                       pixels: .native(length: 64)) == nil)
        #expect(Rules.pixelDataProblem(columns: 4, rows: 4, bitsAllocated: 0, samplesPerPixel: 1, frames: 1,
                                       pixels: .native(length: 1)) == nil)
        // A binary segmentation: 1 bit per pixel, frames packed back to back.
        #expect(Rules.pixelDataProblem(columns: 120, rows: 120, bitsAllocated: 1, samplesPerPixel: 1, frames: 4100,
                                       pixels: .native(length: 7_380_000)) == nil)
        #expect(Rules.pixelDataProblem(columns: 3, rows: 3, bitsAllocated: 1, samplesPerPixel: 1, frames: 3,
                                       pixels: .native(length: 4)) == nil)
        #expect(Rules.pixelDataProblem(columns: 3, rows: 3, bitsAllocated: 1, samplesPerPixel: 1, frames: 3,
                                       pixels: .native(length: 3)) == "its pixel data is 3 bytes where 4 are needed for 3x3")
        #expect(Rules.pixelDataProblem(columns: 4, rows: 4, bitsAllocated: 8, samplesPerPixel: 1, frames: 1,
                                       pixels: .native(length: 0)) == "its pixel data is empty")
        #expect(Rules.pixelDataProblem(columns: 4, rows: 4, bitsAllocated: 8, samplesPerPixel: 1, frames: 1,
                                       pixels: .absent(floatPixels: false, doubleFloatPixels: false, icon: (2, 3)))
                == "its only picture is a 2 x 3 preview icon in Icon Image Sequence (0088,0200), not the 4 x 4 image it declares")
        #expect(Rules.pixelDataProblem(columns: 4, rows: 4, bitsAllocated: 8, samplesPerPixel: 1, frames: 1,
                                       pixels: .absent(floatPixels: true, doubleFloatPixels: false, icon: nil))?
            .hasPrefix("its pixels are in Float Pixel Data") == true)
        #expect(Rules.pixelDataProblem(columns: 4, rows: 4, bitsAllocated: 8, samplesPerPixel: 1, frames: 1,
                                       pixels: .absent(floatPixels: false, doubleFloatPixels: false, icon: nil))
                == "it carries no pixel data at all")
    }

    @Test func subsampledColourIsTwoSamplesPerPixel() {
        typealias Rules = DICOMImportRules
        // 64 x 48 YBR_FULL_422 at 8 bits: Y Y Cb Cr for each pair of pixels.
        for photometric in ["YBR_FULL_422", "YBR_PARTIAL_422 ", "ybr_full_422"] {
            #expect(Rules.storedSamplesPerPixel(3, photometricInterpretation: photometric) == 2)
            #expect(Rules.pixelDataProblem(columns: 64, rows: 48, bitsAllocated: 8, samplesPerPixel: 3,
                                           photometricInterpretation: photometric, frames: 1,
                                           pixels: .native(length: 6144)) == nil)
        }
        #expect(Rules.pixelDataProblem(columns: 64, rows: 48, bitsAllocated: 8, samplesPerPixel: 3,
                                       photometricInterpretation: "YBR_FULL_422", frames: 2,
                                       pixels: .native(length: 6144)) == "its pixel data is 6144 bytes where 12288 are needed for 64x48")
        // Every other layout stores what it declares.
        for photometric in ["RGB", "YBR_FULL", "YBR_ICT", "PALETTE COLOR", ""] {
            #expect(Rules.storedSamplesPerPixel(3, photometricInterpretation: photometric) == 3)
        }
        #expect(Rules.storedSamplesPerPixel(3, photometricInterpretation: nil) == 3)
        #expect(Rules.storedSamplesPerPixel(1, photometricInterpretation: "YBR_FULL_422") == 1)
        #expect(Rules.pixelDataProblem(columns: 64, rows: 48, bitsAllocated: 8, samplesPerPixel: 3,
                                       photometricInterpretation: "RGB", frames: 1, pixels: .native(length: 6144))
                == "its pixel data is 6144 bytes where 9216 are needed for 64x48")
    }

    @Test func framesAreNoMoreThanTheFileHas() {
        typealias Rules = DICOMImportRules
        let absurd = Int(Int32.max)
        func native(_ declared: Int, _ length: UInt, _ size: UInt16 = 512, bits: UInt16 = 16, samples: UInt16 = 1, _ photometric: String? = nil) -> Int {
            Rules.storedFrames(declared: declared, columns: size, rows: size, bitsAllocated: bits, samplesPerPixel: samples,
                               photometricInterpretation: photometric, pixels: .native(length: length))
        }
        #expect(native(absurd, 524_288) == 1)
        #expect(native(3, 3 * 524_288) == 3 && native(3, 3 * 524_288 - 2) == 2 && native(3, 10) == 1 && native(3, 0) == 1)
        // What declares no number of frames, or one, is left as it is.
        #expect(native(1, 0) == 1 && native(0, 0) == 0)
        // 1 bit: three frames of 9 pixels take 27 bits, in 4 bytes.
        #expect(native(3, 4, 3, bits: 1) == 3 && native(absurd, 4, 3, bits: 1) == 3)
        // YBR_FULL_422 stores two of the three samples it declares.
        #expect(native(5, 5 * 8192, 64, bits: 8, samples: 3, "YBR_FULL_422") == 5)
        #expect(native(absurd, 5 * 8192, 64, bits: 8, samples: 3, "YBR_FULL_422") == 5)
        #expect(native(absurd, 5 * 12288, 64, bits: 8, samples: 3, "RGB") == 5)
        // A layout the file does not state in full, and the largest one.
        #expect(native(4, 4 * 4096, 64, bits: 0, samples: 0) == 4)
        #expect(native(absurd, .max, .max, bits: .max, samples: .max) == 1)

        func encapsulated(_ declared: Int, _ fragments: Int, _ syntax: String?, length: UInt = 100_000) -> Int {
            Rules.storedFrames(declared: declared, columns: 512, rows: 512, bitsAllocated: 8, samplesPerPixel: 1,
                               pixels: .encapsulated(fragments: fragments, length: length, transferSyntax: syntax))
        }
        for syntax in ["1.2.840.10008.1.2.4.50", "1.2.840.10008.1.2.4.70", "1.2.840.10008.1.2.4.90", "1.2.840.10008.1.2.4.110",
                       "1.2.840.10008.1.2.4.201", "1.2.840.10008.1.2.5"] {
            #expect(encapsulated(absurd, 1, syntax) == 1 && encapsulated(absurd, 0, syntax) == 1)
            // A frame may take several fragments, never less than one.
            #expect(encapsulated(6, 6, syntax) == 6 && encapsulated(6, 20, syntax) == 6)
        }
        // A video, and what a private syntax wraps, is one stream of all the frames.
        for syntax in ["1.2.840.10008.1.2.4.100", "1.2.840.10008.1.2.4.102", "1.2.840.10008.1.2.4.93", "1.2.3.4", nil] {
            #expect(encapsulated(900, 1, syntax) == 900 && encapsulated(absurd, 1, syntax) == 1)
        }
        // Without a picture there is nothing to count the frames by.
        func none(_ declared: Int, columns: UInt16 = 0) -> Int {
            Rules.storedFrames(declared: declared, columns: columns, rows: 16, bitsAllocated: 0, samplesPerPixel: 1, pixels: .none(fileLength: 40_000))
        }
        #expect(none(12) == 12 && none(12, columns: 16) == 12 && none(absurd) == 1)
    }

    // MARK: - Multiframe series

    private static let enhancedMR = "1.2.840.10008.5.1.4.1.1.4.1"
    private static let axial: [Double] = [1, 0, 0, 0, 1, 0]

    /// An axial stack of `frames` slices `spacing` mm apart, from z = `start`.
    private static func stack(_ frames: Int = 12, spacing: Double = 3, start: Double = 0, x: Double = -100,
                              orientation: [Double] = axial) -> [DICOMImportRules.FramePlane] {
        (0..<frames).map { .init(position: [x, -100, start + Double($0) * spacing], orientation: orientation) }
    }

    private static func layout(_ planes: [DICOMImportRules.FramePlane], sopClassUID: String? = enhancedMR, columns: Int = 64,
                               rows: Int = 64, frames: Int? = nil) -> DICOMImportRules.MultiframeLayout {
        .init(sopClassUID: sopClassUID, columns: columns, rows: rows, frames: frames ?? planes.count, planes: planes)
    }

    private static func volumeKey(_ layout: DICOMImportRules.MultiframeLayout, grouping: String? = "00000001 1.2.3") -> String? {
        DICOMImportRules.volumeSeriesKey(grouping: grouping, layout: layout)
    }

    @Test func aVolumeSharesItsSeriesKeyWithTheFilesOfItsGeometry() {
        // The key is stored: the same on every run and processor.
        #expect(Self.volumeKey(Self.layout(Self.stack())) == "00000001 1.2.3-volume-64x64x12-860ed26d0358f692")
        let coronal = (0..<3).map {
            DICOMImportRules.FramePlane(position: [-120.5, -5 + 2.5 * Double($0), 80.25], orientation: [1, 0, 0, 0, 0, -1])
        }
        #expect(Self.volumeKey(Self.layout(coronal, columns: 96, rows: 128), grouping: "00000007 1.2.3.4")
                == "00000007 1.2.3.4-volume-96x128x3-bc67c0cf68813c3c")
        #expect(DICOMImportRules.stableHash("") == "cbf29ce484222325")
        #expect(DICOMImportRules.stableHash("a") == "af63dc4c8601ec8c")

        // Another file of the acquisition: other pixels, another SOP Instance
        // UID and instance number, the same planes.
        let key = Self.volumeKey(Self.layout(Self.stack()))
        #expect(key != nil)
        #expect(DICOMImportRules.multiframeSeriesKey(grouping: "00000001 1.2.3", imageID: "    1", sopInstanceUID: "1.2.3.1",
                                                     layout: Self.layout(Self.stack())) == key)
        #expect(DICOMImportRules.multiframeSeriesKey(grouping: "00000001 1.2.3", imageID: "    2", sopInstanceUID: "1.2.3.2",
                                                     layout: Self.layout(Self.stack())) == key)
        // Written with the last digit of a float, and with its frames in another order.
        let rewritten = Self.stack().map {
            DICOMImportRules.FramePlane(position: $0.position.map { $0 + 0.0004 }, orientation: [1, 0.0002, 0, -0.0002, 1, 0])
        }
        #expect(Self.volumeKey(Self.layout(rewritten)) == key)
        #expect(Self.volumeKey(Self.layout(Self.stack().reversed())) == key)
        // The volume classes: enhanced MR, CT and PET and their legacy
        // converted classes, which state the planes the same way.
        for sopClassUID in ["1.2.840.10008.5.1.4.1.1.2.1", "1.2.840.10008.5.1.4.1.1.130", "1.2.840.10008.5.1.4.1.1.4.4",
                            "1.2.840.10008.5.1.4.1.1.2.2", "1.2.840.10008.5.1.4.1.1.128.1"] {
            #expect(Self.volumeKey(Self.layout(Self.stack(), sopClassUID: sopClassUID)) == key)
        }
        #expect(DICOMImportRules.volumeMultiframeSOPClasses.count == 6)
        // Another series, by any part of the grouping, is another key.
        #expect(Self.volumeKey(Self.layout(Self.stack()), grouping: "00000002 1.2.4") != key)
        #expect(Self.volumeKey(Self.layout(Self.stack()), grouping: nil)?.hasPrefix("(null)-volume-64x64x12-") == true)
    }

    @Test func filesOfAnotherGeometryHaveAnotherKey() {
        let key = Self.volumeKey(Self.layout(Self.stack()))
        let others = [
            Self.layout(Self.stack(), columns: 128),
            Self.layout(Self.stack(), rows: 128),
            Self.layout(Self.stack(11)),
            Self.layout(Self.stack(spacing: 3.1)),
            Self.layout(Self.stack(start: 1)),
            Self.layout(Self.stack(x: -99)),
            Self.layout(Self.stack(orientation: [0.999, 0.0447, 0, -0.0447, 0.999, 0])),
        ]
        var keys: Set<String> = []
        for other in others {
            let otherKey = Self.volumeKey(other)
            #expect(otherKey != nil)
            #expect(otherKey != key)
            if let otherKey { keys.insert(otherKey) }
        }
        #expect(keys.count == others.count)
    }

    @Test func whatIsNotOneVolumeKeepsASeriesOfItsOwn() {
        typealias Rules = DICOMImportRules
        func own(_ layout: Rules.MultiframeLayout) -> Bool {
            Rules.volumeSeriesKey(grouping: "00000001 1.2.3", layout: layout) == nil
                && Rules.multiframeSeriesKey(grouping: "00000001 1.2.3", imageID: "    4", sopInstanceUID: "1.2.3.9", layout: layout)
                    == "00000001 1.2.3-    4-1.2.3.9"
        }
        // No frame states its position (a cine, a loop), or not every frame does.
        #expect(own(Self.layout([], frames: 12)))
        #expect(own(Self.layout(Array(Self.stack().dropLast()), frames: 12)))
        // Positions repeated in the file: several phases, echoes or b-values in one file.
        #expect(own(Self.layout(Self.stack(6) + Self.stack(6))))
        #expect(own(Self.layout(Self.stack(11) + [Self.stack()[4]])))
        // Closer than a hundredth of a millimetre is the same place.
        #expect(own(Self.layout(Self.stack(2, spacing: 0.004))))
        // Several planes in one file, as a localizer has.
        var mixed = Self.stack()
        mixed[5].orientation = [1, 0, 0, 0, 0, -1]
        #expect(own(Self.layout(mixed)))
        // No axis leads the normal, so the frames have no slice location to tell them apart.
        #expect(own(Self.layout(Self.stack(orientation: [0, 0, 0, 0, 0, 0]))))
        // A class outside the list, positions or not: ultrasound, angiography,
        // a segmentation, a classic image, a secondary capture, none.
        for sopClassUID in ["1.2.840.10008.5.1.4.1.1.3.1", "1.2.840.10008.5.1.4.1.1.12.1", "1.2.840.10008.5.1.4.1.1.66.4",
                            "1.2.840.10008.5.1.4.1.1.4", "1.2.840.10008.5.1.4.1.1.2", "1.2.840.10008.5.1.4.1.1.7.3",
                            "1.2.840.10008.5.1.4.1.1.4.2", "1.2.840.10008.5.1.4.1.1.128", nil] {
            #expect(own(Self.layout(Self.stack(), sopClassUID: sopClassUID)))
        }
        // A single frame, no size, values that are no place.
        #expect(own(Self.layout(Self.stack(1))))
        #expect(own(Self.layout(Self.stack(), columns: 0)))
        #expect(own(Self.layout(Self.stack(), rows: 0)))
        var broken = Self.stack()
        broken[3].position[2] = .nan
        #expect(own(Self.layout(broken)))
        broken[3].position = [0, 0]
        #expect(own(Self.layout(broken)))
        broken = Self.stack()
        broken[0].orientation = [1, 0, 0, 0, .infinity, 0]
        #expect(own(Self.layout(broken)))
        // The former key prints what is missing as the format did.
        #expect(Rules.formerMultiframeSeriesKey(grouping: nil, imageID: nil, sopInstanceUID: nil) == "(null)-(null)-(null)")
    }
}

/// The decay is counted in the clock of the scanner, whatever the time zone of
/// this computer.
///
/// XCTest: it sets the default time zone, and XCTest runs apart from the suites
/// of Swift Testing, that share it with each other.
final class SUVTimeZoneTests: XCTestCase {
    private let zone = NSTimeZone.default

    override func tearDown() {
        NSTimeZone.default = zone
        super.tearDown()
    }

    func testAnOffsetThatOneTimeStatesIsTheOthersToo() throws {
        // Injected at 9, acquired at 10: the injection as a DT or a TM, the
        // acquisition as a DT or a DA and TM, the offset of the data set, and the hours of decay.
        let cases: [(start: String?, dateTime: String?, zone: String?, hours: Double)] = [
            ("20260112090000.000000+0100", nil, nil, 1), (nil, "20260112100000+0100", nil, 1),
            (nil, nil, "+0100", 1), ("20260112090000+0100", "20260112100000+0000", nil, 2),
            (nil, "20260112100000+0100", "+0200", 2), (nil, nil, nil, 1)]
        for identifier in ["Europe/Berlin", "America/Sao_Paulo", "America/New_York", "Asia/Tokyo"] {
            NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: identifier))
            for (start, dateTime, zone, hours) in cases {
                let header = DICOMImportRulesTests.Header(), item = DICOMImportRulesTests.Header()
                header.tags["DecayCorrection"] = "START"
                header.tags["AcquisitionDate"] = DICOMCalendarDate.dicomDate("20260112")
                header.tags["AcquisitionTime"] = DICOMCalendarDate.dicomTime("100000")
                header.tags["0008,002A"] = DICOMCalendarDate.dicomDateTime(dateTime)
                header.tags["0008,0201"] = zone
                item.tags["0018,1078"] = DICOMCalendarDate.dicomDateTime(start)
                item.tags["RadiopharmaceuticalStartTime"] = DICOMCalendarDate.dicomTime("090000")
                header.tags["RadiopharmaceuticalInformationSequence"] = [item]
                var reader = ImageAttributeReader(attributes: ImageAttributes(), context: ImageAttributeReadingContext())
                try reader.readSUVParameters(from: header)
                let suv = reader.attributes.suv
                let injection = try XCTUnwrap(DICOMCalendarDate.dicomDateTime(suv.radiopharmaceuticalStartDateTime))
                let acquisition = try XCTUnwrap(DICOMCalendarDate.dicomDateTime(suv.acquisitionDateTime))
                XCTAssertEqual(acquisition.timeIntervalSince(injection as Date), hours * 3600, "\(identifier) \(start ?? "TM") \(dateTime ?? "TM") \(zone ?? "")")
            }
        }
    }
}
