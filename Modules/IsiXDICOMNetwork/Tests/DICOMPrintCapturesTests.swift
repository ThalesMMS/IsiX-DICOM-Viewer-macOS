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
import IsiXDICOMNetwork
import Testing

@Suite struct DICOMPrintCapturesTests {
    private func picture(_ width: Int, _ height: Int, _ seed: Int) throws -> DICOMPrintCapture {
        try #require(DICOMPrintCapture(width: width, height: height, pixels: Data((0..<width * height).map { UInt8(truncatingIfNeeded: $0 * 7 + seed) })))
    }

    @Test func picturesAreReadBackFromTheFilesOfTheJob() throws {
        let job = FileManager.default.temporaryDirectory.appendingPathComponent("print captures " + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: job) }
        let folder = job.appendingPathComponent("preview")
        var captures = try DICOMPrintCaptures(directory: folder)
        for index in 0..<3 {
            try captures.append(plain: picture(31 + index, 17, index), annotated: picture(31 + index, 18, index + 100), color: index == 1)
            #expect(captures.hadColor == (index > 0))
        }
        #expect(captures.count == 3)
        for index in 0..<3 {
            #expect(try captures.capture(at: index, annotated: false) == picture(31 + index, 17, index))
            #expect(try captures.capture(at: index, annotated: true) == picture(31 + index, 18, index + 100))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 6)
        #expect(throws: (any Error).self) { try captures.capture(at: 3, annotated: false) }
        captures.removeFiles()
        #expect(!FileManager.default.fileExists(atPath: folder.path) && FileManager.default.fileExists(atPath: job.path))
        #expect(throws: (any Error).self) { try captures.capture(at: 0, annotated: false) }
        #expect(throws: (any Error).self) { try captures.append(plain: picture(2, 2, 0), annotated: picture(2, 2, 0), color: false) }
        #expect(captures.count == 3)
    }

    @Test func aPictureHasAByteForEachPixel() {
        #expect(DICOMPrintCapture(width: 4, height: 3, pixels: Data(count: 11)) == nil)
        #expect(DICOMPrintCapture(width: 0, height: 0, pixels: Data()) == nil)
        #expect(DICOMPrintCapture(width: 4, height: 3, pixels: Data(count: 12)) != nil)
    }
}

@Suite struct DICOMPrintEditsTests {
    @Test(arguments: [false, true])
    func aResetImageIsAsThePreviewOpened(annotated: Bool) {
        var edits = DICOMPrintEdits(imageCount: 3, annotated: annotated)
        #expect(edits.annotatedCount == (annotated ? 3 : 0))
        #expect((0..<3).allSatisfy { edits.isUnedited($0) })
        edits[1].zoom = 2
        edits[1].quarterTurns = 1
        edits[2].annotations = !annotated
        #expect([0, 1, 2].map { edits.isUnedited($0) } == [true, false, false])
        edits.reset(1)
        edits.reset(2)
        #expect((0..<3).allSatisfy { edits.isUnedited($0) && edits[$0].annotations == annotated && edits[$0].zoom == 1 })
    }

    @Test func theAnnotationsOfAllTheImagesAreSetAtOnce() {
        var edits = DICOMPrintEdits(imageCount: 3, annotated: true)
        edits[0].annotations = false
        edits[1].zoom = 3
        edits.setAnnotationsOfAll(false)
        #expect(edits.annotatedCount == 0 && edits[1].zoom == 3 && !edits.isUnedited(2))
        edits.setAnnotationsOfAll(true)
        #expect(edits.annotatedCount == 3 && edits[1].zoom == 3 && edits.isUnedited(0))
    }
}
