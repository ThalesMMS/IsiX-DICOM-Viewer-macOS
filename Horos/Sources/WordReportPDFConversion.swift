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

/// A Word report → PDF, by Word, without touching the report that was asked for.
///
/// Word 16 refuses commands sent to `active document`, and asks for access to
/// the folder, with the Apple event held until someone answers, when it saves
/// to a file that does not exist yet. So Word gets a copy of the report under
/// a name of its own, is told to open the output once before saving to it, and
/// the commands go to the document found by that name: a document of the same
/// name as the report that the user has open is never the one saved or closed.
enum WordReportPDFConversion {
    typealias Runner = (_ source: String, _ arguments: [String]) throws -> Void

    struct ScriptError: Error {
        let number: Int
        let message: String
    }

    /// Writes `pdfPath` from `reportPath`, which is only read. What Word made
    /// is taken only if it is a PDF: the output starts as a copy of the report.
    static func convertReport(at reportPath: String, toPDFAt pdfPath: String, run: Runner = runScript) throws {
        let files = FileManager.default
        let report = URL(fileURLWithPath: reportPath).resolvingSymlinksInPath()
        let name = "isix-report-" + UUID().uuidString
        let folder = files.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let copy = folder.appendingPathComponent(name).appendingPathExtension(report.pathExtension)
        let output = folder.appendingPathComponent(name + "-output.pdf")
        try files.copyItem(at: report, to: copy)
        try files.copyItem(at: report, to: output)
        do {
            try run(script, [copy.path, output.path, copy.lastPathComponent, output.lastPathComponent])
        } catch let error as ScriptError {
            throw failure(error)
        }
        guard PagesPDFConversion.isUsablePDF(at: output.path) else {
            throw failure(ScriptError(number: 0, message: NSLocalizedString("No PDF was written.", comment: "Word report to PDF: Word answered, but made no PDF")))
        }
        try files.copyItem(at: output, to: URL(fileURLWithPath: pdfPath))
    }

    private static func failure(_ error: ScriptError) -> NSError {
        // Refused before anything was opened: how to allow it.
        if error.number == Int(errAEEventNotPermitted) || error.number == Int(errAEEventWouldRequireUserConsent),
           let refusal = WordReportAutomation.error(forStatus: OSStatus(error.number)) {
            return refusal
        }
        return NSError(domain: "HorosWordReport", code: error.number, userInfo: [
            NSLocalizedDescriptionKey: String(format: NSLocalizedString("Microsoft Word could not convert the report to PDF (error %ld): %@ The original report has been left unchanged.", comment: "Word report to PDF: the number and the message Word gave"), error.number, error.message)
        ])
    }

    static func runScript(_ source: String, arguments: [String]) throws {
        var details: NSDictionary?
        let result = NSAppleScript(source: source)?.run(withArguments: arguments as NSArray, error: &details)
        if let details {
            throw ScriptError(number: (details[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0,
                              message: details[NSAppleScript.errorMessage] as? String ?? "")
        }
        guard (result as AnyObject?)?.isEqual(NSNumber(value: true)) ?? false else {
            throw ScriptError(number: 0, message: "")
        }
    }

    /// The first question, which only a Word that may be controlled answers,
    /// comes before anything is opened. A Word that does not answer fails the
    /// conversion within a minute: 40 seconds, and 5 for each document to close.
    static let script = """
    on run argv
      set copyPath to POSIX file (item 1 of argv)
      set outputPath to POSIX file (item 2 of argv)
      set copyName to item 3 of argv
      set outputName to item 4 of argv
      try
        with timeout of 40 seconds
          tell application "Microsoft Word"
            get name of every document
            try
              open outputPath add to recent files false
            on error errorMessage number errorNumber
              if errorNumber is -1712 then error errorMessage number errorNumber
            end try
          end tell
          my closeDocument(outputName)
          tell application "Microsoft Word"
            open copyPath add to recent files false
            set converted to false
            repeat with d in (get every document)
              if (name of d) is copyName then
                save as d file name (outputPath as string) file format format PDF add to recent files false
                set converted to true
                exit repeat
              end if
            end repeat
            if not converted then error "The report did not open."
          end tell
        end timeout
      on error errorMessage number errorNumber
        my closeDocument(copyName)
        my closeDocument(outputName)
        error errorMessage number errorNumber
      end try
      my closeDocument(copyName)
      my closeDocument(outputName)
      return true
    end run

    on closeDocument(theName)
      try
        with timeout of 5 seconds
          tell application "Microsoft Word"
            repeat with d in (get every document)
              if (name of d) is theName then
                close d saving no
                exit repeat
              end if
            end repeat
          end tell
        end timeout
      end try
    end closeDocument
    """
}
