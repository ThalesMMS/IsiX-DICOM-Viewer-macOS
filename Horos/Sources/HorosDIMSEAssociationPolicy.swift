//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// Reject malformed association fields before authorizing DIMSE service work.
/// The bytes come from DCMTK's public raw A-ASSOCIATE PDU capture API.
enum DIMSEAssociationPolicy {
    /// The first place of an A-ASSOCIATE PDU that breaks a rule.
    struct Rejection {
        /// Type of the item that breaks the rule. Nil when the bytes are not a
        /// whole item: the fixed header of the PDU, or an item header cut short.
        let itemType: UInt8?
        /// Type of the item that holds it (a presentation context or the user
        /// information). Nil for an item of the PDU itself.
        let containerType: UInt8?
        /// Where the item starts, in bytes from the start of the PDU.
        let offset: Int
    }

    static func isValid(_ bytes: [UInt8]) -> Bool {
        rejection(of: bytes) == nil
    }

    /// Nil for a PDU whose negotiation fields are all acceptable.
    static func rejection(of bytes: [UInt8]) -> Rejection? {
        guard bytes.count >= 74, bytes[0] == 1 || bytes[0] == 2,
              bytes[2...5].reduce(UInt64(0), { ($0 << 8) | UInt64($1) }) == UInt64(bytes.count - 6)
        else { return Rejection(itemType: nil, containerType: nil, offset: 0) }
        func word(_ offset: Int) -> Int { Int(bytes[offset]) << 8 | Int(bytes[offset + 1]) }
        func uid(_ begin: Int, _ end: Int) -> Bool {
            guard (1...64).contains(end - begin) else { return false }
            // Some peers fill a UID up to an even length with NUL or space,
            // as a data element would be. The filling is not part of the UID.
            var end = end
            while end > begin, bytes[end - 1] == 0 || bytes[end - 1] == 32 { end -= 1 }
            guard end > begin, bytes[begin] != 46, bytes[end - 1] != 46 else { return false }
            var dot = false
            for value in bytes[begin..<end] {
                guard value == 46 || (48...57).contains(value), !(dot && value == 46) else { return false }
                dot = value == 46
            }
            return true
        }
        enum Scope { case association, presentation, user }
        func items(_ begin: Int, _ end: Int, scope: Scope, container: UInt8?) -> Rejection? {
            var cursor = begin
            while cursor < end {
                guard end - cursor >= 4 else {
                    return Rejection(itemType: nil, containerType: container, offset: cursor)
                }
                let kind = bytes[cursor], size = word(cursor + 2)
                let value = cursor + 4
                let broken = Rejection(itemType: kind, containerType: container, offset: cursor)
                guard size <= end - value else { return broken }
                let next = value + size
                switch (scope, kind) {
                case (.association, 0x10), (.presentation, 0x30), (.presentation, 0x40), (.user, 0x52):
                    guard uid(value, next) else { return broken }
                case (.association, 0x20), (.association, 0x21):
                    guard size >= 4 else { return broken }
                    // The third byte of a presentation context of an answer
                    // is its result, 0 for accepted. A context the peer did
                    // not accept negotiates no transfer syntax: the standard
                    // gives that field no meaning there and says not to test
                    // it, and peers send it empty, filled or leave it out.
                    let refused = kind == 0x21 && bytes[value + 2] != 0
                    if !refused, let inner = items(value + 4, next, scope: .presentation, container: kind) {
                        return inner
                    }
                case (.association, 0x50):
                    if let inner = items(value, next, scope: .user, container: kind) { return inner }
                case (.user, 0x51):
                    guard size == 4 else { return broken }
                case (.user, 0x54):
                    guard size >= 4 else { return broken }
                    let uidLength = word(value)
                    guard uidLength == size - 4, uid(value + 2, next - 2),
                          bytes[next - 2] <= 1, bytes[next - 1] <= 1 else { return broken }
                default:
                    break // Unrecognized extension items remain forward compatible.
                }
                cursor = next
            }
            return nil
        }
        return items(74, bytes.count, scope: .association, container: nil)
    }
}

@_cdecl("HorosDIMSEAssociationPDUIsValid")
public func validateDIMSEAssociationPDU(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> Bool {
    guard let bytes, count >= 74, count <= 1024 * 1024 else {
        NSLog("DICOM association refused: an A-ASSOCIATE PDU of %ld bytes is outside the accepted size", count)
        return false
    }
    guard let rejection = DIMSEAssociationPolicy.rejection(of: Array(UnsafeBufferPointer(start: bytes, count: count)))
    else { return true }
    // The item types and the offset are numbers, which the log keeps readable.
    switch (rejection.itemType, rejection.containerType) {
    case (let item?, let container?):
        NSLog("DICOM association refused: malformed item type 0x%02x inside item type 0x%02x, at byte %ld of the A-ASSOCIATE PDU",
              UInt32(item), UInt32(container), rejection.offset)
    case (let item?, nil):
        NSLog("DICOM association refused: malformed item type 0x%02x, at byte %ld of the A-ASSOCIATE PDU",
              UInt32(item), rejection.offset)
    case (nil, let container?):
        NSLog("DICOM association refused: an item cut short inside item type 0x%02x, at byte %ld of the A-ASSOCIATE PDU",
              UInt32(container), rejection.offset)
    case (nil, nil):
        NSLog("DICOM association refused: malformed A-ASSOCIATE PDU header or item header, at byte %ld",
              rejection.offset)
    }
    return false
}
