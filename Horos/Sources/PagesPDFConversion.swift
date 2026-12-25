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

import AppKit
import Foundation

/// Pages → PDF without touching the report that was asked for.
///
/// Pages 10 on RC4 no longer produced a
/// DICOM PDF, from the menu or from marking the study Validated. The script
/// addressed Pages by its localized name and sent it an `open` of a path.
/// Pages is sandboxed; that `open` is answered and no document appears, so
/// exporting the front document has nothing to write. The original .pages
/// was the one thing that had to survive that failure, and it did only by
/// accident — the script never copied it, so a destination that resolved
/// onto the report would have replaced it.
///
/// The file is opened the way a person opens one, through LaunchServices,
/// which is what grants Pages the file. Export runs against a working copy
/// whose name we chose, so the report on the study is never the destination.
/// When the report is open in Pages with changes not yet on disk, that
/// document - found by its file, never the front one - is saved first, so the
/// PDF has the last edit. A PDF that did not actually appear is discarded;
/// the caller must not import it.
@objc(HorosPagesPDFConversion)
public final class PagesPDFConversion: NSObject {

    @objc(isUsablePDFAtPath:)
    public static func isUsablePDF(at path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path),
              let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        // A read that fails throws, and the file is not usable; readData(ofLength:)
        // raised an exception Swift cannot catch.
        guard let header = try? handle.read(upToCount: 5), header.count == 5,
              String(data: header, encoding: .ascii) == "%PDF-" else {
            return false
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0
        return size > 32
    }

    /// Tags that make an encapsulated PDF belong to the study even when no
    /// source DICOM file was found to copy from.
    @objc(associationAttributesWithStudyInstanceUID:patientName:patientID:accessionNumber:studyDescription:)
    public static func associationAttributes(studyInstanceUID: String?,
                                             patientName: String?,
                                             patientID: String?,
                                             accessionNumber: String?,
                                             studyDescription: String?) -> [String: String] {
        var attributes: [String: String] = [:]
        func put(_ name: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            attributes[name] = value
        }
        put("StudyInstanceUID", studyInstanceUID)
        put("PatientsName", patientName)
        put("PatientID", patientID)
        put("AccessionNumber", accessionNumber)
        put("StudyDescription", studyDescription)
        return attributes
    }

    /// Writes `pdfPath` from `reportPath`. A failure leaves `reportPath` as it
    /// was and does not leave a PDF that anyone should import.
    @objc(convertReportAtPath:toPDFAtPath:error:)
    public static func convertReport(at reportPath: String,
                                     toPDFAt pdfPath: String) throws {
        // The Pages a report is opened in and filled by, and no other: the
        // report this converts may be open there with changes to save first.
        let pages = PagesApplication.target()
        try convertReport(at: reportPath, toPDFAt: pdfPath, in: pages, open: { copy in
            guard let pages else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            // No waiting on the completion handler: it is delivered on the main
            // queue, and report conversion runs on the main thread, so waiting
            // here is a deadlock. The document is waited for by asking Pages.
            NSWorkspace.shared.open([copy], withApplicationAt: pages.url,
                                    configuration: configuration, completionHandler: nil)
        }, send: PagesDocumentFill.execute)
    }

    /// Sends Pages a script with its arguments: what the script returned, or
    /// nil when it failed, once the closure was told the error.
    typealias Send = (String, [String], (Int, String) -> Void) -> NSAppleEventDescriptor?

    /// The conversion, apart from Pages itself: `open` hands Pages the working
    /// copy.
    ///
    /// Opening the copy needs no permission, and closing it does. So Pages is
    /// asked something first, and a refusal ends the conversion there: opened,
    /// the copy would stay in front of the user, with its file deleted. Once it
    /// is open it is closed here, whether the export succeeded or not: a script
    /// that times out does not reach a `close` of its own.
    static func convertReport(at reportPath: String, toPDFAt pdfPath: String, in pages: PagesApplication.Target?,
                              open: (URL) -> Void, send: Send,
                              attempts: Int = 60, pause: TimeInterval = 0.5) throws {
        let report = URL(fileURLWithPath: reportPath).resolvingSymlinksInPath()
        let destination = URL(fileURLWithPath: pdfPath).resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: report.path, isDirectory: &isDirectory) else {
            throw failure(1) { NSLocalizedString("The Pages report is missing. Nothing was converted.", bundle: $0, comment: "Why a Pages report was not converted to PDF") }
        }
        if destination.path == report.path || isInside(destination, parent: report) {
            throw failure(2) { NSLocalizedString("The PDF cannot replace the Pages report. The original report has been left unchanged.", bundle: $0, comment: "Why a Pages report was not converted to PDF") }
        }
        guard let pages else {
            throw failure(3) { NSLocalizedString("Pages is not installed or could not be located. The original report has been left unchanged.", bundle: $0, comment: "Why a Pages report was not converted to PDF") }
        }
        let identifier = pages.identifier
        var isDenied = false
        func ask(_ source: String, _ arguments: [String]) -> NSAppleEventDescriptor? {
            send(pages.script(source), arguments) { number, _ in
                if number == Int(errAEEventNotPermitted) { isDenied = true }
            }
        }

        let inventory = ask(inventoryScriptSource, [identifier])
        if isDenied { throw notExported() }
        if let inventory, let document = PagesApplication.Target.documentID(forFile: report.path, in: inventory),
           ask(saveIfModifiedScriptSource, [document, identifier]) == nil {
            throw failure(7) { NSLocalizedString("The report open in Pages could not be saved, so the PDF would miss its last changes. No PDF was generated, and the report has been left open.", bundle: $0, comment: "Why a Pages report was not converted to PDF") }
        }

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("horos-pages-pdf-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            throw failure(4) { NSLocalizedString("The Pages report could not be copied for export. The original report has been left unchanged.", bundle: $0, comment: "Why a Pages report was not converted to PDF") }
        }
        defer { try? FileManager.default.removeItem(at: work) }

        let copy = work.appendingPathComponent("horos-\(UUID().uuidString).pages")
        do {
            try FileManager.default.copyItem(at: report, to: copy)
        } catch {
            throw failure(4) { NSLocalizedString("The Pages report could not be copied for export. The original report has been left unchanged.", bundle: $0, comment: "Why a Pages report was not converted to PDF") }
        }

        // A Pages that is not running gave its documents without being asked.
        _ = ask(accessScriptSource, [])
        if isDenied { throw notExported() }

        open(copy)
        var exported: URL?
        if let document = pages.documentID(openedFrom: copy.path, attempts: attempts, pause: pause, send: ask) {
            exported = export(document, to: exportDestinations(identifier: identifier, work: work),
                              identifier: identifier, send: ask)
            _ = ask(PagesDocumentFill.closeScript, [document])
        }
        guard let exported else { throw notExported() }

        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: exported, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw failure(6) { NSLocalizedString("The PDF was exported but could not be stored. The original report has been left unchanged.", bundle: $0, comment: "Why a Pages report was not converted to PDF") }
        }
        if exported.path != destination.path {
            try? FileManager.default.removeItem(at: exported)
        }
        guard isUsablePDF(at: destination.path) else {
            try? FileManager.default.removeItem(at: destination)
            throw failure(5) { NSLocalizedString("Pages could not export the report as PDF. The original report has been left unchanged.", bundle: $0, comment: "Why a Pages report was not converted to PDF") }
        }
    }

    /// The first of `destinations` the open document `document` was exported to;
    /// nil when Pages wrote a PDF to none.
    private static func export(_ document: String, to destinations: [URL], identifier: String,
                               send: PagesApplication.Target.Send) -> URL? {
        for candidate in destinations {
            if send(exportScriptSource, [document, candidate.path, usesModernExport() ? "1" : "0", identifier]) != nil,
               isUsablePDF(at: candidate.path) {
                return candidate
            }
            if FileManager.default.fileExists(atPath: candidate.path) {
                try? FileManager.default.removeItem(at: candidate)
            }
        }
        return nil
    }

    private static func notExported() -> NSError {
        failure(5) { NSLocalizedString("Pages could not export the report as PDF. Check that IsiX DICOM Viewer is allowed to control Pages in System Settings > Privacy & Security > Automation. The original report has been left unchanged.", bundle: $0, comment: "Why a Pages report was not converted to PDF") }
    }

    /// Closes the report if it is open in Pages, once validation has its DICOM
    /// PDF in the study. A report changed since the export stays open. True
    /// when the report is not open afterwards.
    @objc(closeValidatedReportAtPath:)
    @discardableResult
    public static func closeValidatedReport(at reportPath: String) -> Bool {
        let report = URL(fileURLWithPath: reportPath).resolvingSymlinksInPath()
        guard report.pathExtension.lowercased() == "pages",
              let identifier = PagesApplication.target()?.identifier,
              let document = openDocumentID(for: report, identifier: identifier) else { return true }
        guard run(script(closeIfUnchangedScriptSource, for: identifier), [document, identifier]) != nil else {
            NSLog("---- the validated Pages report was left open: it changed after the export, or Pages did not close it")
            return false
        }
        return true
    }

    // MARK: talking to Pages

    /// The file of an open document, as Pages gives it: nil when it is not a
    /// file this code can compare.
    static func documentFileURL(_ value: String) -> URL? {
        PagesApplication.Target.fileURL(value)
    }

    /// The id of the open document whose file is `report`, or nil when Pages is
    /// not running, the report is not open, or Pages could not be asked. A
    /// document whose file cannot be read is skipped: at worst the report is
    /// not saved first, as before.
    private static func openDocumentID(for report: URL, identifier: String) -> String? {
        guard let inventory = PagesDocumentFill.execute(script(inventoryScriptSource, for: identifier), [identifier]) else { return nil }
        return PagesApplication.Target.documentID(forFile: report.path, in: inventory)
    }

    /// The scripts name Pages in `using terms from`, which they need to compile;
    /// the identifier is the one `PagesApplication.target()` answered with.
    static func script(_ source: String, for identifier: String) -> String {
        return source.replacingOccurrences(of: "__PAGES_BUNDLE_ID__", with: identifier)
    }

    /// The documents Pages has open and their files: the question every
    /// conversation with Pages starts with.
    static let inventoryScriptSource = PagesApplication.Target.documentsScript

    /// Starts Pages when it is not running, without a document, and asks it
    /// something: macOS then asks the user for the permission to control it, or
    /// refuses. A Pages that is not running cannot be asked, and there is no
    /// other way to learn of a refusal before a document is opened.
    static let accessScriptSource = """
    on run argv
      with timeout of 120 seconds
      tell application id "__PAGES_BUNDLE_ID__"
        launch
        return (count of documents) as text
      end tell
      end timeout
    end run
    """

    /// Saving an unchanged document is not needed, and for one Pages has to
    /// convert it can ask where to save.
    static let saveIfModifiedScriptSource = """
    on run argv
      set documentId to item 1 of argv
      set bundleId to item 2 of argv
      with timeout of 120 seconds
      using terms from application id "__PAGES_BUNDLE_ID__"
      tell application id bundleId
        set d to document id documentId
        if modified of d then save d
      end tell
      end using terms from
      end timeout
      return "done"
    end run
    """

    static let closeIfUnchangedScriptSource = """
    on run argv
      set documentId to item 1 of argv
      set bundleId to item 2 of argv
      with timeout of 60 seconds
      using terms from application id "__PAGES_BUNDLE_ID__"
      tell application id bundleId
        set d to document id documentId
        if modified of d then error "The report changed after the export."
        close d saving no
      end tell
      end using terms from
      end timeout
      return "done"
    end run
    """

    /// `export d … as PDF` only compiles inside a block that names Pages: a
    /// target held in a variable gives the compiler no terminology, and the
    /// script failed to compile with -2741. The identifier is that of the
    /// Pages found, which is safe to write into the source.
    static let exportScriptSource = """
    on run argv
      set documentId to item 1 of argv
      set dest to item 2 of argv
      set modern to item 3 of argv
      set bundleId to item 4 of argv
      with timeout of 600 seconds
      using terms from application id "__PAGES_BUNDLE_ID__"
      tell application id bundleId
        set d to document id documentId
        if modern is "1" then
          export d to (POSIX file dest) as PDF
        else
          save d as "SLDocumentTypePDF" in (POSIX file dest)
        end if
      end tell
      end using terms from
      end timeout
      return "done"
    end run
    """

    private static func usesModernExport() -> Bool {
        guard let version = PagesApplication.information()?["CFBundleShortVersionString"] as? String,
              let major = version.split(separator: ".").first,
              let number = Int(major) else { return true }
        return number < 1 || number >= 5
    }

    private static func exportDestinations(identifier: String, work: URL) -> [URL] {
        var destinations = [work.appendingPathComponent("export.pdf")]
        let container = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/\(identifier)/Data/tmp", isDirectory: true)
        if (try? FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)) != nil
            || FileManager.default.fileExists(atPath: container.path) {
            destinations.append(container.appendingPathComponent("horos-pages-pdf-\(UUID().uuidString).pdf"))
        }
        return destinations
    }

    private static func isInside(_ child: URL, parent: URL) -> Bool {
        let childPath = child.path
        let parentPath = parent.path
        let prefix = parentPath.hasSuffix("/") ? parentPath : parentPath + "/"
        return childPath.hasPrefix(prefix)
    }

    private static func run(_ source: String, _ arguments: [String]) -> String? {
        guard let result = PagesDocumentFill.execute(source, arguments) else { return nil }
        return result.stringValue ?? "done"
    }

    /// The failure of a conversion, logged: the error an Objective-C caller
    /// receives too.
    /// The error to show, in the language of the application, of a conversion
    /// that failed; the log has it in English. A bundle without strings, as
    /// that of a system class is, answers the key, which is the English text.
    private static func failure(_ code: Int, _ message: (Bundle) -> String) -> NSError {
        NSLog("---- Pages PDF conversion failed: %@", message(Bundle(for: NSObject.self)))
        return NSError(domain: "HorosPagesPDFConversion", code: code,
                       userInfo: [NSLocalizedDescriptionKey: message(.main)])
    }
}
