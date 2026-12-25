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
@testable import IsiXDatabase

@Suite struct ConversionSelectionTests {

    @Test func onlyTheFilesOfTheDatabaseFolderAreItsOwn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("conversion-selection-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("DATABASE.noindex").path
        let stored = data + "/10000/1.dcm", gone = data + "/10000/2.dcm", link = data + "/10000/3.dcm"
        let neighbour = data + " copy/1.dcm", archive = root.path + "/archive/1.dcm", other = root.path + "/other/DATABASE.noindex/1.dcm"
        for path in [stored, neighbour, archive, other] {
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data("image".utf8).write(to: URL(fileURLWithPath: path))
        }
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: archive)

        func file(_ path: String, of folder: String? = nil) -> ConversionSelection.File {
            .init(path: path, dataFolders: [folder ?? data], modality: "CT", rows: 512, columns: 512)
        }
        // The last is stored by the database it is of, not by the one shown.
        let selection = ConversionSelection([archive, stored, neighbour, gone, link].map { file($0) }
                                            + [file(other), file(other, of: (other as NSString).deletingLastPathComponent)])
        #expect(selection.stored == [stored, gone, other])
        #expect(selection.linked.map(\.path) == [archive, neighbour, link, other])
        #expect(selection.all == [archive, stored, neighbour, gone, link, other, other])

        // A data folder that is a link to another disk: the paths begin with the link.
        let moved = root.path + "/moved"
        try FileManager.default.createSymbolicLink(atPath: moved, withDestinationPath: data)
        let through = [moved + "/10000/1.dcm", stored, archive].map {
            ConversionSelection.File(path: $0, dataFolders: [moved, data], modality: "CT", rows: 512, columns: 512)
        }
        #expect(ConversionSelection(through).linked.map(\.path) == [archive])
    }

    @Test func theLossIsThatOfTheLinkedFiles() {
        func loses(_ quality: Int, compression: Int = 3, modality: String? = "CT", side: Int = 512) -> Bool {
            let settings: NSDictionary = ["CompressionSettings": [["modality": "default", "compression": compression, "quality": quality]],
                                          "CompressionSettingsLowRes": [["modality": "default", "compression": compression, "quality": 0]],
                                          "CompressionResolutionLimit": 512]
            return ConversionSelection([.init(path: "/archive/1.dcm", dataFolders: ["/data"], modality: modality, rows: side, columns: 600)])
                .losesInformation(settings: settings)
        }
        #expect(loses(1) && loses(3) && loses(1, compression: 4))
        #expect(!loses(0) && !loses(0, compression: 4) && !loses(1, compression: 2) && !loses(1, compression: 1))
        #expect(!loses(1, side: 256) && !loses(1, modality: "SR"))
        // The settings of a file of the database say nothing of the linked ones.
        #expect(!ConversionSelection([.init(path: "/data/1.dcm", dataFolders: ["/data"], modality: "CT", rows: 512, columns: 512)])
            .losesInformation(settings: ["CompressionSettings": [["modality": "default", "compression": 3, "quality": 1]]]))
    }
}
