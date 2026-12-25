//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// The transfer syntax the listener prefers for what it receives, as the pop-up of
/// the Listener pane stores it (`preferredSyntaxForIncoming`).
///
/// The number is the application's own. It was once that of the DICOM library in
/// use, whose later versions gave most of them to other syntaxes, and it is on the
/// users' disks: only this table says what one means, and whoever negotiates
/// receives the UID.
public enum ListenerPreferredSyntax {
    /// The UID of `code`; Explicit VR Little Endian, the registered choice, for any
    /// number the pop-up does not store.
    public static func transferSyntax(code: Int) -> String {
        typealias UID = TransferSyntaxUID
        return switch code {
        case 0: UID.implicitLittleEndian
        case 4: UID.jpegBaseline
        case 5: UID.jpegExtended
        case 21: UID.jpegLossless
        case 22: UID.rleLossless
        case 23: UID.jpegLSLossless
        case 24: UID.jpegLSLossy
        case 26: UID.jpeg2000Lossless
        case 27: UID.jpeg2000
        default: UID.explicitLittleEndian
        }
    }
}
