//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import IsiXDICOMFile
import Testing

@Suite struct SeriesKeyOfNameTests {
    private typealias Rules = DICOMImportRules
    private let name = "SILVA^JOÃO", uid = "1.2.276.0.7230010.3.1.3.42"

    @Test func aKeyMadeFromTheNameIsTheOneTheFileHasWithTheUID() {
        var plain = Rules.SeriesGrouping()
        plain.seriesNumber = "3"
        var full = plain
        (full.cardiacTime, full.separateCardiac4D, full.modality) = (5, true, "MR")
        (full.imageType, full.seriesDescription, full.useSeriesDescription) = ("ORIGINAL", "Cine", true)
        (full.echoTime, full.splitMultiEchoMR) = ("90", true)
        for grouping in [plain, full] {
            var named = grouping, identified = grouping
            named.seriesInstanceUID = name
            identified.seriesInstanceUID = uid
            #expect(Rules.seriesKey(named.identifier, groupedByName: name, seriesNumber: 3, taking: uid) == identified.identifier)
            // That of a multiframe file, and of the one it had before volumes shared theirs.
            func multiframe(_ grouping: Rules.SeriesGrouping) -> String {
                Rules.formerMultiframeSeriesKey(grouping: grouping.identifier, imageID: "7", sopInstanceUID: "1.2.9")
            }
            #expect(Rules.seriesKey(multiframe(named), groupedByName: name, seriesNumber: 3, taking: uid) == multiframe(identified))
        }
    }

    @Test func otherKeysAreNotOfTheName() {
        var identified = Rules.SeriesGrouping()
        (identified.seriesInstanceUID, identified.seriesNumber) = ("1.2.3", "3")
        for key in [identified.identifier, "LOCALIZER", "1.2.3", nil, "00000004 SILVA^JOÃO", "00000003 Silva^João"] {
            #expect(Rules.seriesKey(key, groupedByName: name, seriesNumber: 3, taking: uid) == nil, "\(key ?? "nil")")
        }
        #expect(Rules.seriesKey("00000003 SILVA^JOÃO", groupedByName: nil, seriesNumber: 3, taking: uid) == nil)
    }
}
