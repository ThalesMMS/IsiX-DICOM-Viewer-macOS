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
@testable import IsiXImaging

/// The files of an export of several images, and those already there.
@Suite struct NumberedExportFilesTests {

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NumberedExport-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    private func names(_ urls: [URL]) -> [String] { urls.map(\.lastPathComponent) }

    @Test func theImagesAreNumberedFromOne() {
        let folder = URL(fileURLWithPath: "/exports", isDirectory: true)
        let files = NumberedExportFiles(folder: folder, name: "Coronal", fileExtension: "jpg", count: 3)
        #expect(files.urls.map(\.path) == ["/exports/Coronal.1.jpg", "/exports/Coronal.2.jpg", "/exports/Coronal.3.jpg"])
        let padded = NumberedExportFiles(folder: folder, name: "Knee", fileExtension: "tif", count: 12_000, digits: 4)
        #expect(padded.url(7).lastPathComponent == "Knee.0007.tif" && padded.url(12_000).lastPathComponent == "Knee.12000.tif")
        #expect(NumberedExportFiles(folder: folder, name: "Coronal", fileExtension: "jpg", count: 0).urls.isEmpty)
    }

    @Test func aNameStaysInTheFolder() {
        func first(_ name: String) -> String {
            NumberedExportFiles(folder: URL(fileURLWithPath: "/exports", isDirectory: true), name: name, fileExtension: "jpg", count: 1).url(1).path
        }
        #expect(first("PET/CT 1/2") == "/exports/PET-CT 1-2.1.jpg")
        #expect(first(" Coronal.JPG ") == "/exports/Coronal.1.jpg")
        // A series' name may have a point of its own.
        #expect(first("Recon 1.5") == "/exports/Recon 1.5.1.jpg")
        #expect(first("  ") == "/exports/image.1.jpg")
    }

    @Test func theFilesOfAnEarlierExportAreFound() throws {
        try withFolder { folder in
            let files = NumberedExportFiles(folder: folder, name: "Coronal", fileExtension: "jpg", count: 3)
            #expect(files.existing().isEmpty)
            // The name typed, which the export does not write, another
            // series' files, and a number past the last: none of them is in the way.
            for name in ["Coronal.jpg", "Sagittal.1.jpg", "Coronal.4.jpg", "Coronal.0001.jpg"] {
                try Data("old".utf8).write(to: folder.appendingPathComponent(name))
            }
            #expect(files.existing().isEmpty)
            try Data("old".utf8).write(to: files.url(2))
            try FileManager.default.createSymbolicLink(atPath: files.url(3).path, withDestinationPath: "/nowhere")
            #expect(names(files.existing()) == ["Coronal.2.jpg", "Coronal.3.jpg"])
        }
    }

    @Test func aFileIsReplacedOnlyWithTheUsersConsent() throws {
        try withFolder { folder in
            let files = NumberedExportFiles(folder: folder, name: "Coronal", fileExtension: "jpg", count: 1)
            try files.write(Data("first".utf8), number: 1, replacing: false)
            #expect(throws: (any Error).self) { try files.write(Data("second".utf8), number: 1, replacing: false) }
            #expect(try Data(contentsOf: files.url(1)) == Data("first".utf8))
            try files.write(Data("third".utf8), number: 1, replacing: true)
            #expect(try Data(contentsOf: files.url(1)) == Data("third".utf8))
        }
    }

    @Test func theNumberOfAnEarlierExportIsNoPartOfTheName() {
        func first(_ name: String, _ fileExtension: String = "jpg") -> String {
            NumberedExportFiles(folder: URL(fileURLWithPath: "/exports", isDirectory: true), name: name, fileExtension: fileExtension, count: 2, digits: 4)
                .url(1).lastPathComponent
        }
        #expect(first("Series") == "Series.0001.jpg")
        #expect(first("Series.0001.jpg") == "Series.0001.jpg")
        #expect(first("Series.0001.tif", "tif") == "Series.0001.tif")
        #expect(first("exam.v1.0001") == "exam.v1.0001.jpg")
        #expect(first("exam.2026") == "exam.2026.0001.jpg")
    }

    @Test func rawImagesAreNumberedFromZeroWithTheirDescriptionBeside() throws {
        try withFolder { folder in
            let files = NumberedExportFiles(folder: folder, name: "PET 1.5", fileExtension: "", count: 3, firstNumber: 0, companion: "raw.txt")
            #expect(names(files.urls) == ["PET 1.5.0", "PET 1.5.1", "PET 1.5.2", "PET 1.5.raw.txt"])
            try Data("notes".utf8).write(to: folder.appendingPathComponent("PET 1.5.raw.txt"))
            #expect(names(files.existing()) == ["PET 1.5.raw.txt"])
        }
    }

    @Test func theImagesOfALongerExportAreLeftOver() throws {
        try withFolder { folder in
            for number in 1...12 {
                try Data("old".utf8).write(to: folder.appendingPathComponent(String(format: "Knee.%04d.jpg", number)))
            }
            for name in ["Knee.20.jpg", "Knee.0020.tif", "Knee.left.0020.jpg", "Hip.0020.jpg", "Knee.jpg"] {
                try Data("old".utf8).write(to: folder.appendingPathComponent(name))
            }
            func leftOver(_ count: Int) -> [String] {
                names(NumberedExportFiles(folder: folder, name: "Knee", fileExtension: "jpg", count: count, digits: 4).leftOver())
            }
            #expect(leftOver(10) == ["Knee.0011.jpg", "Knee.0012.jpg"])
            #expect(leftOver(12).isEmpty && leftOver(30).isEmpty)
        }
    }

    @Test func theFirstImageThatCannotBeWrittenEndsTheExportAndIsTold() throws {
        try withFolder { folder in
            let files = NumberedExportFiles(folder: folder, name: "Series", fileExtension: "", count: 3, firstNumber: 0, companion: "raw.txt")
            // The second file cannot be written: a folder has its name.
            try FileManager.default.createDirectory(at: files.url(1), withIntermediateDirectories: false)
            var asked: [Int] = []
            let stopped = files.writeAll(replacing: true, companion: Data("text".utf8)) { asked.append($0); return Data([UInt8($0)]) }
            #expect(stopped.written == 1 && stopped.failure != nil && asked == [0, 1])
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["Series.0", "Series.1"])

            try FileManager.default.removeItem(at: files.url(1))
            let whole = files.writeAll(replacing: true, companion: Data("text".utf8)) { Data([UInt8($0)]) }
            #expect(whole.written == 3 && whole.failure == nil && names(files.existing()).count == 4)
            #expect(try Data(contentsOf: files.url(2)) == Data([2]))

            // The images are there, and their description is not.
            let again = NumberedExportFiles(folder: folder, name: "Again", fileExtension: "", count: 1, firstNumber: 0, companion: "raw.txt")
            try Data("notes".utf8).write(to: folder.appendingPathComponent("Again.raw.txt"))
            let untold = again.writeAll(replacing: false, companion: Data("text".utf8)) { _ in Data() }
            #expect(untold.written == 1 && untold.failure != nil)
        }
    }
}
