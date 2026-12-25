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

import CoreGraphics
import Foundation
import IsiXDatabase
import IsiXDICOMDataset
import IsiXDICOMFile
import IsiXPreferences

/// Indexes the validated report's DICOM PDF and says whether it went into
/// `study`; a file on disk is not that, an import can refuse it or file it
/// elsewhere, as in another study with the same Study Instance UID when the
/// patient it says is not the one the study is filed under.
private func addValidatedReport(_ database: DicomDatabase?, _ path: String, _ study: DicomStudy) -> Bool {
    var indexed = false
    N2ManagedObjectContextPerformAndWait(database?.managedObjectContext) {
        guard let database, let context = database.managedObjectContext else { return }
        let added = DatabaseIngest.process.index([path], preset: .generated, in: database) ?? []
        indexed = added.contains { item in
            guard let objectID = item as? NSManagedObjectID,
                  let image = (try? context.existingObject(with: objectID)) as? DicomImage else { return false }
            return image.series?.study?.objectID.uriRepresentation() == study.objectID.uriRepresentation()
        }
    }
    return indexed
}

/// Why a study's report could not be converted to PDF, encapsulated in DICOM
/// or archived, or its windows state archived, as a DICOM SR: the failure the
/// code names, where the former code raised an NSGenericException (or the
/// exception named) with that reason, or an exception an Objective-C callee
/// (the ODT conversion, DCMTK, Core Data) raised. A document is made on the
/// thread that asks for it, and an exception is not changed once raised, hence
/// the unchecked conformance.
enum StudyDocumentError: Error, @unchecked Sendable, CustomStringConvertible {
    case failed(String)
    case named(NSExceptionName, String)
    case raised(NSException)

    /// The exception the code raised before its failures were thrown: what an
    /// Objective-C caller receives, and what the callers log and tell.
    var exception: NSException {
        switch self {
        case .failed(let reason):
            return NSException(name: .genericException, reason: reason, userInfo: nil)
        case .named(let name, let reason):
            return NSException(name: name, reason: reason, userInfo: nil)
        case .raised(let exception):
            return exception
        }
    }

    var description: String { exception.description }

    /// The exception of a failure a conversion threw, or one made of another error.
    static func exception(of error: Error) -> NSException {
        return (error as? StudyDocumentError)?.exception
            ?? NSException(name: .genericException, reason: (error as NSError).localizedDescription, userInfo: nil)
    }

    /// A conversion or an archive called from Objective-C, as a plugin may
    /// call it: its failure reaches the caller as the exception the code raised
    /// before it threw.
    static func raisingForObjectiveC<T>(_ conversion: () throws -> T) -> T {
        do {
            return try conversion()
        } catch {
            exception(of: error).raise()
            fatalError("an exception was raised")
        }
    }
}

/// The DicomStudy (Report) category, in Swift: the selectors and
/// <Horos/DicomStudy+Report.h> are those of the former category. The ODT
/// conversion stays Objective-C, in DicomStudy+Report+CAPI.m.
///
/// The conversions throw StudyDocumentError to Swift; each selector of the
/// former category raises its failure as an NSException, as before.
public extension DicomStudy {

    /// Whether the report SR of the study holds a document or a web address:
    /// that of a report the user deleted is empty. One that cannot be read is
    /// not known to be, and is not taken for that of a deleted report.
    @nonobjc var hasArchivedReport: Bool {
        guard let path = reportImage()?.completePath(), FileManager.default.fileExists(atPath: path) else { return false }
        guard (try? IsiXDCMTKStructuredReportReader.canReadReport(atPath: path)) != nil else { return true }
        let archive = SRAnnotation(contentsOfFile: path)
        return !(archive?.dataEncapsulated() ?? Data()).isEmpty || !(archive?.reportURL() ?? "").isEmpty
    }

    /// Whether the report SR at `path` holds the document the study has. The
    /// archives of one document differ: each says when the document was read.
    @nonobjc internal func isReportArchived(at path: String?) -> Bool {
        let extracted: String? = DicomDatabase.extractReportSR(path, contentDate: nil, error: nil)
        guard let extracted, extracted.hasPrefix("/") else { return false }
        defer {
            try? FileManager.default.removeItem(atPath: extracted)
            HorosCleanReportExtractionParent(extracted)
        }
        return HorosReportsHaveSameContents(reportURL, extracted)
    }

    /// Writes the document at `file` in a report SR of its own beside the one the
    /// study has, which stays as it is: two people changed the report, and this
    /// version takes the place of no other. It is the later one, and so the
    /// report of the study from here on; a shared database sends it to its
    /// server. Answers whether it was written and indexed. On the main thread.
    @nonobjc internal func archiveAsAnotherReport(_ file: String) -> Bool {
        guard let database = BrowserDatabaseSource.process.database(of: self) else { return false }
        let folder: String = FileManager.default.tmpDirectoryPathInTmp()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let zipped = (folder as NSString).appendingPathComponent("report.zip")
        BrowserController.encryptFileOrFolder(file, inZIPFile: zipped, password: nil, deleteSource: false, showGUI: false)
        guard FileManager.default.fileExists(atPath: zipped) else { return false }
        let latest: Date? = self.reportImage()?.date
        let date = AnnotationsSRSuccession.contentDate(writtenAt: Date(), over: latest)
        let indexed: Void? = GeneratedSeriesImport.process.add(into: database, writing: { path in
            SRAnnotation(fileReport: zipped, path: path, for: self.archivedSRReferenceImage(), contentDate: date)?.writeToFile(atPath: path) == true ? path : nil
        }, indexing: { path, database in
            // A copy of the document, which stays the study's.
            ReportArchiveIndexing.indexing(path) {
                N2ManagedObjectContextPerformAndWait(database.managedObjectContext) {
                    _ = DatabaseIngest.process.index([path], preset: .generated, in: database)
                }
            }
        })
        return indexed != nil
    }

    /// The reports whose archive failed and the user was told of, by study.
    @nonobjc private static let reportsToldNotArchived = StudyArchiveGate()

    /// Tells the user, once for each report, that it could not be archived: the
    /// archive is tried again each time the application becomes active. One that
    /// was archived since is told again if it fails again.
    @nonobjc internal func tellReportArchive(failed: Bool) {
        let row = objectID.uriRepresentation()
        guard failed else { return Self.reportsToldNotArchived.leave(row) }
        guard Self.reportsToldNotArchived.enter(row) else { return }
        let message = NSLocalizedString("The report could not be copied into the exam as a DICOM SR. Sent or exported, the exam goes without the latest version of the report. The report itself was not changed.", comment: "Notification: the DICOM SR of a report could not be written")
        PreferencesSource.process.processGraph.userNotifications.post(title: NSLocalizedString("Report Error", comment: ""),
                                                                       description: "\(name ?? ""): \(message)", name: "reportArchive")
    }

    /// The rows of ROI reports of one image, without those whose place another
    /// of them takes. A node, or an import by an earlier version of the app,
    /// can leave a study with several versions of one report: together they
    /// would bring back the ROIs deleted from the first to the last.
    @nonobjc internal func withoutReplacedReports(_ rows: [Any]) -> [Any] {
        let versions = rows.map { row -> OwnReportLineage? in
            guard let path = (row as? DicomImage)?.completePathResolved() else { return nil }
            return SRAnnotation.lineage(ofFileAtPath: path)
        }
        let replaced = OwnReportLineage.replaced(among: versions)
        return rows.indices.filter { !replaced.contains($0) }.map { rows[$0] }
    }

    /// Gives the row of a report the SOP Instance UID its file has, once another
    /// version was written over it without indexing it.
    @nonobjc internal func takeInstance(ofReport row: Any?) {
        guard let image = row as? DicomImage, let path = image.completePathResolved(),
              let instance = SRAnnotation.lineage(ofFileAtPath: path)?.instance, image.sopInstanceUID() != instance else { return }
        image.setSopInstanceUID(instance)
    }

    /// The former +_runAppleScriptAtPath:withArguments:.
    @objc(_runAppleScriptAtPath:withArguments:)
    @discardableResult
    class func _runAppleScript(atPath path: String!, withArguments args: NSArray!) -> Any! {
        return StudyDocumentError.raisingForObjectiveC { try runAppleScript(atPath: path, withArguments: args as? [Any]) }
    }

    /// Runs the AppleScript at `path` with `args`; its result.
    @nonobjc
    @discardableResult
    class func runAppleScript(atPath path: String?, withArguments args: [Any]?) throws -> Any? {
        var errs: NSDictionary? = nil

        guard let path = path else {
            throw StudyDocumentError.failed("NULL script path")
        }

        let source: NSString
        do {
            source = try NSString(contentsOfFile: path, usedEncoding: nil)
        } catch {
            throw StudyDocumentError.failed((error as NSError).localizedDescription)
        }

        guard let script = NSAppleScript(source: source as String) else {
            throw StudyDocumentError.failed("Invalid script source")
        }

        let r = script.run(withArguments: args as NSArray?, error: &errs)
        if let errs = errs {
            throw StudyDocumentError.failed(String(format: "%@", errs))
        }

        return r
    }

    @objc(transformReportAtPath:toPdfAtPath:)
    class func transformReport(atPath reportPath: String!, toPdfAtPath outPdfPath: String!) {
        StudyDocumentError.raisingForObjectiveC { try convertReport(atPath: reportPath, toPdfAtPath: outPdfPath) }
    }

    /// Converts the report at `reportPath` to a PDF at `outPdfPath`, by its
    /// kind: ODT through LibreOffice, RTF drawn here, Pages and Word through
    /// their applications. A missing or empty PDF is a failure.
    @nonobjc
    class func convertReport(atPath reportPath: String?, toPdfAtPath outPdfPath: String?) throws {
        guard let source = reportPath, !source.isEmpty, let output = outPdfPath, !output.isEmpty else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let original = URL(fileURLWithPath: source).resolvingSymlinksInPath()
        let destination = URL(fileURLWithPath: output)
        let resolved = destination.resolvingSymlinksInPath().path
        guard resolved != original.path, !resolved.hasPrefix(original.path + "/") else {
            if original.pathExtension.lowercased() == "pdf", resolved == original.path,
               let pdf = CGPDFDocument(original as CFURL), pdf.numberOfPages > 0 { return }
            throw CocoaError(.fileWriteInvalidFileName)
        }
        _ = try ExportPublication.writeFile(at: destination) { draft in
            try self.renderReport(atPath: source, toPdfAtPath: draft.path)
            return true
        }
    }

    @nonobjc
    private class func renderReport(atPath reportPath: String?, toPdfAtPath outPdfPath: String?) throws {
        let reportExtension = ((reportPath as NSString?)?.pathExtension as NSString?)?.lowercased as NSString?
        func extensionIs(_ name: String) -> Bool {
            reportExtension?.isEqual(to: name) ?? false
        }

        if extensionIs("pdf"), let reportPath, let outPdfPath {
            try Data(contentsOf: URL(fileURLWithPath: reportPath)).write(to: URL(fileURLWithPath: outPdfPath))
        } else if extensionIs("odt") {
            // The Objective-C conversion raises when LibreOffice is missing.
            try HorosObjCException.throwing(StudyDocumentError.raised) {
                self._transformOdt(atPath: reportPath, toPdfAtPath: outPdfPath)
            }
        } else if extensionIs("rtf") || extensionIs("rtfd") || extensionIs("txt") {
            // Drawn by the app. /System/Library/Printers/Libraries/convert is gone since OS X 10.8, and
            // cupsfilter has no RTF filter on macOS 27: it exited 1 over the empty PDF made for its
            // output, and that empty PDF went on to every caller.
            do {
                try RichTextReportPDF.convert(reportPath: reportPath ?? "", toPDFAtPath: outPdfPath ?? "")
            } catch {
                throw StudyDocumentError.failed((error as NSError).localizedDescription)
            }
        } else if extensionIs("pages") {
            // Pages 10: the bundled AppleScript named Pages
            // and `open`ed a path. A sandboxed Pages answers that open and
            // never shows the document, so manual and Validated conversion
            // wrote nothing. HorosPagesPDFConversion opens through
            // LaunchServices, exports a working copy, and leaves the report.
            do {
                try PagesPDFConversion.convertReport(at: reportPath ?? "", toPDFAt: outPdfPath ?? "")
            } catch {
                throw StudyDocumentError.failed((error as NSError).localizedDescription)
            }
        } else if extensionIs("doc") || extensionIs("docx") {
            // Word 16 refuses what the bundled AppleScript asked of it: the
            // private copy and the script that works are WordReportPDFConversion.
            do {
                try WordReportPDFConversion.convertReport(at: reportPath ?? "", toPDFAt: outPdfPath ?? "")
            } catch {
                throw StudyDocumentError.failed((error as NSError).localizedDescription)
            }
        } else {
            throw StudyDocumentError.failed(String(format: "Can't transform report to PDF: %@", (reportPath as NSString?) ?? "(null)"))
        }

        // Whatever converted it - LibreOffice, Word - a missing or empty PDF is a failure for
        // every caller, not a result to export, encapsulate, serve or burn.
        guard PagesPDFConversion.isUsablePDF(at: outPdfPath ?? ""),
              let outPdfPath, let pdf = CGPDFDocument(URL(fileURLWithPath: outPdfPath) as CFURL),
              pdf.numberOfPages > 0 else {
            throw StudyDocumentError.failed(NSLocalizedString("The report could not be converted to PDF. The original report has been left unchanged.", comment: ""))
        }
    }

    @objc(saveReportAsPdfAtPath:)
    func saveReportAsPdf(atPath path: String!) {
        StudyDocumentError.raisingForObjectiveC { try writeReportPDF(atPath: path) }
    }

    /// The study's report converted to a PDF at `path`. `fromItsSR`: the
    /// document of a shared database's report that is on this computer has
    /// nothing its SR lacks, and the one the other computer has now is taken.
    @nonobjc
    func writeReportPDF(atPath path: String?, fromItsSR: Bool = false) throws {
        // The document where its editor moved it. The index of a shared
        // database says where the other computer has it now, and what is here
        // under the other extension may be an earlier one.
        if let database = BrowserDatabaseSource.process.database(of: self), database.isLocal() {
            ReportFileUse.follow(self.reportURL, of: self, inDatabaseAt: database.baseDirPath)
        }
        guard let archived = try sharedReportFromItsSR(evenWhenHere: fromItsSR) else {
            try type(of: self).convertReport(atPath: self.reportURL, toPdfAtPath: path)
            return
        }
        defer {
            try? FileManager.default.removeItem(atPath: archived)
            HorosCleanReportExtractionParent(archived)
        }
        try type(of: self).convertReport(atPath: archived, toPdfAtPath: path)
    }

    /// The report of a shared database's study whose document is not on this
    /// computer, which only opening it brings, or, with `evenWhenHere`, is an
    /// earlier one: extracted from its SR as the other computer has it now, for
    /// the caller to remove. Nil when the document here is the one to use, when
    /// the report is a link and in a local database. Throws when the report
    /// cannot be brought: an earlier text is not converted in its place.
    @nonobjc
    private func sharedReportFromItsSR(evenWhenHere: Bool) throws -> String? {
        // The download and Core Data may raise.
        try HorosObjCException.throwing(StudyDocumentError.raised) {
            guard let file = self.reportURL, file.hasPrefix("/"), let shared = RemoteDicomDatabase.database(of: self) else { return nil }
            let isHere = FileManager.default.fileExists(atPath: file)
            if isHere && !evenWhenHere { return nil }
            let reportSR: DicomImage? = self.reportImage()
            if isHere && reportSR == nil { return nil }
            let report: String? = reportSR.flatMap { image in
                let source: String? = image.inDatabaseFolder()?.boolValue ?? false ? shared.refreshCacheData(for: image) : image.completePathResolved()
                return source != nil ? DicomDatabase.extractReportSR(source, contentDate: image.date) : nil
            }
            guard let report, report.hasPrefix("/") else {
                throw StudyDocumentError.failed(NSLocalizedString("The report could not be refreshed from the remote database. Any existing local copy has been kept.", comment: ""))
            }
            return report
        }
    }

    @objc func saveReportAsPdfInTmp() -> String! {
        return StudyDocumentError.raisingForObjectiveC { try reportPDFInTmp() }
    }

    /// The study's report converted to a PDF in the temporary folder; its path.
    /// The PDF is the caller's to remove; nothing else is left there.
    /// `fromItsSR` as in `writeReportPDF`.
    @nonobjc
    func reportPDFInTmp(fromItsSR: Bool = false) throws -> String? {
        // mkstemp's empty file reserves the name while the PDF is written beside
        // it with the extension added. It goes once the conversion is over, and
        // so does a PDF the conversion failed to finish: each conversion used to
        // leave an empty file-XXXXXX in the temporary folder.
        let reserved = FileManager.default.tmpFilePathInTmp()
        defer { try? FileManager.default.removeItem(atPath: reserved) }
        let path = (reserved as NSString).appendingPathExtension("pdf")

        do {
            try self.writeReportPDF(atPath: path, fromItsSR: fromItsSR)
        } catch {
            if let path {
                try? FileManager.default.removeItem(atPath: path)
            }
            throw error
        }

        return path
    }

    /// The former +_ifAvailableCopyAttributeWithName:from:to:alternatively:.
    @objc(_ifAvailableCopyAttributeWithName:from:to:alternatively:)
    @discardableResult
    class func _ifAvailableCopyAttribute(withName name: String!, from: DCMObject!, to: HorosDICOMWriter!, alternatively altvalue: Any!) -> Bool {
        let attribute = from?.attributeValue(withName: name)
        var thevalue: Any? = attribute
        if thevalue == nil, let altvalue = altvalue {
            thevalue = (altvalue as AnyObject) is NSArray ? altvalue : NSArray(object: altvalue)
        }
        if let value = thevalue {
            let values = (value as AnyObject) as? NSArray ?? NSArray(object: value)
            if let name = name {
                _ = to?.setValues(values as! [Any], forName: name)
            }
        }
        return attribute != nil
    }

    /// The former +_ifAvailableCopyAttributeWithName:from:to:.
    @objc(_ifAvailableCopyAttributeWithName:from:to:)
    @discardableResult
    class func _ifAvailableCopyAttribute(withName name: String!, from: DCMObject!, to: HorosDICOMWriter!) -> Bool {
        return self._ifAvailableCopyAttribute(withName: name, from: from, to: to, alternatively: nil)
    }

    @objc(transformPdfAtPath:toDicomAtPath:usingSourceDicomAtPath:)
    class func transformPdf(atPath pdfPath: String!, toDicomAtPath outDicomPath: String!, usingSourceDicomAtPath sourcePath: String!) {
        self.transformPdf(atPath: pdfPath, toDicomAtPath: outDicomPath, usingSourceDicomAtPath: sourcePath, fallbackAttributes: nil)
    }

    @objc(transformPdfAtPath:toDicomAtPath:usingSourceDicomAtPath:fallbackAttributes:)
    class func transformPdf(atPath pdfPath: String!, toDicomAtPath outDicomPath: String!, usingSourceDicomAtPath sourcePath: String!, fallbackAttributes fallback: NSDictionary!) {
        self.encapsulatePDF(atPath: pdfPath, toDicomAtPath: outDicomPath, usingSourceDicomAtPath: sourcePath,
                            fallbackAttributes: fallback as? [AnyHashable: Any]) { _ in nil }
    }

    /// The PDF at `pdfPath` encapsulated at `outDicomPath`. `patient` answers
    /// the patient the document says in place of the one the source file does,
    /// nil when it repeats the file's.
    @nonobjc
    private class func encapsulatePDF(atPath pdfPath: String!, toDicomAtPath outDicomPath: String!, usingSourceDicomAtPath sourcePath: String!,
                                      fallbackAttributes fallback: [AnyHashable: Any]?, patient: (PatientUIDRule.Patient) -> PatientUIDRule.Patient?) {
        // Read and written by DCMTK: the source through DCMObject's reader,
        // the Encapsulated PDF through HorosDICOMWriter, with the attributes the
        // DCM Framework's +encapsulatedPDF: gave it. Text is UTF-8 (ISO_IR 192);
        // the source's character set is not copied, since its bytes are not.
        let source: DCMObject? = (sourcePath as NSString?)?.length ?? 0 > 0 ? DCMObject.object(contentsOfFile: sourcePath) : nil
        guard let pdf = pdfPath.flatMap({ FileManager.default.contents(atPath: $0) }) else {
            return
        }

        let output = HorosDICOMWriter()
        let pdfStorage = DICOMSOPClass.pdfStorageClassUID()
        _ = output.setValues([pdfStorage as Any], forName: "SOPClassUID")
        _ = output.setValues([DICOMCalendarDate.dicomDate(with: Date()) as Any], forName: "ContentDate")
        _ = output.setValues([DICOMCalendarDate.dicomTime(with: Date()) as Any], forName: "ContentTime")
        // Nobody read the PDF, and a report names its patient.
        _ = output.setValues(["YES"], forName: "BurnedInAnnotation")
        _ = output.setValues([], forName: "AcquisitionDatetime")
        _ = output.setValues([], forName: "DocumentTitle")
        _ = output.setValues([], forName: "PatientsAge")
        _ = output.setValues(["WSD"], forName: "ConversionType")
        _ = output.setValues(["IsiX DICOM Viewer"], forName: "Manufacturer")
        _ = output.setValues(["OT"], forName: "Modality")
        _ = output.setEmptySequenceForName("ConceptNameCodeSequence")
        _ = output.setValues(["application/pdf"], forName: "MIMETypeOfEncapsulatedDocument")
        _ = output.setData(pdf, forName: "EncapsulatedDocument", vr: "OB")
        _ = output.setValues([HorosDICOMWriter.newStudyInstanceUID()], forName: "StudyInstanceUID")
        _ = output.setValues([HorosDICOMWriter.newSeriesInstanceUID()], forName: "SeriesInstanceUID")
        _ = output.setValues([HorosDICOMWriter.newSOPInstanceUID()], forName: "SOPInstanceUID")

        var reportName: Any = NSLocalizedString("Report PDF", comment: "")

        if let stored = PreferencesSource.process.preferences[DatabasePreferences.reportName] {
            reportName = stored.object
        }

        _ = self._ifAvailableCopyAttribute(withName: "StudyInstanceUID", from: source, to: output)
        _ = output.setValues([reportName], forName: "SeriesDescription")
        _ = output.setValues(["1"], forName: "InstanceNumber")
        _ = output.setValues(["1"], forName: "StudyID")
        _ = output.setValues(["0"], forName: "SeriesNumber")
        _ = self._ifAvailableCopyAttribute(withName: "StudyDescription", from: source, to: output)
        _ = self._ifAvailableCopyAttribute(withName: "PatientsName", from: source, to: output, alternatively: "")
        _ = self._ifAvailableCopyAttribute(withName: "PatientID", from: source, to: output, alternatively: "")
        _ = self._ifAvailableCopyAttribute(withName: "PatientsBirthDate", from: source, to: output, alternatively: NSArray())
        _ = self._ifAvailableCopyAttribute(withName: "AccessionNumber", from: source, to: output, alternatively: NSArray())
        _ = self._ifAvailableCopyAttribute(withName: "ReferringPhysiciansName", from: source, to: output, alternatively: NSArray())
        _ = self._ifAvailableCopyAttribute(withName: "PatientsSex", from: source, to: output, alternatively: "")
        // The day of the conversion is not that of a study known to have none.
        let isStudyUnknown = fallback == nil
        _ = self._ifAvailableCopyAttribute(withName: "StudyDate", from: source, to: output, alternatively: isStudyUnknown ? DICOMCalendarDate.dicomDate(with: Date()) as Any? : NSArray())
        _ = self._ifAvailableCopyAttribute(withName: "StudyTime", from: source, to: output, alternatively: isStudyUnknown ? DICOMCalendarDate.dicomTime(with: Date()) as Any? : NSArray())

        _ = output.setValues([DICOMCalendarDate.dicomDate(with: Date()) as Any], forName: "SeriesDate")
        _ = output.setValues([DICOMCalendarDate.dicomTime(with: Date()) as Any], forName: "SeriesTime")

        if let fallback {
            // What the file does not say. What neither says stays empty: a made-up
            // value, as an ID "0", is of a patient the study is not filed under.
            for (key, value) in fallback {
                guard let name = key as? String, name != "StudyInstanceUID",
                      output.values(forName: name)?.allSatisfy({ ($0 as? String)?.isEmpty ?? false }) ?? true else { continue }
                _ = output.setValues([value], forName: name)
            }
            if let uid = fallback["StudyInstanceUID"] as? String, !uid.isEmpty {
                _ = output.setValues([uid], forName: "StudyInstanceUID")
            }
        }

        if let source {
            let birthDate = source.attributeValue(withName: "PatientsBirthDate")
            let stated = PatientUIDRule.Patient(name: source.attributeValue(withName: "PatientsName") as? String,
                                                patientID: source.attributeValue(withName: "PatientID") as? String,
                                                birthDate: DICOMCalendarDate.string(from: birthDate, calendarFormat: "%Y%m%d") ?? birthDate as? String)
            if let filed = patient(stated) {
                for (name, value) in [("PatientsName", filed.name), ("PatientID", filed.patientID), ("PatientsBirthDate", filed.birthDate)] {
                    _ = output.setValues([value].compactMap { $0 }, forName: name)
                }
            }
        }

        _ = output.write(toFile: outDicomPath, transferSyntax: "1.2.840.10008.1.2.1")
    }

    @objc(transformPdfAtPath:toDicomAtPath:)
    func transformPdf(atPath pdfPath: String!, toDicomAtPath outDicomPath: String!) {
        StudyDocumentError.raisingForObjectiveC { try encapsulateReportPDF(atPath: pdfPath, toDicomAtPath: outDicomPath) }
    }

    /// The PDF at `pdfPath` encapsulated in DICOM at `outDicomPath`, in this
    /// study, over the attributes of one of its images, or what the index has
    /// when no file is of the study. After a unification or a merge of the
    /// index alone the file of the image is of the patient the study was of,
    /// and the document, which would be filed apart from the study, takes the
    /// patient the study has now.
    @nonobjc
    func encapsulateReportPDF(atPath pdfPath: String?, toDicomAtPath outDicomPath: String?) throws {
        if !PagesPDFConversion.isUsablePDF(at: pdfPath ?? "") {
            throw StudyDocumentError.failed(NSLocalizedString("The report PDF is missing or unreadable. The original report has been left unchanged.", comment: ""))
        }

        // A file that says it is of this study: one that a merge of the index
        // alone brought says what the study it came from was. The image the
        // study's SRs refer to first, brought from its server when the study is
        // of a shared database, and then the files that are here, the series in
        // the order of the NSSet's allObjects.
        let reference: DicomImage? = self.archivedSRReferenceImage()
        let series = ((self.value(forKey: "series") as? NSSet)?.allObjects ?? []).lazy.compactMap { $0 as? DicomSeries }
        let here = series.flatMap { ($0.sortedImages() ?? []).lazy.compactMap { ($0 as? DicomImage)?.completePath() } }
        let paths = [AnySequence(CollectionOfOne(reference).lazy.compactMap { $0?.completePathResolved() }), AnySequence(here)].lazy.joined()
        var read: String?
        let sourcePath = StudyMerge.ownFile(among: paths, ofStudy: self.studyInstanceUID) { path in
            // The frames of one file come one after the other.
            guard path != read, FileManager.default.fileExists(atPath: path) else { return nil }
            read = path
            return DCMObject.object(contentsOfFile: path, decodingPixelData: false, lastGroup: 0x0020).map {
                let sopClass = $0.attributeValue(withName: "SOPClassUID") as? String
                return ($0.attributeValue(withName: "StudyInstanceUID") as? String, DICOMSOPClass.isPDF(sopClass) || DICOMSOPClass.isStructuredReport(sopClass))
            }
        }

        // The texts as they are stored: the accessors change them to show them.
        let record = FiledStudy(self)
        var fallback = PagesPDFConversion.associationAttributes(studyInstanceUID: self.studyInstanceUID,
                                                                patientName: record.patientName,
                                                                patientID: self.patientID,
                                                                accessionNumber: self.accessionNumber,
                                                                studyDescription: record.studyDescription)
        // What the import calls a patient whose files have no name.
        if record.patientName == "No name" { fallback["PatientsName"] = nil }
        // A report of the application, the only file of some studies, says no
        // date, and neither the referring physician.
        fallback["StudyDate"] = self.date.flatMap { DICOMCalendarDate.string(from: $0, calendarFormat: "%Y%m%d") }
        fallback["StudyTime"] = self.date.flatMap { DICOMCalendarDate.string(from: $0, calendarFormat: "%H%M%S") }
        fallback["ReferringPhysiciansName"] = self.primitiveValue(forKey: "referringPhysician") as? String
        fallback["PatientsSex"] = self.patientSex
        // With no file to copy from, the day of birth the study is filed
        // under: a document without it has another patient than its study.
        fallback["PatientsBirthDate"] = PatientUIDRule.documentBirthDate(inFile: nil, studyUID: self.patientUID) {
            self.dateOfBirth.flatMap { DICOMCalendarDate.string(from: $0, calendarFormat: "%Y%m%d") }
        }
        let filed = PatientUIDRule.Patient(name: record.patientName, patientID: self.patientID, birthDate: fallback["PatientsBirthDate"])
        type(of: self).encapsulatePDF(atPath: pdfPath, toDicomAtPath: outDicomPath, usingSourceDicomAtPath: sourcePath,
                                      fallbackAttributes: fallback) { stated in
            PatientUIDRule.documentPatient(inFile: stated, ofStudy: filed, studyUID: self.patientUID, settings: DicomFile.currentImportSettings())
        }
    }

    @objc(saveReportAsDicomAtPath:)
    func saveReportAsDicom(atPath path: String!) {
        StudyDocumentError.raisingForObjectiveC { try writeReportAsDicom(atPath: path) }
    }

    /// The study's report converted to a PDF and encapsulated in DICOM at
    /// `path`. `fromItsSR` as in `writeReportPDF`.
    @nonobjc
    func writeReportAsDicom(atPath path: String?, fromItsSR: Bool = false) throws {
        let pdfPath = try self.reportPDFInTmp(fromItsSR: fromItsSR)
        // The former @try/@finally: the temporary PDF goes whatever happened,
        // and the failure goes on to the caller.
        defer {
            if let pdfPath = pdfPath {
                try? FileManager.default.removeItem(atPath: pdfPath)
            }
        }
        // The encapsulation reads the study's images through Core Data and the
        // source file through DCMTK, which may raise.
        try HorosObjCException.throwing(StudyDocumentError.raised) {
            if !PagesPDFConversion.isUsablePDF(at: pdfPath ?? "") {
                throw StudyDocumentError.failed(NSLocalizedString("Pages could not export the report as PDF. The original report has been left unchanged.", comment: ""))
            }
            try self.encapsulateReportPDF(atPath: pdfPath, toDicomAtPath: path)
            if !FileManager.default.fileExists(atPath: path ?? "") {
                throw StudyDocumentError.failed(NSLocalizedString("The DICOM PDF could not be written. The original report has been left unchanged.", comment: ""))
            }
        }
    }

    /// The validated report as a DICOM PDF, in the study's own database, which
    /// the browser may not show: written in a new file of its data folder and
    /// indexed there, so a shared database sends it to its server. A study the
    /// browser does not show once had it written and indexed in a scratch
    /// database in the temporary folder, where no server or rebuild ever read
    /// it. A failure is said, and the validation goes on.
    @nonobjc
    func archiveValidatedReportAsDICOMPDF() {
        do {
            // The conversion and the indexing read and write Core Data, which may raise.
            try HorosObjCException.throwing(StudyDocumentError.raised) {
                // Without a database there is nowhere to write it, as there was nowhere without a path.
                guard let database = BrowserDatabaseSource.process.database(of: self) else {
                    throw StudyDocumentError.failed("The DICOM PDF could not be written. The original report has been left unchanged.")
                }
                // A report opened here that the other computer may have changed
                // since. The browser and the reports it opened are on the main thread.
                let row = self.objectID
                let fromItsSR = Thread.isMainThread && MainActor.assumeIsolated {
                    PreferencesSource.process.processGraph.currentBrowser?.reports.rowsConvertingTheirSR().contains(row) ?? false
                }
                var failure: Error? = nil
                let inStudy = GeneratedSeriesImport.process.add(into: database, writing: { filePath in
                    do {
                        try self.writeReportAsDicom(atPath: filePath, fromItsSR: fromItsSR)
                    } catch {
                        failure = error
                        return nil
                    }
                    // Conversion failure must not import an empty path or
                    // replace the Pages report. reportURL is untouched.
                    return FileManager.default.fileExists(atPath: filePath) ? filePath : nil
                }, indexing: { filePath, database in
                    addValidatedReport(dicomStudyGeneratedFilesDatabase(database), filePath, self)
                })
                if let failure { throw failure }
                guard let inStudy else {
                    throw StudyDocumentError.failed("The DICOM PDF could not be written. The original report has been left unchanged.")
                }

                guard inStudy else {
                    throw StudyDocumentError.failed(NSLocalizedString("The DICOM PDF was not added to the exam of the report. The original report has been left unchanged.", comment: "Why the DICOM PDF of a validated report is missing from its study"))
                }

                // The report open in Pages closes once its PDF is in this
                // study; until then it is the only copy being worked on.
                if PreferencesSource.process.preferences[DatabasePreferences.closePagesReportWhenValidated],
                   let report = self.reportURL {
                    PagesPDFConversion.closeValidatedReport(at: report)
                }
            }
        } catch {
            let e = StudyDocumentError.exception(of: error)
            _N2LogExceptionImpl(e, true, "-[DicomStudy setStateText:]")
            // Validation goes on; the missing DICOM PDF is said, not only logged.
            let reason = "\(self.name ?? ""): \(e.reason ?? e.name.rawValue)"
            DispatchQueue.main.async {
                PreferencesSource.process.processGraph.userNotifications.post(title: NSLocalizedString("Report Error", comment: ""), description: reason, name: "reportConversion")
            }
        }
    }

    @objc func saveReportAsDicomInTmp() -> String! {
        let path = FileManager.default.tmpFilePathInTmp()
        self.saveReportAsDicom(atPath: path)
        return path
    }
}
