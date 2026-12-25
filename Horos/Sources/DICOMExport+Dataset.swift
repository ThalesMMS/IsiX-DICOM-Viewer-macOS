/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation
import IsiXDatabase
import IsiXDICOMFile
import IsiXImaging

/// Why DICOMExport wrote nothing: an exception that a callee written in
/// Objective-C, or a plugin reading a source that is not DICOM, raised, or a
/// header value of the wrong kind, where the message the former code sent it
/// raised. The export is written and its failure caught on the caller's
/// thread, and an exception is not changed once raised, hence the unchecked
/// conformance.
enum SecondaryCaptureFailure: Error, @unchecked Sendable {
    case raised(NSException)
    case invalidValue(String)

    /// The exception the former code raised, which the export logs.
    var exception: NSException {
        switch self {
        case .raised(let exception):
            return exception
        case .invalidValue(let reason):
            return NSException(name: .invalidArgumentException, reason: reason, userInfo: nil)
        }
    }

    /// The exception of a failure the export threw, or one made of another error.
    static func exception(of error: Error) -> NSException {
        return (error as? SecondaryCaptureFailure)?.exception
            ?? NSException(name: .genericException, reason: (error as NSError).localizedDescription, userInfo: nil)
    }
}

/// The dataset DICOMExport writes, assembled over the adapter's file: the
/// header of an image without a DICOM source, and the image itself over
/// whatever the source had. What goes in is SecondaryCaptureExport's.
enum SecondaryCaptureDataset {

    // MARK: - The header of an export without a DICOM source

    /// What DicomFile read of a source that is not DICOM, under the keys of
    /// DICOMExport's metaDataDict. One that is missing, as the birth date is in
    /// most such files, leaves the others.
    ///
    /// Such a file is identified by its name, and in the database it has a
    /// number for one: the patient is that of `study`, the one the database has
    /// the file in, when there is one. So is the study, if its identifier is a
    /// UID and not made of the name as well.
    static func headerValues(of file: DicomFile, in study: FiledStudy?) -> NSDictionary {
        let values = NSMutableDictionary()
        for (element, key) in [("patientName", "patientsName"), ("patientID", "patientID"),
                               ("patientBirthDate", "patientsBirthdate"), ("patientSex", "patientsSex"),
                               ("studyDate", "studyDate")] {
            if let value = file.element(forKey: element) { values[key] = value }
        }
        if let study {
            values["patientsName"] = study.patientName
            values["patientID"] = study.patientID
            values["patientsBirthdate"] = PatientUIDRule.documentBirthDate(inFile: nil, studyUID: study.patientUID) {
                study.dateOfBirth.map { DICOMDateTimeText.date($0) }
            }.flatMap { DICOMCalendarDate.date(with: $0, calendarFormat: "%Y%m%d") }
            values["patientsSex"] = study.patientSex
            if let date = study.date { values["studyDate"] = date }
            // A UID begins with 0, 1 or 2; the date in a file's name does not.
            if let uid = study.studyInstanceUID, TeachingCasePolicy.isUID(uid), uid.range(of: "^[0-2]\\.", options: .regularExpression) != nil {
                values["studyUID"] = uid
            }
        }
        return values
    }

    /// The text of a value, composed: the name of a file can come with its
    /// accents apart. A value that is not a string fails, where the message to
    /// it raised.
    private static func text(_ value: Any) throws -> String {
        guard let string = value as? NSString else {
            throw SecondaryCaptureFailure.invalidValue("-[\(type(of: value)) UTF8String]: unrecognized selector")
        }
        return string.precomposedStringWithCanonicalMapping
    }

    /// A date as DICOMExport wrote it: DA, or TM of its whole seconds. A value
    /// that is not a date fails, where reading its interval raised.
    private static func dateText(_ value: Any, time: Bool) throws -> String {
        guard let date = value as? Date else {
            throw SecondaryCaptureFailure.invalidValue("-[\(type(of: value)) timeIntervalSinceReferenceDate]: unrecognized selector")
        }
        return time ? DICOMDateTimeText.time(date, fraction: false) : DICOMDateTimeText.date(date)
    }

    /// The patient, study, series and instance of an image with no DICOM
    /// source, from `values` (metaDataDict's keys). Each step runs while the
    /// previous ones succeeded, but the modality is always written; whether
    /// all did. A value of the wrong kind fails the export. The texts are in
    /// UTF-8, which has those of any language, and the dataset says so.
    static func writeHeader(into dataset: IsiXDCMTKItem, values: NSDictionary) throws -> Bool {
        var good = true
        func put(_ value: UnsafePointer<CChar>?, _ tag: UInt32) -> Bool {
            putText(value, dataset, tag)
        }
        // The empty type 2 attributes.
        for tag: UInt32 in [0x0008_0020, 0x0008_0030, 0x0008_0050, 0x0008_0070, 0x0008_0090, 0x0020_0010,
                            0x0008_0023, 0x0008_0033, 0x0008_0022, 0x0008_0032, 0x0008_002a, 0x0040_a043] where good {
            good = (try? dataset.insertEmptyElement(forTag: tag)) != nil
        }
        if good { good = put(SecondaryCaptureExport.secondaryCaptureStorage, 0x0008_0016) }
        if good { good = put("ISO_IR 192", 0x0008_0005) }
        // There is no way to determine a meaningful series number: a constant.
        if good { good = put("1", 0x0020_0011) }
        if good, let name = values["patientsName"] { good = try put(text(name), 0x0010_0010) }
        if good, let patientID = values["patientID"] { good = try put(text(patientID), 0x0010_0020) }
        if good, let birthDate = values["patientsBirthdate"] { good = try put(dateText(birthDate, time: false), 0x0010_0030) }
        if good, let sex = values["patientsSex"] { good = try put(text(sex), 0x0010_0040) }
        // The date of the study, and that of its acquisition.
        for (date, time): (UInt32, UInt32) in [(0x0008_0020, 0x0008_0030), (0x0008_0022, 0x0008_0032)] {
            guard good, let studyDate = values["studyDate"] else { break }
            good = try put(dateText(studyDate, time: false), date) && put(dateText(studyDate, time: true), time)
        }
        if good, let description = values["studyDescription"] { good = try put(text(description), 0x0008_1030) }
        if good, let modality = values["modality"], ((modality as? NSString)?.length ?? 0) > 0 {
            good = try put(text(modality), 0x0008_0060)
        } else {
            good = put("OT", 0x0008_0060)
        }
        // A UID is made for each level whether or not the values give one.
        let study = IsiXDCMTKFile.generateUID(root: .study)
        if good {
            if let studyUID = values["studyUID"] { good = try put(text(studyUID), 0x0020_000d) } else { good = put(study, 0x0020_000d) }
        }
        let series = IsiXDCMTKFile.generateUID(root: .series)
        if good {
            if let seriesUID = values["seriesUID"] { good = try put(text(seriesUID), 0x0020_000e) } else { good = put(series, 0x0020_000e) }
        }
        let instance = IsiXDCMTKFile.generateUID(root: .instance)
        if good { good = put(instance, 0x0008_0018) }
        // The instance's creation date and time.
        if good {
            if let date = IsiXDCMTKFile.currentDate() { good = put(date, 0x0008_0012) } else { good = false }
        }
        if good {
            if let time = IsiXDCMTKFile.currentTime() { good = put(time, 0x0008_0013) } else { good = false }
        }
        return good
    }

    /// `putAndInsertString` of a C string that may be NULL, which writes an
    /// empty value.
    @discardableResult
    static func putText(_ value: UnsafePointer<CChar>?, _ item: IsiXDCMTKItem, _ tag: UInt32) -> Bool {
        if let value { return (try? item.putString(value, forTag: tag)) != nil }
        return (try? item.putString("", forTag: tag)) != nil
    }

    /// A single-frame capture drops the functional groups. Carry the region
    /// of the selected frame to the top-level Anatomic Region Sequence before
    /// that happens. All changes are to the export dataset.
    private static func quadrupedOrientation(_ dataset: IsiXDCMTKItem, frame: Int?) -> AnatomicalOrientation {
        let specific = frame.flatMap { dataset.item(at: $0, ofSequence: 0x5200_9230) }
        let shared = dataset.item(at: 0, ofSequence: 0x5200_9229)
        func region(_ group: IsiXDCMTKItem?) -> IsiXDCMTKItem? {
            group?.item(at: 0, ofSequence: 0x0020_9071)?.item(at: 0, ofSequence: 0x0008_2218)
        }
        let selected = region(specific) ?? region(shared)
        let coded = selected ?? dataset.item(at: 0, ofSequence: 0x0008_2218)
        let code = coded?.string(forTag: 0x0008_0100).map { String(cString: $0) }
        let scheme = coded?.string(forTag: 0x0008_0102).map { String(cString: $0) }
        let body = dataset.string(forTag: 0x0018_0015).map { String(cString: $0) }
        if let selected, code != nil, scheme != nil {
            dataset.removeElement(forTag: 0x0008_2218)
            if let destination = try? dataset.findOrCreateItem(at: 0, ofSequence: 0x0008_2218) {
                for tag: UInt32 in [0x0008_0100, 0x0008_0102, 0x0008_0103, 0x0008_0104] {
                    if let value = selected.string(forTag: tag) { try? destination.putString(value, forTag: tag) }
                }
            }
        }
        return AnatomicalOrientation(type: "QUADRUPED", bodyPart: body, scheme: scheme, code: code)
    }

    /// What an enhanced object states in its functional groups, as `read` finds
    /// it in one of them: what the frame says, else what all of them share.
    /// When the caller does not know its frame (a plane cut through many), the
    /// first one's, if the last says the same.
    private static func value<Value: Equatable>(in dataset: IsiXDCMTKItem, frame: Int?, _ read: (IsiXDCMTKItem?) -> Value?) -> Value? {
        let own = read(dataset.item(at: frame ?? 0, ofSequence: 0x5200_9230))
        // DCMTK takes -1 for the last item.
        let known = frame != nil || own == nil || own == read(dataset.item(at: -1, ofSequence: 0x5200_9230))
        guard known else { return nil }
        return own ?? read(dataset.item(at: 0, ofSequence: 0x5200_9229))
    }

    /// The value of an attribute of the functional groups, as the text of a DS.
    private static func value(of attribute: SecondaryCaptureExport.FrameAttribute, in dataset: IsiXDCMTKItem,
                              frame: Int?) -> String? {
        let number = value(in: dataset, frame: frame) { group -> Double? in
            var value = 0.0
            guard let item = group?.item(at: 0, ofSequence: attribute.sequence),
                  item.getFloat64(&value, forTag: attribute.frameTag, index: 0) else { return nil }
            return value
        }
        return number.map { String(format: "%.9g", $0) }
    }

    /// The unit of the source's values, as the viewer settles it: the Rescale
    /// Type of its frame or of the dataset, and that of a CT that states none.
    private static func valueUnit(of dataset: IsiXDCMTKItem, frame: Int?, source: SecondaryCaptureExport.Source) -> String {
        let declared = characterSet(of: dataset)
        func type(_ item: IsiXDCMTKItem?) -> String? {
            let text = item?.string(forTag: 0x0028_1054).map { DICOMCharacterSet.decoded([UInt8](Data(bytes: $0, count: strlen($0))), declaring: declared) }
            return text?.isEmpty == false ? text : nil
        }
        func has(_ tag: UInt32) -> Bool {
            var number = 0.0
            return dataset.getFloat64(&number, forTag: tag, index: 0)
        }
        // Pixel Value Transformation Sequence.
        let stated = value(in: dataset, frame: frame) { type($0?.item(at: 0, ofSequence: 0x0028_9145)) } ?? type(dataset)
        let multiEnergy = dataset.string(forTag: 0x0018_9361).map { String(cString: $0).trimmingCharacters(in: .whitespaces).uppercased() }
        return PixelValueUnit.settled(stated: stated, of: .init(sopClassUID: source.sopClassUID, imageType: source.imageType,
                                                                statesRescale: has(0x0028_1052) && has(0x0028_1053), isMultiEnergy: multiEnergy == "YES"))
    }

    // MARK: - The study of the source

    /// The patient and the study the index has the source in, over what the
    /// source says when that is another patient or another study: after a
    /// unification or a merge of the index alone the files say what they were,
    /// and an image that repeated it would be filed apart from the image it was
    /// made from. A source of the same patient keeps its name as it was written,
    /// and so does one whose text cannot be in the character set the study's needs.
    static func putStudy(_ study: FiledStudy, into file: IsiXDCMTKFile, settings: ImportSettings) {
        let dataset = file.dataset, declared = characterSet(of: dataset)
        func text(_ tag: UInt32) -> String? {
            dataset.string(forTag: tag).map { DICOMCharacterSet.decoded([UInt8](Data(bytes: $0, count: strlen($0))), declaring: declared) }
        }
        let patient = PatientUIDRule.documentPatient(
            inFile: .init(name: text(0x0010_0010), patientID: text(0x0010_0020), birthDate: text(0x0010_0030)),
            ofStudy: .init(name: study.patientName, patientID: study.patientID, birthDate: study.dateOfBirth.map { DICOMDateTimeText.date($0) }),
            studyUID: study.patientUID, settings: settings)
        var values: [(tag: UInt32, text: String)] = []
        if let patient {
            values += [(0x0010_0010, patient.name ?? ""), (0x0010_0020, patient.patientID ?? ""), (0x0010_0030, patient.birthDate ?? "")]
        }
        if let studyUID = study.studyInstanceUID, !StudyMerge.isFile(ofStudy: text(0x0020_000d), inStudy: studyUID) {
            // What a merge that changes the files writes in them (StudyMerge.studyTags).
            values += [(0x0020_000d, studyUID), (0x0020_0010, study.studyID ?? ""), (0x0008_1030, study.studyDescription ?? "")]
        }
        if !values.isEmpty, !putTexts(values, into: file) { NSLog("DICOMExport: the image keeps the patient and the study of its source") }
    }

    // MARK: - Texts

    /// The Specific Character Set the dataset declares.
    private static func characterSet(of dataset: IsiXDCMTKItem) -> String? {
        dataset.string(forTag: 0x0008_0005).flatMap { NSString(cString: $0, encoding: String.Encoding.isoLatin1.rawValue) } as String?
    }

    /// Writes texts in the character set the dataset declares, any of its
    /// terms. When one of them does not fit there, the dataset is in UTF-8 and
    /// says so, its other texts converted, those of its sequences included.
    /// False, with nothing changed, when those cannot be converted.
    private static func putTexts(_ values: [(tag: UInt32, text: String)], into file: IsiXDCMTKFile) -> Bool {
        let dataset = file.dataset, declared = characterSet(of: dataset)
        let texts = DICOMCharacterSet.document(with: values.map { .ofStudy($0.text) }, ofFileDeclaring: declared)
        if let characterSet = texts.characterSet, characterSet != declared {
            // The file keeps its other texts: in UTF-8 they are converted, from what they are read in.
            let read = DICOMCharacterSet.declaration(forTextOfFileDeclaring: declared, isASCII: false) ?? ""
            if characterSet == "ISO_IR 192", read != characterSet {
                do {
                    try file.convertText(fromCharacterSet: read, to: characterSet)
                } catch {
                    NSLog("DICOMExport: the source's text in %@ was not converted to UTF-8: %@", read, error.localizedDescription)
                    return false
                }
            }
            _ = try? dataset.putString(characterSet, forTag: 0x0008_0005)
        }
        for (value, bytes) in zip(values, texts.values) {
            putText((bytes ?? []).map { CChar(bitPattern: $0) } + [0], dataset, value.tag)
        }
        return true
    }

    /// The Series Description, never empty when there is one: over a source
    /// whose own texts cannot be in the character set it needs, the ASCII
    /// closest to it.
    private static func putSeriesDescription(_ description: String, into file: IsiXDCMTKFile) {
        guard !putTexts([(0x0008_103e, description)], into: file) else { return }
        let ascii = DICOMCharacterSet.asciiVersion(of: description)
        let written = ascii.isEmpty ? "IsiX SC" : ascii
        NSLog("DICOMExport: the series is described in ASCII, as %@", written)
        putText(written, file.dataset, 0x0008_103e)
    }

    // MARK: - The image

    /// The image written over the file's dataset: the source's pixel module
    /// and multiframe groups gone, and its overlay planes when the image's
    /// pixels are not in the source's place, then the series, the image's
    /// attributes, its pixels and a new identity. `overDICOMSource`: the
    /// dataset is a source file's, rather than a header the export wrote.
    static func writeImage(into file: IsiXDCMTKFile, image: SecondaryCaptureExport.Image,
                           pixels: UnsafeMutablePointer<UInt8>, seriesUID: String?, seriesDescription: String?,
                           seriesNumber: Int32, instanceNumber: Int32, modalityAsSource: Bool, overDICOMSource: Bool, anatomyFrame: Int? = nil) {
        // First of all: it may change the character set of what is read below and written back.
        if let seriesDescription { putSeriesDescription(seriesDescription, into: file) }
        let dataset = file.dataset, meta = file.metaInfo
        var image = image, doseSamples: [UInt16]?
        // What the rules ask of the source, read before its groups go.
        var source = SecondaryCaptureExport.Source()
        if let modality = dataset.string(forTag: 0x0008_0060) { source.modality = String(cString: modality) }
        if let photometric = dataset.string(forTag: 0x0028_0004) { source.photometricInterpretation = String(cString: photometric) }
        var rows: UInt16 = 0, columns: UInt16 = 0
        if dataset.getUInt16(&rows, forTag: 0x0028_0010, index: 0) { source.rows = Int(rows) }
        if dataset.getUInt16(&columns, forTag: 0x0028_0011, index: 0) { source.columns = Int(columns) }
        if let orientation = dataset.string(forTag: 0x0020_0020) { source.patientOrientation = String(cString: orientation) }
        if let type = dataset.string(forTag: 0x0010_2210) {
            source.anatomicalOrientationType = String(cString: type)
            if source.anatomicalOrientationType?.trimmingCharacters(in: .whitespaces).uppercased() == "QUADRUPED" {
                source.anatomicalOrientation = quadrupedOrientation(dataset, frame: anatomyFrame)
            }
        }
        if let storage = dataset.string(forTag: 0x0008_0016) { source.sopClassUID = String(cString: storage) }
        for attribute in SecondaryCaptureExport.frameAttributes(of: source) {
            source.frameValues[attribute.tag] = value(of: attribute, in: dataset, frame: anatomyFrame)
        }
        if let bytes = dataset.stringArray(forTag: 0x0008_0008) { source.imageType = String(data: bytes, encoding: .isoLatin1) }
        if overDICOMSource {
            source.valueUnit = valueUnit(of: dataset, frame: anatomyFrame, source: source)
            let placement = SecondaryCaptureExport.placement { dataset.hasElement(forTag: $0, length: nil) }
            source.hasImagePosition = placement.position
            source.hasImageOrientation = placement.orientation
            var cosines = [Double](repeating: 0, count: 6)
            if dataset.getFloat64Values(&cosines, count: 6, forTag: 0x0020_0037) == 6 {
                source.imageOrientation = cosines.map { Float($0) }
            }
        }
        for tag in SecondaryCaptureExport.keptAttributes + SecondaryCaptureExport.radiographAttributes {
            // Every value as text, the signed short of the relationship's sign included.
            if let bytes = dataset.stringArray(forTag: tag), let value = String(data: bytes, encoding: .isoLatin1) {
                source.keptValues[tag] = value
            }
        }
        while let region = dataset.item(at: source.ultrasoundRegions.count, ofSequence: SecondaryCaptureExport.ultrasoundRegions) {
            source.ultrasoundRegions.append(SecondaryCaptureExport.ultrasoundScale { tag in
                region.stringArray(forTag: tag).flatMap { String(data: $0, encoding: .isoLatin1) }
            })
        }
        source.isDoseGrid = dataset.hasElement(forTag: SecondaryCaptureExport.doseGridScaling, length: nil)
        if SecondaryCaptureExport.keepsDoseGrid(image, modalityAsSource: modalityAsSource, source: source),
           let grid = SecondaryCaptureExport.doseGrid(image, samples: UnsafeRawBufferPointer(start: pixels, count: image.width * image.height * 2)) {
            (image, doseSamples) = grid
        }
        for group in SecondaryCaptureExport.groupsRemoved(image, source: source) {
            dataset.removeAllElements(ofGroup: group)
        }

        if let seriesUID { _ = try? dataset.putString(seriesUID, forTag: 0x0020_000e) }
        if seriesNumber != -1 { _ = try? dataset.putString(String(format: "%d", seriesNumber), forTag: 0x0020_0011) }

        for edit in SecondaryCaptureExport.imageEdits(image, instanceNumber: instanceNumber,
                                                      modalityAsSource: modalityAsSource, source: source) {
            switch edit {
            case .put(0x0028_0A04, let value):
                // Calibration descriptions were read as bytes in the source character set.
                putText((value as NSString).cString(using: String.Encoding.isoLatin1.rawValue), dataset, 0x0028_0A04)
            case .put(0x0028_1054, let unit):
                // A text in the character set of the file, unlike the other values.
                if !putTexts([(0x0028_1054, unit)], into: file) { putText(PixelValueUnit.unspecified, dataset, 0x0028_1054) }
            case .put(let tag, let value): _ = try? dataset.putString(value, forTag: tag)
            case .putMeta(let tag, let value): _ = try? meta.putString(value, forTag: tag)
            case .remove(let tag): dataset.removeElement(forTag: tag)
            }
        }

        // The regions of the source went with its rows and columns: those of the picture take their place.
        for region in SecondaryCaptureExport.ultrasoundItems(image, source: source) {
            guard let item = try? dataset.findOrCreateItem(at: -2, ofSequence: SecondaryCaptureExport.ultrasoundRegions) else { continue }
            for (tag, value) in region { _ = try? item.putString(value, forTag: tag) }
        }
        // Those of an image in place stay, with the scale the user calibrated them to.
        for (index, scale) in SecondaryCaptureExport.ultrasoundScaleEdits(image, source: source).enumerated() {
            let item = dataset.item(at: index, ofSequence: SecondaryCaptureExport.ultrasoundRegions)
            for (tag, value) in scale { _ = try? item?.putString(value, forTag: tag) }
        }

        // What is left of the source: its own pixels, which may be a volume, are gone unread.
        file.loadAllDataIntoMemory()
        let length = SecondaryCaptureExport.pixelDataLength(image)
        let bytes = doseSamples?.withUnsafeBytes { Data($0) }
            ?? Data(bytesNoCopy: UnsafeMutableRawPointer(pixels), count: length.words ? length.count * 2 : length.count, deallocator: .none)
        if length.words {
            _ = try? dataset.putUInt16Array(bytes, forTag: 0x7fe0_0010)
        } else {
            _ = try? dataset.putBytes(bytes, forTag: 0x7fe0_0010)
        }
        for tag in SecondaryCaptureExport.closingRemovals { dataset.removeElement(forTag: tag) }

        let instance = IsiXDCMTKFile.generateUID(root: .instance)
        _ = try? dataset.putString(instance, forTag: 0x0008_0018)
        _ = try? meta.putString(instance, forTag: 0x0002_0003)
    }
}
