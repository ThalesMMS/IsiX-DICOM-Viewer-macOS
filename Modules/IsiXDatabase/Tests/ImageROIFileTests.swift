//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import IsiXDatabase
import Testing

/// The file with the ROIs of an image that is not DICOM.
struct ImageROIFileTests {
    private func name(_ instanceUID: String?, _ path: String?, number: Int = 0, frame: Int = 0) -> String? {
        ImageROIFile.name(instanceUID: instanceUID, path: path, number: number, frame: frame)
    }

    @Test func theImageIsTheOneOfItsIdentifierWhateverItsPath() {
        #expect(name("2.25.17", "/scans/a.png", frame: 3) == "2.25.17-3.roi")
        #expect(name("2.25.17", "1204.png", frame: 3) == "2.25.17-3.roi")
        #expect(name("2.25.17", "1204.png") != name("2.25.17.1", "1204.png"))
    }

    @Test func anIdentifierMadeOfTheNameAloneDoesNotTellTheImage() {
        // "photo.png" of two folders, packed alike.
        let first = name("45056", "/a/photo.png"), second = name("45056", "/b/photo.png")
        #expect(first != nil && second != nil && first != second)
        #expect(first == name("45056", "/a/photo.png") && first == name(nil, "/a/photo.png"))
        #expect(first?.contains("/") == false && first?.hasSuffix(".roi") == true)
    }

    @Test func eachFrameAndEachSeriesOfAFileHasItsOwn() {
        let names = [name(nil, "7.pdf"), name(nil, "7.pdf", frame: 1), name(nil, "7.pdf", number: 1), name(nil, "7.pdf", number: 1, frame: 1)]
        #expect(Set(names).count == 4)
    }

    @Test func anImageWithNothingToTellItHasNone() {
        #expect(name(nil, nil) == nil && name("", "") == nil)
    }

    @Test func aRebuildDoesNotImportTheseFiles() {
        let folders = ["/data": ["1000"], "/data/1000": ["1.dcm", "2.roi"], "/rois": ["x.dcm", "2.25.17-3.roi"]]
        #expect(RebuildScan.files(dataFolder: "/data", roisFolder: "/rois") { folders[$0] } == ["/data/1000/1.dcm", "/data/1000/2.roi", "/rois/x.dcm"])
    }
}
