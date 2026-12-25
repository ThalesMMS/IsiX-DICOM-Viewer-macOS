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

@Suite struct MSKROILinkTests {
    @Test func preservesROIIdentityAndArchiveLayout() throws {
        let session = MSKROILink.Session(protocolID: "knee.tttg")
        let id = UUID()
        let original = ROIPersistentIdentifier.archived(link: .none, identifier: id)
        let ratio = ROIRatioLink.measure(id.uuidString).archived
        let archive = ROIPersistentIdentifierTests()
        let previous = archive.roundTrip(link: original)
        for (link, identity) in [(MSKROILink(session, .landmark, index: 2), original as String?),
                                 (MSKROILink(session, .guide, index: 1), ratio),
                                 (MSKROILink(session, .result), nil)] {
            let saved = archive.roundTrip(link: link.archived(originalLink: identity))
            #expect(saved.inStep && saved.values == previous.values)
            let restored = try #require(MSKROILink.read(saved.link))
            #expect(restored.link == link)
            #expect(restored.originalLink == identity)
            #expect(ROIRatioLink(archived: saved.link) == .none)
            #expect(ROIPersistentIdentifier.identifier(archived: restored.originalLink) == (identity == nil ? nil : id))
        }
        #expect(session != MSKROILink.Session(protocolID: session.protocolID))
    }

    @Test func ignoresUnrelatedAndMalformedAnnotations() {
        let session = MSKROILink.Session(protocolID: "sp.cobb")
        let text = MSKROILink(session, .landmark).archived(originalLink: nil)
        for bad in [nil, "Cobb angle", "Cobb angle manual", "", ROIRatioLink.measure("A").archived,
                    text + "|", text.replacingOccurrences(of: "landmark", with: "manual"),
                    text.replacingOccurrences(of: session.id.uuidString, with: "invalid"),
                    MSKROILink(session, .guide, index: -1).archived(originalLink: nil),
                    MSKROILink(session, .result, index: 1).archived(originalLink: nil)] {
            #expect(MSKROILink.read(bad) == nil)
        }
    }
}
