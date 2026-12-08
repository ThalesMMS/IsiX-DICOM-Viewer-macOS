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

// The identifier that names one ROI across sessions: the same after the
// series is saved and opened again, which is what a plugin keeps to find a
// ROI it made or measured.
//
// A ROI has none until something asks for one, so the ROIs nobody asked about
// are archived exactly as before. The identifier is kept in the archive's
// last value, the one that holds the ROI's tie to a ratio (ROIRatioLink): the
// archive is unkeyed and a reader that leaves a value unread refuses the
// whole archive, so no value can be added to it, and that last value is text
// which a reader that does not know a form of takes for no tie. A ROI
// without a tie writes its identifier there. A ROI with a tie keeps the tie
// there, as written before, and its identifier follows from the tie: a
// Length a ratio uses already carries an identifier of its own, and a label
// is named by its two Lengths.
//
// A copy made through the archive (pasted, or put back by an undo) carries
// the identifier of its original. Within one viewer an identifier names one
// ROI: ROIIdentityIndex gives the copy another.

/// How a ROI's identifier is read from, and written to, its archive.
public enum ROIPersistentIdentifier {
    private static let prefix = "isix-roi:"

    /// The identifier of a ROI whose archive ends with `text`: its own, or
    /// the one its tie gives it; nil when it has none.
    public static func identifier(archived text: String?) -> UUID? {
        guard let text, !text.isEmpty else { return nil }
        if text.hasPrefix(prefix) {
            return UUID(uuidString: String(text.dropFirst(prefix.count)))
        }
        return identifier(tiedBy: ROIRatioLink(archived: text))
    }

    /// The identifier a tie gives its ROI, the same each time: the
    /// identifier of a Length a ratio uses, and for a label one made from
    /// those of its two Lengths. nil for a ROI without a tie.
    public static func identifier(tiedBy link: ROIRatioLink) -> UUID? {
        switch link {
        case .none:
            return nil
        case let .measure(identifier):
            return UUID(uuidString: identifier) ?? derived(from: "measure:" + identifier)
        case let .label(numerator, denominator):
            return derived(from: "ratio:" + numerator + "/" + denominator)
        }
    }

    /// The archive's last value for a ROI tied by `link` that holds
    /// `identifier`: the tie when there is one, else the identifier, else
    /// nothing.
    public static func archived(link: ROIRatioLink, identifier: UUID?) -> String {
        if link != .none { return link.archived }
        return identifier.map { prefix + $0.uuidString } ?? ""
    }

    /// The identifier a Length takes when a ratio first uses it: the one it
    /// already holds, so that joining a ratio does not rename it, or a new one.
    public static func measureIdentifier(holding identifier: UUID?) -> String {
        identifier?.uuidString ?? ROIRatioLink.newIdentifier()
    }

    /// An identifier computed from `text` alone, the same in every process:
    /// two 64-bit FNV-1a sums of it, marked as a name-based UUID of a private
    /// scheme (version 8).
    static func derived(from text: String) -> UUID {
        func sum(_ seed: UInt64) -> UInt64 {
            var hash = seed
            for byte in text.utf8 {
                hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
            }
            return hash
        }
        let high = sum(0xcbf2_9ce4_8422_2325), low = sum(0x8422_2325_cbf2_9ce4)
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in 0..<8 {
            bytes[index] = UInt8(truncatingIfNeeded: high >> UInt64(8 * (7 - index)))
            bytes[8 + index] = UInt8(truncatingIfNeeded: low >> UInt64(8 * (7 - index)))
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

/// The ROIs of one viewer by identifier, and where each was last found.
///
/// The index holds its ROIs weakly and is no list of the viewer's ROIs: it
/// knows the ROIs something asked the identifier of. Finding a ROI by its
/// identifier is then one lookup and a check of the list it was last in,
/// where it used to be a walk over every ROI of the series.
public struct ROIIdentityIndex<Object: AnyObject> {
    /// A list of the viewer: an image of a time point.
    public struct Place: Hashable, Sendable {
        public var phase: Int
        public var slice: Int

        public init(phase: Int, slice: Int) {
            self.phase = phase
            self.slice = slice
        }
    }

    private struct Entry {
        weak var object: Object?
        var place: Place?
    }

    private var entries: [UUID: Entry] = [:]

    public init() {}

    /// The number of identifiers given, those of ROIs that are gone included.
    public var count: Int { entries.count }

    /// The identifier of `object`, which holds `held` (nil for none) and
    /// whose tie suggests `suggested`.
    ///
    /// The object keeps the identifier it holds, or takes the suggested one,
    /// unless another ROI that is still in the viewer (`isPresent`) has it:
    /// then it is a copy, and gets one from `mint`. An identifier whose ROI
    /// left the viewer goes to the object that now holds it, which is how a
    /// ROI put back by an undo is the ROI it was.
    public mutating func identifier(of object: Object, held: UUID?, suggested: UUID? = nil, place: Place? = nil,
                                    isPresent: (Object) -> Bool, mint: () -> UUID = { UUID() }) -> UUID {
        var identifier = held ?? suggested ?? mint()
        while let other = entries[identifier]?.object, other !== object, isPresent(other) {
            identifier = mint()
        }
        let known = entries[identifier]
        entries[identifier] = Entry(object: object, place: place ?? (known?.object === object ? known?.place : nil))
        return identifier
    }

    /// The ROI `identifier` names, while it lives.
    public func object(for identifier: UUID) -> Object? {
        entries[identifier]?.object
    }

    /// Where the ROI was last found; nil when that was never noted.
    public func place(for identifier: UUID) -> Place? {
        entries[identifier]?.place
    }

    public mutating func note(_ place: Place, for identifier: UUID) {
        entries[identifier]?.place = place
    }

    /// Forgets `identifier` when the ROI it names is gone or is the one at
    /// `address`: a ROI that left while another took its identifier leaves
    /// that one alone.
    public mutating func forget(_ identifier: UUID, objectAt address: UInt) {
        guard let entry = entries[identifier] else { return }
        if let object = entry.object, UInt(bitPattern: Unmanaged.passUnretained(object).toOpaque()) != address { return }
        entries[identifier] = nil
    }
}
