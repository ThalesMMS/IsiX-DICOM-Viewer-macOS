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
import CoreData
import IsiXDatabase
import IsiXDICOMFile

/// The structured reports a study keeps: its annotations, its ROIs, its
/// windows state and its report. This file assembles them - which document,
/// which items, which header values from the image's file or from the study -
/// and DCMTK holds, reads and writes each document through the adapter
/// (IsiXDCMTKStructuredReport). The selectors are those of SRAnnotation.h.
@objc @implementation extension SRAnnotation {

    // MARK: - State

    final var horos_document = IsiXDCMTKStructuredReport()
    /// The image the report refers to, a DicomImage read by key: any object
    /// that answers those keys serves, as +archiveROIsAsDICOM: takes one.
    final var horos_image: NSObject? {
        get { horos_imageObject }
        set {
            horos_imageObject = newValue
            image = newValue as? DicomImage
        }
    }
    final var horos_imageObject: NSObject?
    /// The document is new: its series and instance UIDs are made when written.
    final var horos_newSR = false
    final var horos_seriesInstanceUID: String? {
        get { _seriesInstanceUID as String? }
        set { _seriesInstanceUID = newValue as NSString? }
    }
    final var horos_description: String? {
        get { _DICOMSRDescription as String? }
        set { _DICOMSRDescription = newValue as NSString? }
    }
    final var horos_seriesNumber: String? {
        get { _DICOMSeriesNumber as String? }
        set { _DICOMSeriesNumber = newValue as NSString? }
    }
    final var horos_reportURL: String? {
        get { _reportURL as String? }
        set { _reportURL = newValue as NSString? }
    }
    // NSData and NSDate: an @implementation cannot store the resilient Data and Date.
    final var horos_dataEncapsulated: NSData?
    final var horos_contentDate: NSDate?

    // The instance variables of the former Horos and OsiriX plugin SDK, each
    // with the type its header declared: a plugin reads and writes them at
    // the exported offset. With horos_newSR, horos_dataEncapsulated and
    // horos_contentDate above, the four strings are the report's state, read
    // through the accessors above. image is the image the report was made
    // for when it is a DicomImage, written with it and not read: the report
    // reads the object above by key. The document was DCMTK's C++ object,
    // which the adapter's document above stands for: nothing stands behind
    // it, and it is never released.
    final var _seriesInstanceUID: NSString?
    final var _DICOMSRDescription: NSString?
    final var _DICOMSeriesNumber: NSString?
    final var _reportURL: NSString?
    final var image: DicomImage?
    final unowned(unsafe) var document: AnyObject?
    // _rois is declared by an older copy of that header. The report keeps its
    // ROIs archived, in horos_dataEncapsulated: this is the array of them it
    // last archived or handed out, written there and not read.
    final var _rois: NSArray?

    /// What the report read back held, and the concept of its root, which
    /// names a web address: what is written over it is another version of it
    /// when one of them is another.
    final var horos_formerContents: NSData?
    final var horos_formerConcept: NSString?

    // MARK: - Reading a report file

    @objc(roiFromDICOM:)
    class func roi(fromDICOM path: String!) -> Data! {
        guard let path else { return nil }
        return IsiXDCMTKStructuredReport.archivedData(ofFileAtPath: path)
    }

    /// All the ROIs of an image are archived as one array. The report is made
    /// with what it needs of them before the archive is added. Answers `path`,
    /// or nil when the report was not written.
    @objc(archiveROIsAsDICOM:toPath:forImage:)
    class func archiveROIs(asDICOM rois: [Any]!, toPath path: String!, forImage image: Any!) -> String! {
        // A report that a merge of the database alone brought still says it is of the study that is gone,
        // which indexing it would bring back.
        guard path == nil || StudyMergeContents.archiveFile(path, ofStudyWithUID: (image as? DicomImage)?.series?.study?.studyInstanceUID) != nil else {
            NSLog("***** ROI SR not written: the file could not be given the UID of its study")
            return nil
        }
        // The image is only kept by the initializer and read by key when the
        // report is written; it is set apart so that any object serves.
        let sr = SRAnnotation(rois: rois, path: path, forImage: nil)
        sr?.horos_image = image as? NSObject
        let study = (image as? NSObject)?.value(forKeyPath: "series.study") as? NSObject
        let roiSRSeries = study?.perform(NSSelectorFromString("roiSRSeries"))?.takeUnretainedValue() as? NSObject
        if let seriesInstanceUID = roiSRSeries?.value(forKey: "seriesDICOMUID") as? String {
            sr?.setSeriesInstanceUID(seriesInstanceUID)
        }
        return sr?.writeToFile(atPath: path) == true ? path : nil
    }

    @objc(getImageRefSOPInstanceUID:)
    class func getImageRefSOPInstanceUID(_ path: String!) -> String! {
        let document = IsiXDCMTKStructuredReport()
        guard let path, FileManager.default.fileExists(atPath: path) else { return nil }
        var loaded: ObjCBool = false
        _ = document.readFile(atPath: path, loaded: &loaded, encapsulatedDocument: nil)
        guard loaded.boolValue else { return nil }
        let instanceNumber = formattedCString(document.value(of: .instanceNumber)).intValue
        guard let reference = document.referencedInstanceOfItem(withCode: "IHE.10", scheme: "99HUG",
                                                                meaning: "Image Reference") else { return nil }
        let result = formattedCString(reference)
        return result.length > 0 ? result.appendingFormat("-%d", instanceNumber) as String : nil
    }

    @objc(getReportFilenameFromSR:)
    class func getReportFilename(fromSR path: String!) -> String! {
        let document = IsiXDCMTKStructuredReport()
        guard let path, FileManager.default.fileExists(atPath: path) else { return nil }
        var loaded: ObjCBool = false
        _ = document.readFile(atPath: path, loaded: &loaded, encapsulatedDocument: nil)
        guard loaded.boolValue else { return nil }
        let accessionNumber = formattedCString(document.value(of: .accessionNumber))
        let studyInstanceUID = formattedCString(document.value(of: .studyInstanceUID))
        let patientName = formattedCString(document.value(of: .patientName))
        let patientID = formattedCString(document.value(of: .patientID))
        let patientDOB = formattedCString(document.value(of: .patientBirthDate))
        let record = NSMutableDictionary(dictionary: ["patientName": patientName, "accessionNumber": accessionNumber,
                                                      "patientID": patientID, "studyInstanceUID": studyInstanceUID])
        if let birthDate = DICOMDateTimeText.parseDate(patientDOB as String) {
            record["patientBirthDate"] = birthDate
        }
        return DicomFile.patientUID(record)
    }

    // MARK: - Initializers

    override init() {
        super.init()
        horos_document.createNewDocument(.comprehensive)
        horos_document.addRootContainer(withCode: "1", scheme: "99HUG", meaning: "Annotations")
        horos_newSR = true
    }

    @objc(initWithDictionary:path:forImage:)
    init!(dictionary dict: [AnyHashable: Any]!, path: String!, for im: DicomImage!) {
        super.init()
        horos_description = "OsiriX Annotations SR"
        horos_seriesNumber = "5004"
        reuseOrCreateDocument(path)
        horos_document.addRootContainer(withCode: "1", scheme: "99HUG", meaning: "Annotations")
        horos_document.addText(withCode: "CODE_01", scheme: offisCodingScheme, meaning: "Description",
                               value: dict.map { String(format: "%@", $0 as NSDictionary) } ?? "(null)")
        horos_image = im
        if let dict {
            horos_dataEncapsulated = (try? PropertyListSerialization.data(fromPropertyList: dict as NSDictionary,
                                                                         format: .xml, options: 0)) as NSData?
        }
    }

    @objc(initWithWindowsState:path:forImage:)
    init!(windowsState dict: Data!, path: String!, for im: DicomImage!) {
        super.init()
        horos_description = "OsiriX WindowsState SR"
        horos_seriesNumber = "5006"
        reuseOrCreateDocument(path)
        horos_document.addRootContainer(withCode: "1", scheme: "99HUG", meaning: "Windows State")
        // The layout itself stays in the encapsulated document. A TEXT item
        // requires a nonempty value, independent of the saved layout's name.
        horos_document.addText(withCode: "CODE_01", scheme: offisCodingScheme, meaning: "Description",
                               value: "Saved viewer layout")
        horos_image = im
        horos_dataEncapsulated = dict as NSData?
    }

    @objc(initWithFileReport:path:forImage:contentDate:)
    init!(fileReport file: String!, path: String!, for im: DicomImage!, contentDate d: Date!) {
        super.init()
        horos_description = "OsiriX Report SR"
        horos_seriesNumber = "5003"
        if let file {
            horos_dataEncapsulated = NSData(contentsOfFile: file)
            horos_contentDate = d as NSDate?
        }
        reuseOrCreateDocument(path)
        let fileExtension = (file as NSString?)?.pathExtension ?? "(null)"
        horos_document.addRootContainer(withCode: "1", scheme: "99HUG",
                                        meaning: "Study Report - \(fileExtension) File Format")
        horos_image = im
    }

    @objc(initWithROIs:path:forImage:)
    init!(rois ROIs: [Any]!, path: String!, forImage im: NSManagedObject!) {
        super.init()
        horos_description = "OsiriX ROI SR"
        horos_seriesNumber = "5002"
        reuseOrCreateDocument(path)
        horos_document.addRootContainer(withCode: "1", scheme: "99HUG", meaning: "ROI Annotations")
        horos_image = im
        addROIs(ROIs)
    }

    @objc(initWithContentsOfFile:)
    init!(contentsOfFile path: String!) {
        guard let path else {
            N2LogStackTraceMessage("SRAnnotation initWithContentsOfFile, path == nil")
            return nil
        }
        super.init()
        guard FileManager.default.fileExists(atPath: path) else { return }
        var encapsulated: NSData?
        _ = horos_document.readFile(atPath: path, loaded: nil, encapsulatedDocument: &encapsulated)
        if let encapsulated {
            // What the former @try around the copy of the bytes logged.
            if let exception = HorosObjCException.caught({ self.horos_dataEncapsulated = encapsulated }) {
                NSLog("******* SRAnnotation exception: %@", exception.description)
            }
        }
        let meaning = horos_document.currentConceptMeaning as NSString?
        let prefix = "URL:"
        horos_reportURL = meaning?.hasPrefix(prefix) == true ? meaning?.substring(from: (prefix as NSString).length) : nil
    }

    @objc(initWithURLReport:path:forImage:)
    init!(urlReport s: String!, path: String!, for im: DicomImage!) {
        super.init()
        horos_description = "OsiriX Report SR"
        horos_seriesNumber = "5003"
        horos_contentDate = NSDate()
        reuseOrCreateDocument(path)
        horos_document.addRootContainer(withCode: "1", scheme: "99HUG", meaning: "URL:" + (s ?? "(null)"))
        horos_image = im
    }

    /// The report already at `path` keeps its series with its tree emptied; a
    /// missing or unreadable one is replaced by a new Basic Text document.
    final func reuseOrCreateDocument(_ path: String?) {
        horos_newSR = false
        var read = true
        if let path, FileManager.default.fileExists(atPath: path) {
            var contents: NSData?
            read = horos_document.readFile(atPath: path, loaded: nil, encapsulatedDocument: &contents)
            if read {
                horos_formerContents = contents
                horos_formerConcept = horos_document.currentConceptMeaning as NSString?
                horos_document.clearTree()
            }
        }
        if !(path.map { FileManager.default.fileExists(atPath: $0) } ?? false) || !read {
            horos_newSR = true
            horos_document.createNewDocument(.basicText)
        }
    }

    // MARK: - Contents

    func dataEncapsulated() -> Data! { horos_dataEncapsulated as Data? }

    func reportURL() -> String! { horos_reportURL }

    func annotations() -> [AnyHashable: Any]! {
        // A file that does not exist yet, as a study's before its first
        // archive, has none: the deserializer raises when it is given no data.
        guard let data = horos_dataEncapsulated as Data? else { return nil }
        var dict: [AnyHashable: Any]?
        if let exception = HorosObjCException.caught({
            dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [AnyHashable: Any]
        }) {
            _N2LogExceptionImpl(exception, true, "-[SRAnnotation annotations]")
        }
        return dict
    }

    // MARK: - ROIs

    @objc(addROIs:)
    func addROIs(_ someROIs: [Any]!) {
        // Compatibility: the encapsulated ROI payload is the released
        // typedstream format. Changing this writer alone would make these
        // reports unreadable to existing clients.
        if horos_dataEncapsulated == nil {
            horos_dataEncapsulated = typedStreamArchive(NSArray())
        }
        // An archive that is refused or unreadable holds no ROI to keep.
        let preExistingROIs = RestrictedUnarchiver.unarchiveROIs(with: horos_dataEncapsulated as Data?) ?? NSArray()
        let all = preExistingROIs.addingObjects(from: someROIs ?? []) as NSArray
        horos_dataEncapsulated = typedStreamArchive(all)
        _rois = all
    }

    @objc(ROIs)
    func rois() -> [Any]! {
        let unarchived = RestrictedUnarchiver.unarchiveROIs(with: horos_dataEncapsulated as Data?)
        _rois = unarchived
        return unarchived as? [Any]
    }

    // MARK: - Writing

    @objc(writeToFileAtPath:)
    func writeToFile(atPath path: String!) -> Bool {
        let document = horos_document
        let image = horos_image
        let study = image?.value(forKeyPath: "series.study") as? NSObject
        func ofStudy(_ key: String) -> String? { study?.value(forKey: key) as? String }

        // A report read back keeps its series, and its instance UID while it says the same. With
        // another content it is another instance, as DICOM asks: a node that has the version
        // sent before keeps that one, and answers that all is well, when it is sent the same UID.
        if !horos_newSR, OwnReportKind(seriesDescription: horos_description)?.renewsInstance == true,
           !OwnReportLineage.isSame(horos_dataEncapsulated as Data?, asStored: horos_formerContents as Data?) || document.currentConceptMeaning as NSString? != horos_formerConcept {
            do {
                try document.reviseInstance()
            } catch {
                NSLog("***** DICOM SR not written: no new instance of it could be made: %@", (error as NSError).userInfo[IsiXDCMTKConditionTextKey] as? String ?? error.localizedDescription)
                return false
            }
        }
        if horos_newSR {
            // Without the study's own UID the report would be filed as a study of its own.
            let studyUID = study?.value(forKey: "studyInstanceUID") as? NSString
            guard let studyUID, studyUID.length > 0 else {
                NSLog("***** DICOM SR not written: the study has no StudyInstanceUID")
                return false
            }
            do {
                try document.createNewSeries(inStudy: studyUID as String)
            } catch {
                let text = (error as NSError).userInfo[IsiXDCMTKConditionTextKey] as? String ?? error.localizedDescription
                NSLog("***** DICOM SR not written: the study's StudyInstanceUID was refused: %@", text)
                return false
            }
        }

        let frameID = image?.value(forKey: "frameID")
        document.setValue(NSNumber(value: intValue(frameID)).stringValue, of: .instanceNumber)

        /// Sets a text. DCMTK checks the identifiers that are plain ASCII, as it always has; it
        /// would refuse other characters, as it does in the names.
        func set(_ value: [UInt8], of field: IsiXDCMTKReportField) {
            let identifiers: [IsiXDCMTKReportField] = [.patientID, .studyID, .accessionNumber]
            let isChecked = identifiers.contains(field) && value.allSatisfy { $0 < 0x80 && $0 != 0x1B }
            let text = value.map { CChar(bitPattern: $0) } + [0]
            _ = isChecked ? document.setValue(text, of: field) : document.setUncheckedValue(text, of: field)
        }

        // The original patient's name, from the file of the image referred
        // to. That file can be unreadable at this moment - being rewritten,
        // for one - and the report then took no patient and no series
        // description, and was filed as a study of its own: the study's own
        // values are used instead.
        var namedFromFile = false
        var birthDateInFile: String?
        if let completePath = image?.value(forKey: "completePath") as? String,
           FileManager.default.fileExists(atPath: completePath),
           let file = try? IsiXDCMTKFile.file(atPath: completePath) {
            namedFromFile = true
            let dataset = file.dataset
            let characterSet = dataset.string(forTag: 0x0008_0005)
                .flatMap { NSString(cString: $0, encoding: String.Encoding.isoLatin1.rawValue) } as String?
            birthDateInFile = dataset.string(forTag: 0x0010_0030).map { String(cString: $0) }
            /// The bytes of the file: the report has them as they are, so that it is of the same patient.
            func copied(forTag tag: UInt32) -> DICOMCharacterSet.DocumentText? {
                dataset.string(forTag: tag).map { .ofFile([UInt8](Data(bytes: $0, count: strlen($0)))) }
            }
            func own(_ text: String?) -> DICOMCharacterSet.DocumentText? { text.flatMap { $0.isEmpty ? nil : .ofStudy($0) } }
            /// What the study has, in the bytes of the file when `read` makes the same of them.
            func filed(_ text: String?, tag: UInt32, read: ([UInt8]) -> String?) -> DICOMCharacterSet.DocumentText? {
                if let text, case .ofFile(let bytes)? = copied(forTag: tag), read(bytes) == text { return .ofFile(bytes) }
                return text.map { .ofStudy($0) }
            }
            func decoded(_ bytes: [UInt8]) -> String? { DICOMCharacterSet.decoded(bytes, declaring: characterSet) }
            // The patient, as the file has it: the name with its components. After a
            // unification or a merge of the index alone the file is of the patient the
            // study was of, and the report would be filed apart from the study.
            var patientName = copied(forTag: 0x0010_0010)
            let nameInFile: String? = if case .ofFile(let bytes)? = patientName { decoded(bytes) } else { nil }
            let patientUID = ofStudy("patientUID"), birthDate = PatientUIDRule.documentBirthDate(inFile: birthDateInFile, studyUID: patientUID) { nil }
            let storedName = (study as? NSManagedObject).map(FiledStudy.init)?.patientName ?? ofStudy("name")
            if let patient = PatientUIDRule.documentPatient(inFile: .init(name: nameInFile, patientID: ofStudy("patientID"), birthDate: birthDate),
                                                            ofStudy: .init(name: storedName, patientID: ofStudy("patientID"), birthDate: nil),
                                                            studyUID: patientUID, settings: DicomFile.currentImportSettings()) {
                patientName = .ofStudy(patient.name ?? "")
                birthDateInFile = nil
            }
            // An image that a merge of the index alone brought says in its file what
            // the study it came from was: the report would rename the one it is in.
            let isOfStudy = StudyMerge.isFile(ofStudy: dataset.string(forTag: 0x0020_000D).map { String(cString: $0) },
                                              inStudy: ofStudy("studyInstanceUID"))
            let fields: [(IsiXDCMTKReportField, DICOMCharacterSet.DocumentText?)] = [
                (.patientName, patientName),
                (.referringPhysicianName, isOfStudy ? copied(forTag: 0x0008_0090) : own(ofStudy("referringPhysician"))),
                (.studyDescription, isOfStudy ? copied(forTag: 0x0008_1030) : own(ofStudy("studyName"))),
                (.seriesDescription, own(horos_description)),
                (.patientID, filed(ofStudy("patientID") ?? "", tag: 0x0010_0020, read: decoded)),
                // The import reads the Study ID as ASCII, whatever the file declares.
                (.studyID, filed(ofStudy("id"), tag: 0x0020_0010) {
                    NSString(cString: $0.map { CChar(bitPattern: $0) } + [0], encoding: String.Encoding.ascii.rawValue) as String?
                }),
                (.accessionNumber, filed(ofStudy("accessionNumber"), tag: 0x0008_0050, read: decoded)),
            ]
            let texts = DICOMCharacterSet.document(with: fields.map(\.1), ofFileDeclaring: characterSet)
            // Before the texts: the values set after it are checked against it.
            if let declared = texts.characterSet { document.setUncheckedValue((declared as NSString).utf8String, of: .specificCharacterSet) }
            for case let (field, value?) in zip(fields.map(\.0), texts.values) { set(value, of: field) }
            withExtendedLifetime(file) {}
        }
        if !namedFromFile {
            document.setValue("ISO_IR 192", of: .specificCharacterSet) // UTF-8
            if let name = study?.value(forKey: "name") as? NSString { document.setUncheckedValue(name.utf8String, of: .patientName) }
            if let referring = ofStudy("referringPhysician") as NSString? {
                document.setUncheckedValue(referring.utf8String, of: .referringPhysicianName)
            }
            if let description = horos_description { document.setValue(description, of: .seriesDescription) }
            if let studyName = ofStudy("studyName") as NSString? {
                document.setUncheckedValue(studyName.utf8String, of: .studyDescription)
            }
            for (field, key) in [(IsiXDCMTKReportField.patientID, "patientID"), (.studyID, "id"), (.accessionNumber, "accessionNumber")] {
                if let text = ofStudy(key) { set(Array(text.utf8), of: field) }
            }
        }

        // The day of birth the study is filed under: the one the file states,
        // when it is of the study's patient, else the one the study's patient
        // identifier keeps, or none, also over that of an earlier version. The
        // study's own date is an instant, midnight where the computer was
        // at the import; read further west it is the day before, and the
        // report, with another patient than its study, was filed as a study
        // of its own.
        let birthDate = PatientUIDRule.documentBirthDate(inFile: birthDateInFile, studyUID: study?.value(forKey: "patientUID") as? String) { nil } ?? ""
        document.setValue((birthDate as NSString).utf8String, of: .patientBirthDate)
        if let sex = study?.value(forKey: "patientSex") as? NSString { document.setValue(sex.utf8String, of: .patientSex) }
        document.setValue("IsiX DICOM Viewer", of: .manufacturer)
        if let seriesNumber = horos_seriesNumber { document.setValue(seriesNumber, of: .seriesNumber) }

        // Of two versions neither of which takes the place of the other, as those
        // two computers made of one, this tells the later. The content date of a
        // report is that of its document, not of the version.
        let now = Date()
        document.setVersionDate(DICOMDateTimeText.date(now), time: DICOMDateTimeText.time(now, fraction: true),
                                timezoneOffset: OwnReportVersion.timezoneOffset(at: now))
        if let contentDate = horos_contentDate as Date? {
            // In the time zone the header states, that of now: a report's document
            // of before the clocks changed was modified in another one.
            let zone = TimeZone(secondsFromGMT: NSTimeZone.default.secondsFromGMT(for: now)) ?? NSTimeZone.default
            document.setValue(DICOMDateTimeText.date(contentDate, timeZone: zone), of: .contentDate)
            document.setValue(DICOMDateTimeText.time(contentDate, fraction: horos_description != "OsiriX Report SR", timeZone: zone), of: .contentTime)
        } else if horos_description != "OsiriX Report SR" {
            document.setValue(DICOMDateTimeText.date(now), of: .contentDate)
            document.setValue(DICOMDateTimeText.time(now, fraction: true), of: .contentTime)
        } else if (horos_dataEncapsulated?.length ?? 0) > 0 {
            NSLog("********** no date for Report SR ?")
        }

        // The image reference, when the image has both UIDs: an empty one
        // made an invalid content item, and the report could not be read back.
        let referencedClass = image?.value(forKeyPath: "series.seriesSOPClassUID") as? NSString
        let referencedInstance = image?.value(forKey: "sopInstanceUID") as? NSString
        if let referencedClass, let referencedInstance, referencedClass.length > 0, referencedInstance.length > 0 {
            document.addImageReference(withCode: "IHE.10", scheme: "99HUG", meaning: "Image Reference",
                                       sopClass: referencedClass as String, instance: referencedInstance as String,
                                       frames: (frameID as? NSNumber)?.stringValue)
        } else {
            NSLog("---- SR: no image of the study with both UIDs to refer to; written without an image reference")
        }

        do {
            try document.prepareFile(withEncapsulatedDocument: horos_dataEncapsulated as Data?,
                                     seriesInstanceUID: horos_seriesInstanceUID)
        } catch {
            return false
        }
        return document.writePreparedFileAtomically(toPath: path)
    }

    // MARK: - Identity

    func seriesInstanceUID() -> String! {
        if horos_seriesInstanceUID == nil {
            horos_seriesInstanceUID = String(data: horos_document.value(of: .seriesInstanceUID), encoding: .utf8)
        }
        return horos_seriesInstanceUID
    }

    func setSeriesInstanceUID(_ seriesInstanceUID: String!) {
        horos_seriesInstanceUID = seriesInstanceUID
    }

    func sopInstanceUID() -> String! { String(data: horos_document.value(of: .sopInstanceUID), encoding: .utf8) }

    func sopClassUID() -> String! { String(data: horos_document.value(of: .sopClassUID), encoding: .utf8) }

    func seriesDescription() -> String! { String(data: horos_document.value(of: .seriesDescription), encoding: .utf8) }

    func seriesNumber() -> String! { String(data: horos_document.value(of: .seriesNumber), encoding: .utf8) }
}

// MARK: - Versions

extension SRAnnotation {
    /// When the version of the report in the file at `path` was written, as
    /// its header says; nil when the file cannot be read.
    @nonobjc static func version(ofFileAtPath path: String) -> OwnReportVersion? {
        guard let file = try? IsiXDCMTKFile.file(atPath: path) else { return nil }
        let dataset = file.dataset
        func text(_ tag: UInt32) -> String? { dataset.string(forTag: tag).map { String(cString: $0) } }
        return withExtendedLifetime(file) {
            OwnReportVersion(creationDate: text(0x0008_0012), creationTime: text(0x0008_0013),
                             contentDate: text(0x0008_0023), contentTime: text(0x0008_0033), timezoneOffset: text(0x0008_0201))
        }
    }

    /// Which instance of a report the file at `path` is, and which ones it takes
    /// the place of; nil when the file cannot be read.
    @nonobjc static func lineage(ofFileAtPath path: String) -> OwnReportLineage? {
        guard let file = try? IsiXDCMTKFile.file(atPath: path) else { return nil }
        return withExtendedLifetime(file) {
            func text(_ item: IsiXDCMTKItem, _ tag: UInt32) -> String? { item.string(forTag: tag).map { String(cString: $0) } }
            func items(_ item: IsiXDCMTKItem, _ sequence: UInt32) -> [IsiXDCMTKItem] {
                var found: [IsiXDCMTKItem] = []
                while let next = item.item(at: found.count, ofSequence: sequence) { found.append(next) }
                return found
            }
            // Predecessor Documents, its series and their instances.
            let replaced = items(file.dataset, 0x0040_A360).flatMap { items($0, 0x0008_1115) }.flatMap { items($0, 0x0008_1199) }
                .compactMap { text($0, 0x0008_1155) }
            return text(file.dataset, 0x0008_0018).map { OwnReportLineage(instance: $0, replaced: replaced) }
        }
    }

    /// Whether two report files carry the same document. A report that is a
    /// link carries none, and only an identical file is the same.
    @nonobjc static func haveSameDocument(_ path: String, _ other: String) -> Bool {
        if FileManager.default.contentsEqual(atPath: path, andPath: other) { return true }
        guard let document = roi(fromDICOM: path) else { return false }
        return document == roi(fromDICOM: other)
    }
}

// MARK: - Helpers

/// The coding scheme DCMTK names for its own codes (OFFIS_CODING_SCHEME_DESIGNATOR).
private let offisCodingScheme = "99_OFFIS_DCMTK"

/// The bytes of a C string as `[NSString stringWithFormat:@"%s", ...]` reads them.
private func formattedCString(_ data: Data) -> NSString {
    var bytes = [UInt8](data)
    bytes.append(0)
    return bytes.withUnsafeBufferPointer { buffer in
        buffer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
            NSString(format: "%s", $0)
        }
    }
}

/// `[value intValue]`: 0 for nil.
private func intValue(_ value: Any?) -> Int32 {
    guard let value = value as AnyObject? else { return 0 }
    return (value.value(forKey: "intValue") as? NSNumber)?.int32Value ?? 0
}

/// The typedstream archive (NSArchiver) of `root`, which the ROI reports have
/// always carried.
private func typedStreamArchive(_ root: NSArray) -> NSData? {
    let archiver = NSClassFromString("NSArchiver") as AnyObject
    return archiver.perform(NSSelectorFromString("archivedDataWithRootObject:"), with: root)?
        .takeUnretainedValue() as? NSData
}
