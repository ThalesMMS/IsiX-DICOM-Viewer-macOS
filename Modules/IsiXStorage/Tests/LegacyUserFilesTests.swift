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
@testable import IsiXStorage

/// The templates, presets and colour tables of an earlier data folder come
/// into the database that is open, which replaces nothing, and the earlier
/// folder keeps every byte.
@Suite struct LegacyUserFilesTests {
    private func contents(of folder: URL) throws -> [String: Data] {
        var found: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            found[path] = FileManager.default.contents(atPath: folder.appendingPathComponent(path).path) ?? Data()
        }
        return found
    }

    private func write(_ files: [String: String], in folder: URL) throws {
        for (path, text) in files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
    }

    @Test func theFilesOfTheUserComeAndReplaceNothing() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("IsiXStorage user files \(UUID().uuidString)")
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appendingPathComponent("IsiX Data/CLUTs").path)
            try? files.removeItem(at: root)
        }
        let earlier = root.appendingPathComponent("Horos Data"), own = root.appendingPathComponent("IsiX Data"), shipped = root.appendingPathComponent("shipped")
        try write(["odt": "factory odt", "docx": "factory docx", "Standard.plist": "factory preset"], in: shipped)
        try write([
            "WORD TEMPLATES/Laudo TC.docx": "own", "WORD TEMPLATES/Chest/CT.doc": "own chest", "WORD TEMPLATES/Basic Report Template.docx": "factory docx",
            "WORD TEMPLATES/.DS_Store": "x", "WORD TEMPLATES/notes.txt": "x",
            "PAGES TEMPLATES/Mine.pages/Index/Document.iwa": "a package", "PAGES TEMPLATES/Flat.template": "a file",
            "ReportTemplate.odt": "edited odt", "ReportTemplate.rtf": "same rtf", "Other.odt": "factory odt", "Database.sql": "x",
            "3DPRESETS/Mine.plist": "preset", "3DPRESETS/Standard.plist": "factory preset",
            "CLUTs/Mine.plist": "clut", "CLUTs/Old": "early clut", "HTML_TEMPLATES/html-extra/style.css": "edited css",
            "DATABASE.noindex/10000/1.dcm": "x",
        ], in: earlier)
        try write(["ReportTemplate.odt": "factory odt", "ReportTemplate.rtf": "same rtf", "3DPRESETS/Mine.plist": "another", "3DPRESETS/Mine 2.plist": "a third",
                   "HTML_TEMPLATES/html-extra/style.css": "factory css"], in: own)
        let before = try contents(of: earlier), had = try contents(of: own)
        let destination = DocumentsLocation(documentsDirectory: own.path, dataDirectory: own.path)
        let factory = ["odt", "docx", "Standard.plist"].map { shipped.appendingPathComponent($0) }
        func found() -> LegacyUserFiles { LegacyUserFiles(of: LegacyDatabase(folder: earlier), missingFrom: destination, shipped: factory) }

        #expect(found().count == 9)
        #expect(found().copy() == 0)
        let now = try contents(of: own)
        for (path, data) in had { #expect(now[path] == data) }
        let brought = now.filter { had[$0.key] == nil && !$0.value.isEmpty }.mapValues { String(decoding: $0, as: UTF8.self) }
        #expect(brought == [
            "WORD TEMPLATES/Laudo TC.docx": "own", "WORD TEMPLATES/Chest/CT.doc": "own chest",
            "PAGES TEMPLATES/Mine.pages/Index/Document.iwa": "a package", "PAGES TEMPLATES/Flat.template": "a file",
            "ReportTemplate 2.odt": "edited odt", "3DPRESETS/Mine 3.plist": "preset",
            "CLUTs/Mine.plist": "clut", "CLUTs/Old": "early clut", "HTML_TEMPLATES/html-extra/style 2.css": "edited css",
        ])
        // Once in, they are not offered again, under whatever name they came.
        #expect(found().count == 0)
        // One that cannot be written is counted, and leaves nothing behind.
        try write(["CLUTs/New.plist": "new"], in: earlier)
        let more = found()
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: own.appendingPathComponent("CLUTs").path)
        #expect(more.copy() == 1)
        #expect(try contents(of: own) == now)
        try files.removeItem(at: earlier.appendingPathComponent("CLUTs/New.plist"))
        #expect(try contents(of: earlier) == before)
    }
}
