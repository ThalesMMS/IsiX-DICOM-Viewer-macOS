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
@testable import IsiXDICOMNetwork

/// Which contexts can carry a file as it is held, and what a send proposes for
/// the files nothing can convert.
struct StoreContextFitTests {
    typealias UID = TransferSyntaxUID
    let native = TransferSyntaxTraits(native: true, encapsulated: false, pixelDataCompressed: false)
    let compressed = TransferSyntaxTraits(native: false, encapsulated: true, pixelDataCompressed: true)
    let h264 = "1.2.840.10008.1.2.4.102", endoscopy = "1.2.840.10008.5.1.4.1.1.77.1.1.1"

    @Test func aFileGoesOutUncompressedInAnyUncompressedSyntaxAndCompressedOnlyInItsOwn() {
        #expect(native.canGoOut(heldIn: UID.explicitLittleEndian, onContextIn: UID.implicitLittleEndian, traits: native))
        #expect(native.canGoOut(heldIn: UID.deflatedExplicitLittleEndian, onContextIn: UID.explicitBigEndian, traits: native))
        #expect(compressed.canGoOut(heldIn: h264, onContextIn: h264, traits: compressed))
        #expect(!compressed.canGoOut(heldIn: h264, onContextIn: UID.explicitLittleEndian, traits: native))
        #expect(!compressed.canGoOut(heldIn: UID.jpeg2000, onContextIn: UID.jpeg2000Lossless, traits: compressed))
        #expect(!native.canGoOut(heldIn: UID.explicitLittleEndian, onContextIn: UID.jpeg2000, traits: compressed))
    }

    @Test func theVideoSyntaxesAreThoseOfMPEG2H264AndHEVC() {
        for profile in 100...106 {
            #expect(UID.isVideo("1.2.840.10008.1.2.4.\(profile)") && UID.isVideo("1.2.840.10008.1.2.4.\(profile).1"))
        }
        #expect(UID.isVideo("1.2.840.10008.1.2.4.107") && UID.isVideo("1.2.840.10008.1.2.4.108"))
        for other in [UID.jpegXLLossless, UID.jpegXL, UID.jpegBaseline, UID.jpeg2000, UID.rleLossless, UID.explicitLittleEndian, "",
                      "1.2.840.10008.1.2.4.10", "1.2.840.10008.1.2.4.1000"] {
            #expect(!UID.isVideo(other))
        }
    }

    @Test func aVideoIsProposedInItsOwnSyntaxToo() throws {
        let video = StoragePresentationPlan.Video(sopClass: endoscopy, transferSyntax: h264)
        let contexts = try StoragePresentationPlan.contexts(preferredTransferSyntax: UID.explicitLittleEndian, required: ["1.2.3", endoscopy, endoscopy],
                                                            videos: [video, video], optional: []).get()
        #expect(contexts.map(\.abstractSyntax) == ["1.2.3", "1.2.3", endoscopy, endoscopy, endoscopy])
        #expect(contexts.map(\.identifier) == [1, 3, 5, 7, 9])
        #expect(contexts.last?.transferSyntaxes == [h264])
        #expect(contexts.dropLast().allSatisfy { !$0.transferSyntaxes.contains(h264) })
    }

    @Test func videosTakeTheRoomOfOptionalClassesAndNeverThatOfAFile() throws {
        let video = StoragePresentationPlan.Video(sopClass: "1.2.0", transferSyntax: h264)
        let optional = (1...200).map { "1.3.\($0)" }
        func plan(_ classes: Int, preferred: String = UID.explicitLittleEndian) throws -> [StoragePresentationContext] {
            try StoragePresentationPlan.contexts(preferredTransferSyntax: preferred, required: (0..<classes).map { "1.2.\($0)" },
                                                 videos: [video], optional: optional).get()
        }
        for (classes, preferred, count, proposed) in [(1, UID.explicitLittleEndian, 127, true), (63, UID.explicitLittleEndian, 127, true),
                                                      (64, UID.explicitLittleEndian, 128, false), (65, UID.explicitLittleEndian, 128, true),
                                                      (128, UID.explicitLittleEndian, 128, false), (1, UID.implicitLittleEndian, 128, true)] {
            let contexts = try plan(classes, preferred: preferred)
            #expect(contexts.count == count, "\(classes) classes")
            #expect(contexts.contains { $0.transferSyntaxes == [h264] } == proposed, "\(classes) classes")
            #expect(Set(contexts.map(\.abstractSyntax)).isSuperset(of: (0..<classes).map { "1.2.\($0)" }))
            #expect(contexts.map(\.identifier) == Array(stride(from: 1, to: 2 * count, by: 2)))
        }
    }
}
