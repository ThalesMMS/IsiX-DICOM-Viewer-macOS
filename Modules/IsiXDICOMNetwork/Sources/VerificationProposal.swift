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

/// What a verification (C-ECHO) asks the peer for: one presentation context,
/// the Verification SOP class in the uncompressed transfer syntaxes.
///
/// A C-ECHO carries a command and no dataset, so the transfer syntax decides
/// nothing about what is exchanged, and every application accepts Implicit VR
/// Little Endian. Syntaxes of compressed pixel data add nothing to it, and a
/// peer that does not expect them beside this class may refuse the context or
/// the association, which shows a node that answers queries as unreachable.
public enum VerificationProposal {
    /// The identifier of the context: odd, the first of the association.
    public static let identifier = 1

    public static let abstractSyntax = QueryRetrieveService.verification.rawValue

    /// In order of preference. Some peers take the first one they support, so
    /// the explicit encodings come first, Little Endian before Big Endian, as
    /// in the associations of a query.
    public static let transferSyntaxes = [TransferSyntaxUID.explicitLittleEndian, TransferSyntaxUID.implicitLittleEndian,
                                          TransferSyntaxUID.explicitBigEndian]
}
