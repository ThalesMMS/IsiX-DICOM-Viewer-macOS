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

import AppKit
import CoreData
import IsiXDatabase
import IsiXDICOMDataset
import IsiXDICOMFile
import IsiXStorage
import Synchronization

/// What `%@` prints for an object: its description, or "(null)" for nil.
private func formatArgument(_ value: Any?) -> CVarArg {
    guard let value = value else { return "(null)" as NSString }
    return (value as AnyObject) as? NSObject ?? (String(describing: value) as NSString)
}

/// -[NSString isEqualToString:], which is NO when either side is nil.
private func isEqualString(_ string: String?, _ other: String?) -> Bool {
    guard let string = string, let other = other else { return false }
    return (string as NSString).isEqual(to: other)
}

/// The preparation HorosCreateReportFromTemplate runs over the private copy
/// of a template, written to throw: false or the error of the step that
/// failed, which goes to the NSError** the C function reads.
private func preparation(_ prepare: @escaping (String) throws -> Bool) -> (String?, NSErrorPointer) -> Bool {
    return { prepared, error in
        guard let prepared = prepared else { return false }
        do {
            return try prepare(prepared)
        } catch let failure {
            error?.pointee = failure as NSError
            return false
        }
    }
}

/** \brief reports */
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/Reports.h> are those of the former class.
@objc(Reports)
public final class Reports: NSObject {

    /// myComponent of an older header of the former Horos and OsiriX plugin
    /// SDK, exported at this field's offset for the plugins built with it: the
    /// scripting component of the Component Manager the report scripts once
    /// ran in. They run in NSAppleScript: nothing here reads or writes it.
    final var myComponent: UnsafeMutableRawPointer?

    /// The former templateName ivar: one mutable string, which -templateName
    /// hands out and -setTemplateName: rewrites in place.
    private let templateNameStorage = NSMutableString(string: "")

    /// Pages templates written for Pages 4 are copied once per process.
    /// Whether the Pages templates still have to be copied; the first caller
    /// to take it, from whichever thread, copies them.
    private static let pagesTemplatesFirstTime = Atomic<Bool>(true)

    public override init() {
        super.init()
    }

    /// The name of the report of a study, which no other study has
    /// (ReportFileName). Without an accession number the Study Instance UID
    /// itself is in it, as it always was.
    @objc(getUniqueFilename:)
    public class func getUniqueFilename(_ study: Any!) -> String! {
        let object = study as AnyObject?
        let studyInstanceUID = String(format: "%@", formatArgument(object?.value(forKey: "studyInstanceUID")))
        if let patientAndAccession = patientAndAccession(object) {
            return ReportFileName.name(patientAndAccession: patientAndAccession, studyInstanceUID: studyInstanceUID)
        }
        let joined = (object?.value(forKey: "patientUID") as AnyObject? as? NSString)?.appending("-" + studyInstanceUID)
        return DicomFile.nSreplaceBadCharacter(joined)
    }

    /// The patient and the accession number of a study as a file name has them,
    /// nil without either. Alone it was the name of the report, and studies of
    /// one order shared it.
    private class func patientAndAccession(_ study: AnyObject?) -> String? {
        guard let accession = study?.value(forKey: "accessionNumber") as AnyObject? as? NSString, accession.length > 0,
              let patient = study?.value(forKey: "patientUID") as AnyObject? as? NSString else { return nil }
        return DicomFile.nSreplaceBadCharacter(patient.appendingFormat("-%@", accession) as String)
    }

    /// The names the report of a study may have from before the name said the
    /// study, the latest first. Another study of the patient can have them too.
    class func formerFilenames(_ study: NSManagedObject) -> [String] {
        [patientAndAccession(study), getOldUniqueFilename(study)].compactMap { $0 }
    }

    @objc(getOldUniqueFilename:)
    public class func getOldUniqueFilename(_ study: NSManagedObject!) -> String! {
        let joined = (study?.value(forKey: "patientUID") as AnyObject? as? NSString)?
            .appendingFormat("-%@", formatArgument(study?.value(forKey: "id")))
        return DicomFile.nSreplaceBadCharacter(joined as String?)
    }

    @objc(HFSStyle:)
    func hfsStyle(_ string: String!) -> String! {
        let url = CFURLCreateWithFileSystemPath(kCFAllocatorDefault, string as CFString, CFURLPathStyle(rawValue: 1)!, false)
        return (url as NSURL?)?.path
    }

    @objc(HFSPathFromPOSIXPath:)
    func hfsPath(fromPOSIXPath p: String!) -> String! {
        // thanks to stone.com for the pointer to  CFURLCreateWithFileSystemPath()

        let isDirectoryPath = (p as NSString?)?.hasSuffix("/") ?? false
        // Note that for the usual case of absolute paths,  isDirectoryPath is
        // completely ignored by CFURLCreateWithFileSystemPath.
        // isDirectoryPath is only considered for relative paths.
        // This code has not really been tested relative paths...

        guard let url = CFURLCreateWithFileSystemPath(kCFAllocatorDefault, p as CFString,
                                                      .cfurlposixPathStyle, isDirectoryPath) else { return nil }

        // Convert URL to a colon-delimited HFS path
        // represented as Unicode characters in an NSString.
        return CFURLCopyFileSystemPath(url, CFURLPathStyle(rawValue: 1)!) as String?
    }

    /// The Objective-C method compared the last field and the current one by
    /// identity (`!=` on two NSString pointers), so the fields stay NSString
    /// objects here, obtained from the same methods, and are compared with ===.
    private static func components(of string: NSString) -> NSArray? {
        string.perform(NSSelectorFromString("componentsSeparatedByString:"), with: ":")?.takeUnretainedValue() as? NSArray
    }

    private static func removingSpaces(_ string: NSString) -> NSString? {
        string.perform(NSSelectorFromString("stringByReplacingOccurrencesOfString:withString:"), with: " ", with: "")?.takeUnretainedValue() as? NSString
    }

    @objc(getDICOMStringValueForField:inDICOMFile:)
    func getDICOMStringValue(forField rawField: String!, inDICOMFile path: String!) -> String! {
        NSLog("Report: DICOM_Field: %@", formatArgument(rawField))

        var found: String?
        if let e = HorosObjCException.caught({
            let dicomFields = (rawField as NSString?).flatMap { Reports.components(of: $0) }

            var dcmObject: DCMObject? = path.flatMap { DCMObject.object(contentsOfFile: $0) }
            if dcmObject != nil {
                var lastObj: AnyObject? = nil
                for element in dicomFields ?? NSArray() {
                    guard let original = element as AnyObject as? NSString else { continue }
                    let dicomField = Reports.removingSpaces(original)

                    if lastObj == nil {
                        lastObj = (dicomField as String?).flatMap { dcmObject?.attribute(withName: $0) }
                    }

                    if lastObj == nil {
                        lastObj = dcmObject?.attribute(for: DICOMAttributeTag.tag(withTagString: dicomField as String?))
                    }

                    if lastObj == nil {
                        break
                    }

                    if !(lastObj is DCMSequenceAttribute) {
                        break
                    } else {
                        // Read only first item...
                        dcmObject = ((lastObj as? NSObject)?.value(forKey: "sequence") as? NSArray)?.object(at: 0) as? DCMObject

                        if (dicomFields?.lastObject as AnyObject?) !== dicomField {
                            lastObj = nil
                        }
                    }
                }

                if let sequence = lastObj as? DCMSequenceAttribute {
                    lastObj = sequence.readableDescription() as NSString?
                }

                if let attribute = lastObj as? DCMAttribute {
                    lastObj = attribute.reportText() as NSString?
                }

                if let string = lastObj as? NSString {
                    found = string as String
                }
            }
        }) {
            _N2LogExceptionImpl(e, false, "-[Reports getDICOMStringValueForField:inDICOMFile:]")
        }

        if let found = found {
            return found
        }

        NSLog("**** Dicom field not found: %@ in %@", formatArgument(rawField), formatArgument(path))

        return nil
    }

    /// The image paths of the study's first series, which DICOM_FIELD
    /// placeholders are read from.
    /// A path is nil for an image without one.
    private func firstSeriesImagePaths(_ study: NSManagedObject!) -> [String?]? {
        guard let first = DatabaseItemChildren.children(of: study)?.first else { return nil }
        return DatabaseItemChildren.children(of: first)?.map { ($0 as? DicomImage)?.completePath() }
    }

    private func dicomValue(from paths: [String?]?) -> (String?) -> String? {
        return { field in
            (paths?.count ?? 0) > 0 ? self.getDICOMStringValue(forField: field, inDICOMFile: paths?.first ?? nil) : ""
        }
    }

    /// Makes the report of `study` in the folder `path`, from the template, and
    /// opens it. It takes the place of no file: one already there is a report,
    /// of another study or one this study had.
    @objc(createNewReport:destination:type:)
    @discardableResult
    public func createNewReport(_ study: NSManagedObject!, destination path: String!, type: Int32) -> Bool {
        let uniqueFilename = Reports.getUniqueFilename(study)
        func unused(_ destination: String) -> String {
            ReportFileName.unused(destination, fileExists: FileManager.default.fileExists(atPath:))
        }

        switch type {
        case 0:
            return createNewWordReport(forStudy: study, toDestinationPath: unused(wordReportDestination(inDirectory: path, uniqueFilename: uniqueFilename)))

        case 1:
            let destinationFile = unused(String(format: "%@%@.rtf", formatArgument(path), formatArgument(uniqueFilename)))
            let templatePath = (BrowserDatabaseSource.process.browserDatabase?.baseDirPath as NSString?)?.appendingPathComponent("ReportTemplate.rtf")
            let values = reportFieldValues(forStudy: study)
            let paths = firstSeriesImagePaths(study)
            let dicomValue = self.dicomValue(from: paths)
            let created = HorosCreateReportFromTemplate(templatePath, destinationFile, preparation { prepared in
                var attributes: NSDictionary? = nil
                guard let rtfData = NSData(contentsOfFile: prepared),
                      let rtf = NSMutableAttributedString(rtf: rtfData as Data, documentAttributes: &attributes) else { return false }
                HorosFillAttributedReport(rtf, values as? [AnyHashable: Any], dicomValue)
                let documentAttributes = attributes as? [NSAttributedString.DocumentAttributeKey: Any] ?? [:]
                guard let data = rtf.rtf(from: NSRange(location: 0, length: rtf.length), documentAttributes: documentAttributes) else { return false }
                try (data as NSData).write(toFile: prepared, options: .atomic)
                return true
            }, nil)
            if !created {
                _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Report", comment: ""),
                                                message: NSLocalizedString("The RTF report could not be created. Check the report template and destination. Any existing report has been preserved.", comment: ""),
                                                defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
                return false
            }
            study?.setValue(destinationFile, forKey: "reportURL")
            tellPartsLeftOut(ofTemplateAt: templatePath)
            if let reportURL = study?.value(forKey: "reportURL") as? String {
                NSWorkspace.shared.openDocument(atPath: reportURL, applicationIdentifiers: ["com.apple.TextEdit"])
            }

        case 2:
            let destinationFile = unused(String(format: "%@%@.%@", formatArgument(path), formatArgument(uniqueFilename), "pages"))
            return createNewPagesReport(forStudy: study, toDestinationPath: destinationFile)

        case 5:
            let destinationFile = unused(String(format: "%@%@.%@", formatArgument(path), formatArgument(uniqueFilename), "odt"))
            return createNewOpenDocumentReport(forStudy: study, toDestinationPath: destinationFile)

        default:
            break
        }
        return true
    }

    /// The templates, with their dates, whose parts left out the user was told of.
    private static let templatesTold = Mutex<Set<String>>([])

    /// An RTF report is filled in and written again by the system, and edited
    /// in TextEdit, which would drop them at the first save: neither keeps the
    /// headers, the footers and the pictures of a template made in Word. The
    /// user is told when a report is made from one, once until it changes.
    private func tellPartsLeftOut(ofTemplateAt path: String?) {
        guard let path, let template = FileManager.default.contents(atPath: path), RichTextParts(rtf: template)?.hasParts == true else { return }
        let changed = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        guard Self.templatesTold.withLock({ $0.insert("\(path) \(changed?.timeIntervalSinceReferenceDate ?? 0)").inserted }) else { return }
        HorosAlertPanel.run(title: NSLocalizedString("Report", comment: ""),
                            message: String(format: NSLocalizedString("The template %@ has headers, footers, pictures or shapes, and the report was created without them: TextEdit does not keep them in an RTF document. For reports with a letterhead, use a Pages or Microsoft Word template.", comment: "RTF report; the name of the template file"), (path as NSString).lastPathComponent as NSString),
                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }

    // the sweetly wrapped method is all we need to know:

    @objc(runScript:)
    func runScript(_ txt: String!) {
        let script = txt.flatMap { NSAppleScript(source: $0) }
        var errs: NSDictionary? = nil
        script?.run(withArguments: nil, error: &errs)
        if (errs?.count ?? 0) > 0 {
            NSLog("Error: AppleScript execution failed: %@", formatArgument(errs))
        }
    }

    @objc(_runAppleScript:withArguments:)
    @discardableResult
    class func _runAppleScript(_ source: String!, withArguments args: NSArray!) -> Any! {
        return StudyDocumentError.raisingForObjectiveC { try runAppleScript(source, withArguments: args as? [Any]) }
    }

    /// Runs the AppleScript `source` with `args`; its result. An error of the
    /// script fails with the editor's own message and number.
    @discardableResult
    class func runAppleScript(_ source: String?, withArguments args: [Any]?) throws -> Any? {
        var errs: NSDictionary? = nil

        guard let source = source else {
            throw StudyDocumentError.failed("Couldn't read script source")
        }

        guard let script = NSAppleScript(source: source) else {
            throw StudyDocumentError.failed("Invalid script source")
        }

        let r = script.run(withArguments: args as NSArray?, error: &errs)
        if let errs = errs {
            // The caller turns this into a generic "report could not be created",
            // so the editor's own number and message have to be recorded here or
            // they are lost: -1712 (timed out, often a modal dialog), -1743
            // (Automation denied), -10024 (sandbox refused the destination).
            NSLog("***** report AppleScript failed: %@ (%@)",
                  formatArgument(errs[NSAppleScript.errorBriefMessage] ?? errs[NSAppleScript.errorMessage] ?? errs),
                  formatArgument(errs[NSAppleScript.errorNumber] ?? "no number"))
            throw StudyDocumentError.failed(String(format: "%@ (%@)",
                                                      formatArgument(errs[NSAppleScript.errorMessage] ?? errs[NSAppleScript.errorBriefMessage] ?? errs),
                                                      formatArgument(errs[NSAppleScript.errorNumber] ?? "no number")))
        }

        return r
    }

    // MARK: -

    @objc(reportFieldValuesForStudy:)
    func reportFieldValues(forStudy aStudy: NSManagedObject!) -> NSDictionary! {
        let date = DateFormatter()
        date.dateStyle = .short
        let longDate = DateFormatter()
        longDate.dateStyle = .long
        let values = NSMutableDictionary()
        for key in aStudy?.entity.attributesByName.keys.map({ $0 }) ?? [] {
            let value = aStudy.value(forKey: key)
            let string: String?
            if let value = value as? NSDate {
                string = date.string(from: value as Date)
            } else {
                string = (value as AnyObject? as? NSObject)?.description
            }
            values.setObject(string ?? "", forKey: key as NSString)
        }
        let now = Date()
        values.setObject(date.string(from: now), forKey: "today" as NSString)
        values.setObject(longDate.string(from: now), forKey: "longtoday" as NSString)
        return values
    }

    @objc(searchAndReplaceFieldsFromStudy:inString:)
    public func searchAndReplaceFields(fromStudy aStudy: NSManagedObject!, in aString: NSMutableString!) {
        guard let aString = aString else { return }
        let values = reportFieldValues(forStudy: aStudy)
        let paths = firstSeriesImagePaths(aStudy)
        HorosFillReportXML(aString, values as? [AnyHashable: Any], dicomValue(from: paths))
    }

    // MARK: -
    // MARK: Word

    /// The database folder the templates folders are in: the browser's
    /// database, or, before the browser has one, the location the launch
    /// opens. None while first use is still to answer: that location may then
    /// be a Horos or OsiriX database, which the question says is left as it
    /// is, and the browser's toolbar asks for the templates before the
    /// question, as its window loads.
    private class func templatesDatabaseDirPath() -> String? {
        if let path = BrowserDatabaseSource.process.browserDatabase?.baseDirPath {
            return path
        }
        if DatabaseFirstUse.hasPendingChoice {
            return nil
        }
        return DicomDatabase.defaultBaseDirPath()
    }

    @objc public class func checkForWordTemplates() {
        if let exception = HorosObjCException.caught({
            let path = Reports.templatesDatabaseDirPath()

            // previously, we had a single word template in the Horos Data folder
            let oldReportFilePath = (path as NSString?)?.appendingPathComponent("ReportTemplate.doc")

            // today, we use a dir in the database folder, which contains the templates
            guard let templatesDirPath = Reports.databaseWordTemplatesDirPath() else {
                return
            }

            var templatesCount = 0

            if FileManager.default.fileExists(atPath: templatesDirPath) {
                for filename in (try? FileManager.default.contentsOfDirectory(atPath: templatesDirPath)) ?? [] {
                    let pathExtension = (filename as NSString).pathExtension.lowercased()
                    if pathExtension == "doc" || pathExtension == "docx" {
                        templatesCount += 1
                    }
                }
            }

            if templatesCount == 0, let oldReportFilePath = oldReportFilePath, FileManager.default.fileExists(atPath: oldReportFilePath) {
                try? FileManager.default.moveItem(atPath: oldReportFilePath,
                                                  toPath: (templatesDirPath as NSString).appendingPathComponent((oldReportFilePath as NSString).lastPathComponent))
            }

            // The default template is a .docx now. It goes beside whatever is
            // there - the .doc an older version installed included - and
            // never over a file of the same name.
            Reports.installDefaultTemplate("ReportTemplate.docx", as: "Basic Report Template.docx", in: templatesDirPath)
        }) {
            _N2LogExceptionImpl(exception, false, "+[Reports checkForWordTemplates]")
        }
    }

    @objc public class func databaseWordTemplatesDirPath() -> String! {
        guard let base = self.templatesDatabaseDirPath(), (base as NSString).length > 0 else { return nil }
        let folder = (base as NSString).appendingPathComponent("WORD TEMPLATES")
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory) {
            return isDirectory.boolValue ? folder : nil
        }
        // A colliding file, dangling symlink, or failed mkdir must never be removed.
        if (try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false, attributes: nil)) == nil {
            return nil
        }
        return folder
    }

    @objc public class func resolvedDatabaseWordTemplatesDirPath() -> String! {
        return (self.databaseWordTemplatesDirPath() as NSString?)?.resolvingSymlinksAndAliases()
    }

    @objc public class func wordTemplatesList() -> NSMutableArray! {
        let templatesArray = NSMutableArray()

        guard let directory = self.resolvedDatabaseWordTemplatesDirPath(), (directory as NSString).length > 0 else { return templatesArray }
        // In subfolders too, by the path from the templates folder.
        // hasPrefix: compatible with .doc and .docx.
        templatesArray.addObjects(from: ReportTemplateMenu.templates(in: directory, isTemplate: { name, isDirectory in
            !isDirectory && ((name as NSString).pathExtension as NSString).hasPrefix("doc")
        }))
        return templatesArray
    }

    @objc(generateWordReportMergeDataForStudy:toPath:)
    @discardableResult
    func generateWordReportMergeData(forStudy study: NSManagedObject!, toPath path: String!) -> String! {
        let model = study?.managedObjectContext?.persistentStoreCoordinator?.managedObjectModel

        // allKeys of the entity's own NSDictionary: the columns keep its order.
        let properties = ((model?.entitiesByName["Study"] as NSObject?)?.value(forKey: "attributesByName") as? NSDictionary)?.allKeys ?? []

        let date = DateFormatter()
        date.dateStyle = .short

        let fields = properties.map { name -> (name: String, value: String?) in
            let value = (name as AnyObject as? String).flatMap { study?.value(forKey: $0) }
            let string = (value as? NSDate).map { date.string(from: $0 as Date) } ?? (value as AnyObject? as? NSObject)?.description
            return (name as AnyObject as? String ?? "", string)
        }

        let rtf = NSMutableAttributedString(string: ReportMergeData.text(fields))

        guard let path = path,
              let data = rtf.rtf(from: NSRange(location: 0, length: rtf.length), documentAttributes: [:]) else { return nil }
        return (try? (data as NSData).write(toFile: path, options: .atomic)) != nil ? path : nil
    }

    @objc(createNewWordReportForStudy:toDestinationPath:)
    @discardableResult
    func createNewWordReport(forStudy study: NSManagedObject!, toDestinationPath destinationFile: String!) -> Bool {
        let templatePath = type(of: self).pathForWordTemplate(templateNameStorage as String)

        guard let template = templatePath, FileManager.default.fileExists(atPath: template) else {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Microsoft Word", comment: ""),
                                            message: NSLocalizedString("I cannot find the IsiX DICOM Viewer Word Template doc file.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return false
        }

        // The browser requests consent asynchronously before calling this method.
        // Recheck without a prompt before opening the private template: a refused name query
        // leaves a window that the error handler cannot identify or close.
        if let consentError = WordReportAutomation.consentErrorWithoutPrompt() {
            NSLog("***** Word report Automation unavailable: %@", formatArgument(consentError))
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Microsoft Word", comment: ""),
                                            message: consentError.localizedDescription,
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return false
        }

        // Word 16 returns no value for `open ... add to recent files false`, so
        // `set d to open ...` leaves d undefined and every later reference fails.
        // Track the documents by name instead, and never let the error handler
        // touch a variable the failing statement may not have assigned - it used
        // to raise -2753 of its own and replace Word's error with "variable not
        // defined". Commands are sent to the loop variable of `every document`:
        // Word rejects `active document` and `document 1` as command targets.
        let source = [
            "on run argv\n",
            "  set dataSourceFile to POSIX file (item 1 of argv)\n",
            "  set outFilePath to POSIX file (item 2 of argv)\n",
            "  set templatePath to POSIX file (item 3 of argv)\n",
            "  set templateName to missing value\n",
            "  set mergedName to missing value\n",
            "  tell application \"Microsoft Word\"\n",
            "    set existingNames to name of every document\n",
            "    try\n",
            // Opening an existing private output file grants Word access to that file.
            // Creating a new path during Save As instead asks for the entire containing
            // folder on every report and can leave Word blocked in its access panel.
            "      open outFilePath add to recent files false\n",
            "      my closeReportDocumentAtPath(outFilePath as string)\n",
            "      open templatePath add to recent files false\n",
            "      set templateName to name of active document\n",
            "      open data source data merge of active document name dataSourceFile\n",
            "      set myMerge to data merge of active document\n",
            "      set destination of myMerge to send to new document\n",
            "      execute data merge myMerge\n",
            "      set candidateName to name of active document\n",
            "      if candidateName is templateName or existingNames contains candidateName then error \"The merge did not create a new document.\"\n",
            "      set mergedName to candidateName\n",
            "      set savedMerge to false\n",
            "      repeat with d in (get every document)\n",
            "        if (name of d) is mergedName then\n",
            "          if (item 4 of argv) is \"docx\" then\n",
            "            save as d file name (outFilePath as string) file format format document add to recent files false\n",
            "          else\n",
            "            save as d file name (outFilePath as string) file format format document97 add to recent files false\n",
            "          end if\n",
            "          set savedMerge to true\n",
            "        end if\n",
            "      end repeat\n",
            "      if not savedMerge then error \"The merged document could not be saved.\"\n",
            "      my closeReportDocumentAtPath(outFilePath as string)\n",
            "      set mergedName to missing value\n",
            "      my closeReportDocument(templateName)\n",
            "      set templateName to missing value\n",
            "      return true\n",
            "    on error errorMessage number errorNumber\n",
            "      my closeReportDocumentAtPath(outFilePath as string)\n",
            "      my closeReportDocument(mergedName)\n",
            "      my closeReportDocument(templateName)\n",
            "      error errorMessage number errorNumber\n",
            "    end try\n",
            "  end tell\n",
            "end run\n",
            "\n",
            // Save As changes the name returned by Word. Match the private output's
            // full path rather than the obsolete Form Letters name or another user's
            // document that happens to share the output's basename.
            "on closeReportDocumentAtPath(thePath)\n",
            "  tell application \"Microsoft Word\"\n",
            "    try\n",
            "      repeat with d in (get every document)\n",
            "        if (full name of d) is thePath then\n",
            "          close d saving no\n",
            "          return\n",
            "        end if\n",
            "      end repeat\n",
            "    end try\n",
            "  end tell\n",
            "end closeReportDocumentAtPath\n",
            "\n",
            "on closeReportDocument(theName)\n",
            "  if theName is missing value then return\n",
            "  tell application \"Microsoft Word\"\n",
            "    try\n",
            "      repeat with d in (get every document)\n",
            "        if (name of d) is theName then close d saving no\n",
            "      end repeat\n",
            "    end try\n",
            "  end tell\n",
            "end closeReportDocument\n",
        ].joined()

        var reportError: NSError? = nil
        let created = HorosCreateReportFromTemplate(template, destinationFile, preparation { prepared in
            let prepared = prepared as NSString
            let directory = prepared.deletingLastPathComponent as NSString
            // Word also identifies unsaved documents by name. Give this private
            // template a per-run name so cleanup cannot target a user's report.doc.
            let privateTemplate = directory.appendingPathComponent(
                ((directory.lastPathComponent + "-template") as NSString).appendingPathExtension(prepared.pathExtension) ?? "")
            try FileManager.default.moveItem(atPath: prepared as String, toPath: privateTemplate)
            guard let sourceData = self.generateWordReportMergeData(forStudy: study,
                toPath: directory.appendingPathComponent("MergeData.rtf")) else { return false }
            let fileExtension = isEqualString(((destinationFile as NSString?)?.pathExtension as NSString?)?.lowercased, "docx") ? "docx" : "doc"
            let output = directory.appendingPathComponent(
                ((directory.lastPathComponent + "-merged") as NSString).appendingPathExtension(fileExtension) ?? "")
            try FileManager.default.copyItem(atPath: privateTemplate, toPath: output)
            let result: Any?
            do {
                // Output starts as a template copy. A missing script result must
                // never let that nonempty, unmerged file become the study report.
                result = try type(of: self).runAppleScript(source, withArguments: [sourceData, output, privateTemplate, fileExtension])
            } catch let failed {
                // Keep the editor's own message: the caller only sees a BOOL, and
                // the preparation wrapper would otherwise replace it.
                let exception = StudyDocumentError.exception(of: failed)
                throw NSError(domain: "HorosWordReport", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: exception.reason ?? exception.name.rawValue])
            }
            if !((result as AnyObject?)?.isEqual(NSNumber(value: true)) ?? false) {
                NSLog("***** Word merge script did not confirm successful save.")
                return false
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: output)
            if !isEqualString(attributes[.type] as? String, FileAttributeType.typeRegular.rawValue) ||
                ((attributes[.size] as? NSNumber)?.uint64Value ?? 0) == 0 { return false }
            // Only the private copy is replaced here; publication happens after success.
            try FileManager.default.moveItem(atPath: output, toPath: prepared as String)
            return true
        }, &reportError)
        if !created {
            // Name what Word refused: the generic sentence alone sent people
            // looking at the template when the cause was an Automation refusal or
            // a destination the editor's sandbox would not write.
            let detail = (reportError?.localizedDescription as NSString?)?.length ?? 0 > 0
                ? String(format: "%@\n\n%@",
                         NSLocalizedString("The Word report could not be created. Check the template, Word permissions, and destination. Any existing report has been preserved.", comment: ""),
                         reportError!.localizedDescription)
                : NSLocalizedString("The Word report could not be created. Check the template, Word permissions, and destination. Any existing report has been preserved.", comment: "")
            NSLog("***** Word report not created: %@", formatArgument(reportError ?? ("no error reported" as NSString)))
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Microsoft Word", comment: ""), message: detail,
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return false
        }

        study?.setValue(destinationFile, forKey: "reportURL")

        if let destinationFile = destinationFile {
            NSWorkspace.shared.openDocument(atPath: destinationFile, applicationIdentifiers: ["com.microsoft.Word"])
        }

        return true
    }

    /// The template a Word report is made from: the one named - a menu title,
    /// which includes its extension - or else the first one listed.
    @objc(pathForWordTemplate:)
    class func pathForWordTemplate(_ name: String?) -> String? {
        var inTemplateName: String? = name

        if (inTemplateName as NSString?)?.length ?? 0 == 0 && Reports.wordTemplatesList().count > 0 {
            inTemplateName = Reports.wordTemplatesList().object(at: 0) as AnyObject as? String
        }

        var templatePath: String? = nil

        let templatesDirPath = self.resolvedDatabaseWordTemplatesDirPath()
        // A template in a subfolder is named by its path, and found only there.
        if let name = inTemplateName, name.contains("/") {
            return templatesDirPath.flatMap {
                ReportTemplateMenu.path(of: name, in: $0, isTemplate: { file, isDirectory in
                    !isDirectory && (((file as NSString).pathExtension as NSString).lowercased as NSString).hasPrefix("doc")
                })
            }
        }
        let filenames: NSArray? = (templatesDirPath as NSString?)?.length ?? 0 > 0
            ? ((try? FileManager.default.contentsOfDirectory(atPath: templatesDirPath!)) as NSArray?)?.sortedArray(using: #selector(NSString.compare(_:))) as NSArray?
            : nil
        let explicitFormat = ((((inTemplateName as NSString?)?.pathExtension as NSString?)?.lowercased) as NSString?)?.hasPrefix("doc") ?? false
        for object in filenames ?? NSArray() {
            guard let filename = object as AnyObject as? NSString else { continue }
            let candidate = (templatesDirPath! as NSString).appendingPathComponent(filename as String)
            if !(((filename.pathExtension as NSString).lowercased as NSString).hasPrefix("doc")) ||
                !isEqualString((try? FileManager.default.attributesOfItem(atPath: candidate))?[.type] as? String, FileAttributeType.typeRegular.rawValue) {
                continue
            }
            // A menu selection includes its extension: never substitute another
            // format with the same stem. Keep legacy extensionless names working.
            if isEqualString(filename as String, inTemplateName) ||
                (!explicitFormat && isEqualString(filename.deletingPathExtension, inTemplateName)) {
                templatePath = candidate
                break
            }
        }
        return templatePath
    }

    /// Where a Word report is written. It keeps the format of the template it
    /// is made from - a .docx template gives a .docx report, which the merge
    /// script saves in the current Word format, and a .doc one a .doc - so a
    /// .docx template is never written out as Word 97-2003.
    @objc(wordReportDestinationInDirectory:uniqueFilename:)
    func wordReportDestination(inDirectory path: String!, uniqueFilename: String!) -> String {
        let template = type(of: self).pathForWordTemplate(templateNameStorage as String)
        let pathExtension = isEqualString(((template as NSString?)?.pathExtension as NSString?)?.lowercased, "docx") ? "docx" : "doc"
        return String(format: "%@%@.%@", formatArgument(path), formatArgument(uniqueFilename), pathExtension)
    }

    // MARK: -
    // MARK: OpenDocument

    // ODT templates live beside the legacy ReportTemplate.odt in the database root.
    @objc public class func openDocumentTemplatesList() -> NSMutableArray! {
        let directory = BrowserDatabaseSource.process.browserDatabase?.baseDirPath
        let templates = NSMutableArray()
        for name in directory.flatMap({ try? FileManager.default.contentsOfDirectory(atPath: $0) }) ?? [] {
            let path = (directory! as NSString).appendingPathComponent(name)
            if isEqualString(((name as NSString).pathExtension as NSString).lowercased, "odt") &&
                isEqualString((try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? String, FileAttributeType.typeRegular.rawValue) {
                templates.add(name)
            }
        }
        templates.sort(using: #selector(NSString.compare(_:)))
        return templates
    }

    @objc(pathForOpenDocumentTemplate:)
    public class func pathForOpenDocumentTemplate(_ name: String!) -> String! {
        let templates = self.openDocumentTemplatesList()!
        var name = name
        if (name as NSString?)?.length ?? 0 == 0 {
            name = templates.contains("ReportTemplate.odt") ? "ReportTemplate.odt" : templates.firstObject as AnyObject? as? String
        }
        // Only resolve a listed file, never silently substitute a missing selection.
        guard let listed = name, templates.contains(listed) else { return nil }
        return (BrowserDatabaseSource.process.browserDatabase?.baseDirPath as NSString?)?.appendingPathComponent(listed)
    }

    @objc(createNewOpenDocumentReportForStudy:toDestinationPath:)
    @discardableResult
    public func createNewOpenDocumentReport(forStudy aStudy: NSManagedObject!, toDestinationPath aPath: String!) -> Bool {
        let templatePath = type(of: self).pathForOpenDocumentTemplate(templateNameStorage as String)
        let created = HorosCreateOpenDocument(templatePath, aPath, { content in
            self.searchAndReplaceFields(fromStudy: aStudy, in: content)
        }, nil)
        if !created {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Report", comment: ""),
                                            message: NSLocalizedString("The OpenDocument report could not be created. Check the report template and destination. Any existing report has been preserved.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return false
        }

        aStudy?.setValue(aPath, forKey: "reportURL")

        // open the modified .odt file
        if let aPath = aPath {
            NSWorkspace.shared.openDocument(atPath: aPath, applicationIdentifiers: ["org.libreoffice.script", "org.openoffice.script"], fallbackToDefault: true)
        }
        return true
    }

    // MARK: -
    // MARK: Pages.app

    @objc class func databasePagesTemplatesDirPath() -> String! {
        return (self.templatesDatabaseDirPath() as NSString?)?.appendingPathComponent("PAGES TEMPLATES")
    }

    @objc public class func checkForPagesTemplate() {
        guard let templatesDirPath = Reports.databasePagesTemplatesDirPath() else { return }

        if FileManager.default.fileExists(atPath: templatesDirPath) == false {
            try? FileManager.default.createDirectory(atPath: templatesDirPath, withIntermediateDirectories: false, attributes: nil)
        }

        // The default template is in the current Pages format, with fields in
        // the body, a table and the top margin. A database that already has the
        // Pages '09 "Horos Basic Report.pages" keeps it; this one goes beside it.
        Reports.installDefaultTemplate("ReportTemplate.pages", as: "IsiX Basic Report.pages", in: templatesDirPath)
    }

    /// Copies a template the app ships into a templates folder under `name`,
    /// unless something by that name is already there: what is in that folder
    /// is the user's, an older default included, and is never replaced.
    @objc(installDefaultTemplate:as:in:)
    class func installDefaultTemplate(_ resource: String, as name: String, in directory: String) {
        guard let resourcePath = Bundle.main.resourcePath else { return }
        let source = (resourcePath as NSString).appendingPathComponent(resource)
        let destination = (directory as NSString).appendingPathComponent(name)
        // Not fileExists: it follows a symbolic link, and a dangling one would
        // look like a free name.
        guard FileManager.default.fileExists(atPath: source),
              (try? FileManager.default.attributesOfItem(atPath: destination)) == nil else { return }
        try? FileManager.default.copyItem(atPath: source, toPath: destination)
    }

    @objc(Pages5orHigher)
    public class func pages5orHigher() -> Int32 {
        return HorosPagesUsesModernTemplates(PagesApplication.information() as [AnyHashable: Any]?) ? 1 : 0
    }

    @objc(decompressPagesFileIfNecessary:)
    @discardableResult
    func decompressPagesFileIfNecessary(_ aPath: String!) -> Bool {
        guard let aPath = aPath else { return false }
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: aPath, isDirectory: &isDirectory) { return false }
        if isDirectory.boolValue { return true }
        let data = try? NSData(contentsOfFile: aPath, options: .mappedIfSafe)
        guard let unpacked = HorosExtractPagesPackage(data as Data?) else { return false }
        var replaced = false
        let raised = HorosObjCException.caught { replaced = HorosReplaceReportFile(unpacked, aPath, nil) }
        try? FileManager.default.removeItem(atPath: unpacked)
        raised?.raise()
        return replaced
    }

    @objc(createNewPagesReportForStudy:toDestinationPath:)
    @discardableResult
    public func createNewPagesReport(forStudy aStudy: NSManagedObject!, toDestinationPath aPath: String!) -> Bool {
        // Not by one bundle identifier: Pages '09 answers to com.apple.iWork.Pages
        // and Pages 15 to com.apple.Pages, so asking only for the first said "Pages
        // is not installed" with Pages in the Applications folder.
        guard let pagesApplication = PagesApplication.url() else {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Pages", comment: ""),
                                            message: NSLocalizedString("Pages is not installed or could not be located. Install Pages before creating a Pages report. No report has been changed.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return false
        }
        let templatePath = type(of: self).pathForPagesTemplate(templateNameStorage as String)
        guard let template = templatePath, (template as NSString).length > 0, FileManager.default.fileExists(atPath: template) else {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Pages", comment: ""),
                                            message: NSLocalizedString("The selected Pages template could not be found. Choose an available template and try again. No report has been changed.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return false
        }
        var error: NSError? = nil
        let created = HorosCreateReportFromTemplate(template, aPath, preparation { prepared in
            // A template Pages '09 wrote keeps its text in index.xml and can be
            // filled in here. One that Pages 5 or later wrote keeps it in
            // Index/*.iwa, where nothing here can reach it - and unpacking it first
            // would turn the document into a directory - so Pages fills that one in.
            var isDirectory: ObjCBool = false
            var legacy = false
            if FileManager.default.fileExists(atPath: prepared, isDirectory: &isDirectory) && isDirectory.boolValue {
                legacy = FileManager.default.fileExists(atPath: (prepared as NSString).appendingPathComponent("index.xml"))
            } else {
                legacy = HorosPagesArchiveHasIndexXML((try? NSData(contentsOfFile: prepared, options: .mappedIfSafe)) as Data?)
            }

            if legacy {
                if !self.decompressPagesFileIfNecessary(prepared) { return false }
                let indexPath = (prepared as NSString).appendingPathComponent("index.xml")
                let xml = try NSMutableString(contentsOfFile: indexPath, encoding: String.Encoding.utf8.rawValue)
                self.searchAndReplaceFields(fromStudy: aStudy, in: xml)
                try xml.write(toFile: indexPath, atomically: true, encoding: String.Encoding.utf8.rawValue)
                return true
            }

            let values = self.reportFieldValues(forStudy: aStudy)
            let paths = self.firstSeriesImagePaths(aStudy)
            let dicomValue = self.dicomValue(from: paths)
            // A template saved with "Save as Template" is a .template, and Pages
            // opens one of those as a new untitled document rather than as itself,
            // which the fill could not find by name. The copy is a document, so it
            // is handed to Pages as one; the report is a .pages either way.
            let document = isEqualString((prepared as NSString).pathExtension.lowercased(), "pages")
                ? prepared : ((prepared as NSString).deletingPathExtension as NSString).appendingPathExtension("pages") ?? prepared
            if document != prepared {
                try FileManager.default.moveItem(atPath: prepared, toPath: document)
            }
            let substitute = { (text: String) -> String in
                let filled = NSMutableString(string: text)
                HorosFillReportText(filled, values as? [AnyHashable: Any], dicomValue)
                return filled as String
            }
            // Pages cannot be asked about its own header and footer, where a
            // letterhead converted from Pages '09 keeps its fields: those are
            // filled in the file itself, before Pages opens it. Should that
            // fail, the copy is as it was and the rest is still filled in.
            PagesHeaderFooterFill.fill(documentAt: document, substitute: substitute)
            let filled = PagesDocumentFill.fill(documentAt: document, substitute: substitute)
            if document != prepared {
                try FileManager.default.moveItem(atPath: document, toPath: prepared)
            }
            return filled
        }, &error)
        if !created {
            _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Pages", comment: ""),
                                            message: NSLocalizedString("The Pages report could not be created. Check that Pages can open the template, and that IsiX DICOM Viewer is allowed to control Pages in System Settings > Privacy & Security > Automation. The original template and any existing report have been preserved.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            return false
        }
        aStudy?.setValue(aPath, forKey: "reportURL")
        guard let aPath else { return false }
        return NSWorkspace.shared.openDocument(atPath: aPath, applicationURLs: [pagesApplication]) { opened in
            guard !opened else { return }
            onMainRunLoop {
                _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Pages", comment: ""),
                                            message: NSLocalizedString("The report was created and attached to the study, but Pages could not open it. Check that Pages can launch, then open the report again. The generated report has been kept.", comment: ""),
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            }
        }
    }

    @objc(pathForPagesTemplate:)
    class func pathForPagesTemplate(_ templateName: String!) -> String! {
        var templateName = templateName
        if (templateName as NSString?)?.length ?? 0 == 0 && Reports.pagesTemplatesList().count > 0 {
            templateName = Reports.pagesTemplatesList().object(at: 0) as AnyObject as? String
        }

        if Reports.pages5orHigher() != 0 {
            guard let templateDirectory = self.databasePagesTemplatesDirPath() else { return nil }
            // A template in a subfolder is named by its path, and found only there.
            if let name = templateName, name.contains("/") {
                return ReportTemplateMenu.path(of: name, in: templateDirectory, isTemplate: { file, _ in isPagesTemplateFile(file) })
            }
            let directoryEnumerator = FileManager.default.enumerator(atPath: templateDirectory)

            // The menu title is the file name, extension included, and a .pages and
            // a .template may share a stem: the exact name wins, then the .pages,
            // then the .template, which is what a name without one has always found.
            var sameStem: [String] = []
            while let object = directoryEnumerator?.nextObject() {
                directoryEnumerator?.skipDescendents()
                guard let file = object as AnyObject as? NSString, isPagesTemplateFile(file as String) else { continue }
                if isEqualString(file as String, templateName) {
                    return (templateDirectory as NSString).appendingPathComponent(file as String)
                }
                if isEqualString(file.deletingPathExtension, (templateName as NSString?)?.deletingPathExtension) {
                    sameStem.append(file as String)
                }
            }
            if let file = sameStem.min(by: { ($0 as NSString).pathExtension.lowercased() == "pages" && ($1 as NSString).pathExtension.lowercased() != "pages" }) {
                return (templateDirectory as NSString).appendingPathComponent(file)
            }
        } else {
            let templateDirectoryPathArray = [NSHomeDirectory(), "Library", "Application Support", "iWork", "Pages", "Templates", "OsiriX", "Horos"]
            let templateDirectory = NSString.path(withComponents: templateDirectoryPathArray)
            let directoryEnumerator = FileManager.default.enumerator(atPath: templateDirectory)

            while let object = directoryEnumerator?.nextObject() {
                directoryEnumerator?.skipDescendents()
                guard let file = object as AnyObject as? NSString else { continue }

                if isEqualString(file as String, templateName) || isEqualString(file as String, String(format: "Horos %@", formatArgument(templateName))) {
                    return (templateDirectory as NSString).appendingPathComponent(file as String)
                }
            }
        }

        return nil
    }

    @objc(copyPages4templatesToPages5:)
    class func copyPages4templatesToPages5(_ newDirectory: String!) {
        let templateDirectoryPathArray = [NSHomeDirectory(), "Library", "Application Support", "iWork", "Pages", "Templates", "OsiriX", "Horos"]
        let templateDirectory = NSString.path(withComponents: templateDirectoryPathArray)
        let directoryEnumerator = FileManager.default.enumerator(atPath: templateDirectory)

        while let object = directoryEnumerator?.nextObject() {
            directoryEnumerator?.skipDescendents()
            guard let file = object as AnyObject as? NSString else { continue }
            if file.hasPrefix("Horos ") {
                let fromPath = (templateDirectory as NSString).appendingPathComponent(file as String)
                guard let toDirectory = newDirectory,
                      let toPath = (((toDirectory as NSString).appendingPathComponent(file as String) as NSString)
                        .deletingPathExtension as NSString).appendingPathExtension("pages") else { continue }

                FileManager.default.copyItem(atPath: fromPath, toPath: toPath, byReplacingExisting: false, error: nil)
            }
        }
    }

    /// A document or a template Pages saved: either can be a report template.
    private class func isPagesTemplateFile(_ file: String) -> Bool {
        let pathExtension = (file as NSString).pathExtension.lowercased()
        return pathExtension == "pages" || pathExtension == "template"
    }

    @objc public class func pagesTemplatesList() -> NSMutableArray! {
        if Reports.pages5orHigher() != 0 {
            let templateDirectory = self.databasePagesTemplatesDirPath()

            // The copy waits for a database folder: there is none while first
            // use is still to answer, and the next list after it copies them.
            if let templateDirectory, pagesTemplatesFirstTime.exchange(false, ordering: .relaxed) {
                Reports.copyPages4templatesToPages5(templateDirectory)
            }

            // In subfolders too, by the path from the templates folder; a
            // template saved as a package is a template, not a folder.
            let templatesArray = NSMutableArray(capacity: 1)
            if let templateDirectory {
                templatesArray.addObjects(from: ReportTemplateMenu.templates(in: templateDirectory, isTemplate: { file, _ in isPagesTemplateFile(file) }))
            }
            return templatesArray
        } else {
            let templateDirectoryPathArray = [NSHomeDirectory(), "Library", "Application Support", "iWork", "Pages", "Templates", "OsiriX", "Horos"]
            let templateDirectory = NSString.path(withComponents: templateDirectoryPathArray)
            let directoryEnumerator = FileManager.default.enumerator(atPath: templateDirectory)

            let templatesArray = NSMutableArray(capacity: 1)
            while let object = directoryEnumerator?.nextObject() {
                directoryEnumerator?.skipDescendents()
                guard let file = object as AnyObject as? NSString else { continue }
                // As before, the match asks for 7 characters where "Horos " has 6,
                // so no legacy template is ever listed.
                let rangeOfOsiriX = file.range(of: "Horos ")
                if rangeOfOsiriX.location == 0 && rangeOfOsiriX.length == 7 {
                    // this is a template for us (we should maybe verify that it is a valid Pages template... but what ever...)
                    templatesArray.add(file.substring(from: 7))
                }
            }

            templatesArray.sort(using: #selector(NSString.compare(_:)))

            return templatesArray
        }
    }

    @objc public func templateName() -> NSMutableString! {
        return templateNameStorage
    }

    @objc(setTemplateName:)
    public func setTemplateName(_ aName: String!) {
        // Resolvers remove only the final extension when comparing names. Keep the
        // selected filename intact so dots and format-like text in its stem survive.
        templateNameStorage.setString(aName ?? "")
    }
}
