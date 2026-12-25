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

/// Why a mask layer, its labels or its voxels were refused. Nothing changed.
public enum MaskLayerError: Error, Equatable, Sendable {
    /// A viewer holds `maximum` layers already.
    case tooManyLayers(maximum: Int)
    /// No layer has this identifier: it was removed, or its series left the viewer.
    case layerNotFound
    /// The voxels do not have the size or the kind of the volume they belong to.
    case dimensionMismatch
    /// A value out of its range; the text says which.
    case invalidValue(String)
}

/// The labels of a mask: one integer per voxel of the grid of a series,
/// `columns` by `rows` by `slices`, slice after slice and row after row, in
/// the machine's byte order; 0 is no label. Eight bits hold up to 255 labels,
/// sixteen up to 65535.
///
/// The bytes are the caller's `Data`, adopted as they are: a volume of
/// 512 x 512 x 500 is 125 MiB at eight bits and is not copied when it is laid,
/// nor when a slice of it is drawn. Changing slices of it copies the whole
/// volume once if the caller still holds the same bytes.
public struct MaskLabelVolume: Sendable {
    public enum Storage: Sendable {
        case uint8(Data)
        case uint16(Data)

        public var bytesPerLabel: Int {
            switch self {
            case .uint8: return 1
            case .uint16: return 2
            }
        }

        public var data: Data {
            switch self {
            case .uint8(let data), .uint16(let data): return data
            }
        }

        /// The largest label the storage holds.
        public var maximumLabel: Int { bytesPerLabel == 1 ? Int(UInt8.max) : Int(UInt16.max) }

        func sameKind(as other: Storage) -> Bool { bytesPerLabel == other.bytesPerLabel }
    }

    public let columns: Int
    public let rows: Int
    public let slices: Int
    public private(set) var storage: Storage

    public init(columns: Int, rows: Int, slices: Int, storage: Storage) throws {
        guard columns > 0, rows > 0, slices > 0,
              let expected = Self.byteCount(columns: columns, rows: rows, slices: slices, bytesPerLabel: storage.bytesPerLabel),
              storage.data.count == expected else { throw MaskLayerError.dimensionMismatch }
        self.columns = columns
        self.rows = rows
        self.slices = slices
        self.storage = storage
    }

    /// The bytes of a grid, or nil when they do not fit in an `Int`.
    public static func byteCount(columns: Int, rows: Int, slices: Int, bytesPerLabel: Int) -> Int? {
        var total = bytesPerLabel
        for factor in [columns, rows, slices] {
            let (product, overflow) = total.multipliedReportingOverflow(by: factor)
            guard !overflow, factor >= 0 else { return nil }
            total = product
        }
        return total
    }

    public var bytesPerLabel: Int { storage.bytesPerLabel }

    /// The bytes of one slice.
    public var planeByteCount: Int { columns * rows * bytesPerLabel }

    /// The labels of `slice`, row after row: a view of the volume's own bytes,
    /// not a copy. Read them with `withUnsafeBytes`; their indices are those
    /// of the volume's bytes.
    public func plane(_ slice: Int) -> Data {
        precondition((0..<slices).contains(slice), "slice \(slice) is outside the volume")
        let data = storage.data
        let start = data.startIndex + slice * planeByteCount
        return data[start..<(start + planeByteCount)]
    }

    /// The same labels with the slices from the other end.
    func turned() throws -> MaskLabelVolume {
        var data = Data(capacity: storage.data.count)
        for slice in (0..<slices).reversed() { data.append(plane(slice)) }
        return try MaskLabelVolume(columns: columns, rows: rows, slices: slices,
                                   storage: bytesPerLabel == 1 ? .uint8(data) : .uint16(data))
    }

    /// Replaces the labels of `range`, whole slices, with `storage`, which
    /// holds exactly those slices in the volume's kind.
    public mutating func replace(slices range: Range<Int>, with replacement: Storage) throws {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= slices, replacement.sameKind(as: storage),
              replacement.data.count == planeByteCount * range.count else { throw MaskLayerError.dimensionMismatch }
        // The volume's bytes are taken out of the enumeration before they are
        // changed, so that they are copied only when someone else holds them.
        let wide = storage.bytesPerLabel == 2
        let start = storage.data.startIndex + range.lowerBound * planeByteCount
        var data = storage.data
        storage = .uint8(Data())
        data.replaceSubrange(start..<(start + replacement.data.count), with: replacement.data)
        storage = wide ? .uint16(data) : .uint8(data)
    }
}
