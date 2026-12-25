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
@testable import IsiXROI

/// The link of a ROI with its copies in other series, through the archive.
@Suite struct ROISeriesLinkTests {

    @Test func theLinkAndWhatTheArchiveHeldComeBack() throws {
        let id = UUID(), own = UUID(), archive = ROIPersistentIdentifierTests()
        let identifier = ROIPersistentIdentifier.archived(link: .none, identifier: own)
        let measured = MSKROILink(.init(protocolID: "knee.tttg"), .landmark, index: 2).archived(originalLink: identifier)
        let previous = archive.roundTrip(link: identifier)
        for link in [ROISeriesLink.source(id), .copy(of: id)] {
            #expect(link.id == id)
            for held in [nil, identifier, ROIRatioLink.measure(own.uuidString).archived, measured] {
                let saved = archive.roundTrip(link: link.archived(originalLink: held))
                #expect(saved.inStep && saved.values == previous.values)
                let read = try #require(ROISeriesLink.read(saved.link))
                #expect(read.link == link && read.originalLink == held)
                // A version that does not know the link reads the ROI without a tie.
                #expect(ROIRatioLink(archived: saved.link) == .none && MSKROILink.read(saved.link) == nil)
                #expect(ROIPersistentIdentifier.identifier(archived: saved.link) == nil)
            }
        }
        #expect(ROISeriesLink.source(id) != .copy(of: id))
    }

    /// The archives without the link, which every earlier version writes, have none.
    @Test func otherTextHasNoLink() {
        let id = UUID().uuidString
        for text in [nil, "", "isix-roi:" + id, ROIRatioLink.measure(id).archived, "isix-series-1", "isix-series-1|source|" + id,
                     "isix-series-1|source|none|", "isix-series-1|other|" + id + "|", "isix-series-2|source|" + id + "|",
                     "isix-series-1|copy|" + id + "|" + String(repeating: "x", count: 600)] {
            #expect(ROISeriesLink.read(text) == nil)
        }
    }

    /// A state recorded before the ROI was propagated has the link too.
    @Test func aTieIsSharedByTheStatesOfARoi() {
        let live = ROISeriesTie(), state = live
        live.link = .source(UUID())
        #expect(state.link == live.link && ROISeriesTie().link == nil)
    }
}
