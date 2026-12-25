//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CryptoKit
import Foundation
import IsiXROI
import Testing
@testable import IsiXSegmentation

@Suite struct MaskLesionKeysTests {
    private static let lesion = MaskLabel(value: 3, name: "Lesion", red: 1, green: 0, blue: 0)

    /// A mask of four slices, laid on a stack in the order it opens with or `turned`.
    private func layer(turned: Bool) throws -> MaskLayer {
        var bytes = Data(count: 4 * 6)
        bytes[7] = 3
        bytes[13] = 3
        let laid = try MaskLayer(
            name: "Lesions", key: MaskVolumeKey(studyInstanceUID: "1", seriesInstanceUID: "1.2", frameOfReferenceUID: "1.3", phase: 0),
            volume: MaskLabelVolume(columns: 3, rows: 2, slices: 4, storage: .uint8(bytes)), labels: [Self.lesion],
            placement: MaskPlacement(orientation: [1, 0, 0, 0, 1, 0], origins: (0..<4).map { SIMD3(-10, 5, 40 - 2.5 * Double($0)) },
                                     columnSpacing: 0.7, rowSpacing: 0.7, sliceThickness: 2.5))
        return turned ? try laid.turned() : laid
    }

    /// The layer read from the segmentation `uid`.
    private func read(from uid: String, turned: Bool) throws -> MaskLayer {
        var layer = try layer(turned: turned)
        layer.markRead(from: uid, complete: true, instance: uid + ".1")
        return layer
    }

    /// What earlier versions knew the lesion of a layer read from a file by.
    private func earlierKey(_ layer: MaskLayer) -> String {
        lesionFingerprint([layer.currentSeriesInstanceUID ?? layer.id.uuidString,
                           Data(SHA256.hash(data: layer.volume.storage.data)).base64EncodedString(), "3", "Lesion",
                           String(describing: layer.placement!)])
    }

    @Test func aMaskHasOneKeyFromBothEndsOfTheStack() throws {
        let keys = try [false, true].map { try #require(MaskLesionKeys(read(from: "9.1", turned: $0))).key(for: Self.lesion) }
        #expect(keys[0] == keys[1])
        let other = try #require(MaskLesionKeys(read(from: "9.2", turned: false))).key(for: Self.lesion)
        #expect(other != keys[0])
    }

    /// A lesion confirmed while a 3D window had the stack turned, and saved, is
    /// found in the segmentation read on the stack as it opens, and the reverse.
    @Test(arguments: [false, true]) func aLinkConfirmedBeforeTheSaveIsFoundWhenTheStudyOpensAgain(turned: Bool) throws {
        let made = try layer(turned: turned)
        let key = try #require(MaskLesionKeys(made)).key(for: Self.lesion)
        var journal = LesionFollowUp.History()
        journal.confirm(previous: ["earlier"], current: [key], registration: "R",
                        revisions: [.init(key: "earlier", source: "earlier"), .init(key: key, source: key)])
        var saved = made
        saved.markSaved(as: "9.3", labelMap: true, snapshot: made)
        journal.move(MaskLesionKeys.moved(from: made, to: saved))

        let again = try #require(MaskLesionKeys(read(from: "9.3", turned: !turned))).key(for: Self.lesion)
        #expect(journal.links.map(\.current) == [[again]] && journal.links[0].sources?[again] == again)
    }

    /// The links stored before have the key of the order the stack had: it is
    /// one of the two, whichever order the study opens in now.
    @Test func theKeysOfEarlierVersionsLeadToTheOneOfNow() throws {
        let ends = try [false, true].map { try read(from: "9.1", turned: $0) }
        let stored = Set(ends.map(earlierKey))
        #expect(stored.count == 2)
        for layer in ends {
            let keys = try #require(MaskLesionKeys(layer))
            #expect(stored == [keys.key(for: Self.lesion), keys.formerKey(for: Self.lesion)])
        }
    }
}
