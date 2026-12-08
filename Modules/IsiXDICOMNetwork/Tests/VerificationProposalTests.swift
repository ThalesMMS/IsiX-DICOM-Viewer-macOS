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

struct VerificationProposalTests {
    typealias UID = TransferSyntaxUID

    @Test func proposesTheVerificationClassInOneOddContext() {
        #expect(VerificationProposal.abstractSyntax == "1.2.840.10008.1.1")
        #expect(VerificationProposal.identifier == 1)
    }

    @Test func proposesOnlyUncompressedSyntaxes() {
        #expect(VerificationProposal.transferSyntaxes == ["1.2.840.10008.1.2.1", "1.2.840.10008.1.2", "1.2.840.10008.1.2.2"])
        // The default every application accepts is among them.
        #expect(VerificationProposal.transferSyntaxes.contains(UID.implicitLittleEndian))
        #expect(Set(VerificationProposal.transferSyntaxes).count == VerificationProposal.transferSyntaxes.count)
        let compressed = [UID.deflatedExplicitLittleEndian, UID.jpegBaseline, UID.jpegExtended, UID.jpegLossless, UID.jpegLSLossless,
                          UID.jpegLSLossy, UID.jpeg2000Lossless, UID.jpeg2000, UID.rleLossless]
        #expect(VerificationProposal.transferSyntaxes.allSatisfy { !compressed.contains($0) })
    }
}
