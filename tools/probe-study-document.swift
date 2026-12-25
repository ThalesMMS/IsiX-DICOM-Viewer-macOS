//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXPluginKit

@MainActor public final class Probe: NSObject, IsiXPlugin {
    private enum Failure: Error { case fixture, acceptance(String) }
    public override init() { super.init() }

    public func activate(with context: IsiXPluginContext) throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["ISIX_DOCUMENT_PROBE"], let uid = environment["ISIX_DOCUMENT_UID"] else { return }
        let root = URL(fileURLWithPath: path)
        let result = root.appendingPathComponent("result")
        Task { @MainActor in
            do {
                for _ in 0..<600 {
                    if FileManager.default.fileExists(atPath: root.appendingPathComponent("start").path) {
                        try exercise(context, folder: root, uid: uid)
                        try Data("ok".utf8).write(to: result, options: .atomic)
                        return
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                throw Failure.fixture
            } catch {
                try? Data("\(error)".utf8).write(to: result, options: .atomic)
            }
        }
    }

    public func deactivate() {}

    private func exercise(_ context: IsiXPluginContext, folder: URL, uid: String) throws {
        func check(_ condition: Bool, _ name: String) throws {
            if !condition { throw Failure.acceptance(name) }
        }
        try check(context.supportsStudyDocumentImport, "missing optional host capability")
        let database = try context.database()
        guard let study = try database.study(withInstanceUID: uid), study.patientID == "LOCAL-HANGING-MR",
              let series = try database.series(inStudy: uid).first(where: { $0.seriesNumber == 4 }),
              let image = try database.images(inSeries: series.seriesInstanceUID).first, let input = image.file,
              input.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/database/"),
              let dbClass = NSClassFromString("DicomDatabase"),
              let db = (dbClass as AnyObject).perform(NSSelectorFromString("activeLocalDatabase"))?.takeUnretainedValue() as? NSObject
        else { throw Failure.fixture }
        let png = try Data(contentsOf: folder.appendingPathComponent("test.png"))
        let file = folder.appendingPathComponent("test.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 110, height: 80)
        guard let writer = CGContext(file as CFURL, mediaBox: &bounds, nil) else { throw Failure.fixture }
        writer.beginPDFPage(nil)
        writer.fill(CGRect(x: 2, y: 12, width: 25, height: 12))
        writer.endPDFPage()
        writer.closePDF()
        let pdf = try Data(contentsOf: file)
        let operation = UUID()
        var current = true
        var created = 0
        var readOnly = false
        let path = input.deletingLastPathComponent().path
        let permissions = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]!
        typealias Result = (seriesInstanceUID: String, sopInstanceUID: String, alreadyImported: Bool)
        func submit(_ target: IsiXStudy, document: Data = png, id: UUID = operation, isPDF: Bool = false,
                    source: String? = nil, invalidate: Bool = false) throws -> Result {
            try context.importStudyDocument(study: target, seriesInstanceUID: series.seriesInstanceUID,
                operation: id, data: document, isPDF: isPDF, reviewed: isPDF, title: "Synthetic",
                sourceSOPInstanceUIDs: [source ?? image.sopInstanceUID], isCurrent: { current }, onCreated: {
                    created += 1
                    if invalidate { current = false }
                    if readOnly {
                        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
                    }
                })
        }
        func refuse(_ name: String, _ code: Int, _ test: () throws -> Result) throws {
            do { _ = try test() }
            catch let error as NSError where error.domain == "IsiXStudyDocument" && error.code == code { return }
            throw Failure.acceptance(name)
        }
        // Change only the name in an isolated synthetic DICOM, preserving
        // the patient ID, study UID, dimensions and every element length.
        func conflictingIdentity(_ url: URL, at stage: String) throws {
            let local = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard local.hasPrefix(folder.resolvingSymlinksInPath().standardizedFileURL.path + "/database/")
            else { throw Failure.fixture }
            let original = try Data(contentsOf: url)
            guard let name = original.range(of: Data("QA^Hanging MR".utf8)) else { throw Failure.fixture }
            var changed = original
            changed.replaceSubrange(name, with: "ZZ^Hanging MR".utf8)
            try changed.write(to: url, options: .atomic)
            defer { try? original.write(to: url, options: .atomic) }
            try refuse(stage, 2) { try submit(study) }
        }
        try conflictingIdentity(input, at: "source file identity differs from preview")
        var wrong = study
        wrong.patientID = "DIFFERENT"
        try refuse("patient", 2) { try submit(wrong) }
        wrong = study
        wrong.studyInstanceUID = "2.25.17"
        try refuse("study", 2) { try submit(wrong) }
        try refuse("source", 2) { try submit(study, source: "2.25.17") }
        try refuse("corrupt", 3) { try submit(study, document: Data("png".utf8)) }
        db.setValue(true, forKey: "isReadOnly")
        do {
            defer { db.setValue(false, forKey: "isReadOnly") }
            try refuse("read-only", 2) { try submit(study) }
        }
        try check(created == 0, "created a refused document")
        try refuse("changed after creation", 2) { try submit(study, invalidate: true) }
        current = true
        readOnly = true
        do {
            defer { try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: path) }
            try refuse("write failure", 4) { try submit(study) }
        }
        readOnly = false
        let capture = try submit(study)
        guard let imported = try database.images(inSeries: capture.seriesInstanceUID).first?.file else { throw Failure.fixture }
        try conflictingIdentity(imported, at: "indexed draft identity changed before retry")
        let repeated = try submit(study)
        try check(!capture.alreadyImported && repeated.alreadyImported && capture.seriesInstanceUID == repeated.seriesInstanceUID
                  && capture.sopInstanceUID == repeated.sopInstanceUID && created == 3, "retry")
        try refuse("collision", 2) { try submit(study, document: pdf, isPDF: true) }
        let embedded = try submit(study, document: pdf, id: UUID(), isPDF: true)
        try check(embedded.seriesInstanceUID != capture.seriesInstanceUID && !embedded.alreadyImported && created == 4, "PDF")
        let ids = [capture.sopInstanceUID, embedded.sopInstanceUID, image.sopInstanceUID]
        try JSONEncoder().encode(ids).write(to: folder.appendingPathComponent("ids.json"))
    }
}
