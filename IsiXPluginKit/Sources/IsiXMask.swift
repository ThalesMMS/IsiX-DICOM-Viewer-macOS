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

/// A coded concept, as DICOM codes the category and the type of a segment:
/// a code value, its coding scheme (`SCT` for SNOMED CT) and its meaning.
public struct IsiXCodedConcept: Sendable, Hashable {
    public var value: String
    public var scheme: String
    public var meaning: String

    public init(value: String, scheme: String, meaning: String) {
        self.value = value
        self.scheme = scheme
        self.meaning = meaning
    }
}

/// One label of a mask layer: the value its voxels hold, from 1 (0 is the
/// background), its name and colour, and how it is shown.
public struct IsiXMaskLabel: Sendable, Hashable {
    public var value: Int
    public var name: String
    public var color: IsiXROIColor
    /// A name the labels of one structure share: a plugin shows or hides a
    /// group by updating its labels.
    public var group: String?
    public var category: IsiXCodedConcept?
    public var type: IsiXCodedConcept?
    public var isVisible: Bool
    /// From 0 to 1, times the layer's opacity; nil is 1.
    public var opacity: Double?

    public init(value: Int, name: String, color: IsiXROIColor, group: String? = nil, category: IsiXCodedConcept? = nil,
                type: IsiXCodedConcept? = nil, isVisible: Bool = true, opacity: Double? = nil) {
        self.value = value
        self.name = name
        self.color = color
        self.group = group
        self.category = category
        self.type = type
        self.isVisible = isVisible
        self.opacity = opacity
    }
}

/// The labels of a mask: one integer per voxel of the series' grid, the
/// columns and rows of its images by its number of slices, slice after slice
/// in the order of the viewer's slices and row after row, in the machine's
/// byte order. 0 is no label. `uint8` holds up to 255 labels, `uint16` up to
/// 65535.
///
/// The application keeps the bytes it is given without copying them: build
/// them in a task, off the main actor, and hand them over.
public struct IsiXLabelVolume: Sendable {
    public enum Storage: Sendable {
        case uint8(Data)
        case uint16(Data)

        /// 1 or 2.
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

        /// The largest label value the storage holds: 255 or 65535.
        public var maximumLabel: Int { bytesPerLabel == 1 ? 255 : 65535 }
    }

    public let columns: Int
    public let rows: Int
    public let slices: Int
    public let storage: Storage

    /// Throws `dimensionMismatch` unless the storage holds exactly
    /// `columns * rows * slices` labels.
    public init(columns: Int, rows: Int, slices: Int, storage: Storage) throws {
        var expected = storage.bytesPerLabel
        for factor in [columns, rows, slices] {
            let (product, overflow) = expected.multipliedReportingOverflow(by: factor)
            guard factor > 0, !overflow else { throw IsiXPluginError.dimensionMismatch }
            expected = product
        }
        guard storage.data.count == expected else { throw IsiXPluginError.dimensionMismatch }
        self.columns = columns
        self.rows = rows
        self.slices = slices
        self.storage = storage
    }
}

/// Identifies one mask layer of a viewer while it is laid.
public struct IsiXMaskLayerID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID

    @_spi(IsiXHost)
    public init(rawValue: UUID) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue.uuidString }
}

/// A mask layer to lay over a viewer's series with
/// `IsiXViewer.addMaskLayer(_:)`.
public struct IsiXMaskLayerDraft: Sendable {
    public var name: String
    public var labels: [IsiXMaskLabel]
    public var volume: IsiXLabelVolume
    /// The phase of a 4D series the labels are of; nil is the phase shown.
    public var phase: Int?
    /// From 0 to 1, times each label's opacity.
    public var opacity: Double
    public var isVisible: Bool
    /// Where the images the labels were computed from lay when they were
    /// read, one for each slice of the volume: `IsiXVolume.geometries`, or the
    /// geometry of each image. With it, `addMaskLayer(_:)` throws
    /// `staleImage` when an image of the viewer lies elsewhere now. Needs the
    /// `viewer.source` capability.
    public var sourceGeometry: [IsiXImageGeometry]?

    public init(name: String, labels: [IsiXMaskLabel], volume: IsiXLabelVolume, phase: Int? = nil, opacity: Double = 0.5,
                isVisible: Bool = true) {
        self.name = name
        self.labels = labels
        self.volume = volume
        self.phase = phase
        self.opacity = opacity
        self.isVisible = isVisible
    }
}

/// What `IsiXViewer.updateMaskLayer(_:_:)` changes; nil leaves it as it is.
/// The voxels change with `replaceMaskVoxels(_:slices:with:)`.
public struct IsiXMaskLayerUpdate: Sendable {
    public var name: String?
    public var opacity: Double?
    public var isVisible: Bool?
    /// Each label takes the place of the layer's label of the same value, or
    /// joins the layer's labels; the labels not given stay as they are.
    /// Hiding one label of a hundred is an update with that label alone.
    public var labels: [IsiXMaskLabel]?

    public init(name: String? = nil, opacity: Double? = nil, isVisible: Bool? = nil, labels: [IsiXMaskLabel]? = nil) {
        self.name = name
        self.opacity = opacity
        self.isVisible = isVisible
        self.labels = labels
    }
}

/// A mask layer of a viewer, copied when it was read. Its label volume is
/// not copied out: a plugin keeps its own.
public struct IsiXMaskLayer: Sendable, Hashable {
    public var id: IsiXMaskLayerID
    public var name: String
    /// In the order of their values.
    public var labels: [IsiXMaskLabel]
    /// The phase of the series the layer lies on.
    public var phase: Int
    public var columns: Int
    public var rows: Int
    public var slices: Int
    /// 1 or 2.
    public var bytesPerLabel: Int
    public var opacity: Double
    public var isVisible: Bool
    /// The series the layer was saved as, once it was saved.
    public var savedSeriesInstanceUID: String?

    @_spi(IsiXHost)
    public init(id: IsiXMaskLayerID, name: String, labels: [IsiXMaskLabel], phase: Int, columns: Int, rows: Int, slices: Int,
                bytesPerLabel: Int, opacity: Double, isVisible: Bool, savedSeriesInstanceUID: String?) {
        self.id = id
        self.name = name
        self.labels = labels
        self.phase = phase
        self.columns = columns
        self.rows = rows
        self.slices = slices
        self.bytesPerLabel = bytesPerLabel
        self.opacity = opacity
        self.isVisible = isVisible
        self.savedSeriesInstanceUID = savedSeriesInstanceUID
    }
}

/// How `IsiXViewer.saveMaskLayer(_:as:progress:)` writes a layer as a DICOM
/// segmentation object.
public struct IsiXSegmentationOptions: Sendable, Equatable {
    public enum Encoding: String, Sendable, Equatable {
        /// One frame for each slice, each voxel holding its label (Label Map
        /// Segmentation Storage). Every label keeps its value.
        case labelMap
        /// One bit-per-pixel frame for each label and slice that holds it
        /// (Segmentation Storage, BINARY), for software that reads no label
        /// map. The labels present are numbered from 1 in the order of their
        /// values; read back, a label's value is that number.
        case binary
    }

    public var encoding: Encoding
    /// The series description; nil is the layer's name.
    public var seriesDescription: String?
    /// The algorithm that made the labels. Without a name the segments are
    /// written as made by hand; with a name, as made automatically by it, and
    /// with a version too, the algorithm is identified with both.
    public var algorithmName: String?
    public var algorithmVersion: String?

    public init(encoding: Encoding = .labelMap, seriesDescription: String? = nil, algorithmName: String? = nil,
                algorithmVersion: String? = nil) {
        self.encoding = encoding
        self.seriesDescription = seriesDescription
        self.algorithmName = algorithmName
        self.algorithmVersion = algorithmVersion
    }
}

/// A segmentation series of the database, read from its header only.
public struct IsiXSegmentationSummary: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case labelMap
        case binary
        case fractional
    }

    public var seriesInstanceUID: String
    public var seriesDescription: String
    public var kind: Kind
    /// The segments it declares, without the background.
    public var segmentCount: Int
    public var date: Date?

    @_spi(IsiXHost)
    public init(seriesInstanceUID: String, seriesDescription: String, kind: Kind, segmentCount: Int, date: Date?) {
        self.seriesInstanceUID = seriesInstanceUID
        self.seriesDescription = seriesDescription
        self.kind = kind
        self.segmentCount = segmentCount
        self.date = date
    }
}

/// A segmentation series read as mask layer drafts, and whether all of it
/// found room in them: what
/// `IsiXDatabase.readSegmentationResult(seriesInstanceUID:ontoSeries:phase:progress:)`
/// returns.
public struct IsiXSegmentationReadResult: Sendable {
    /// The drafts, as `readSegmentation(seriesInstanceUID:ontoSeries:phase:progress:)` returns them.
    public var drafts: [IsiXMaskLayerDraft]
    /// True when segments that overlap needed more than the four layers a
    /// viewer holds: the last draft took the rest over what it held, so
    /// where they overlap only the segment laid last is there, and a further
    /// object of the series was left out. False when every segment is in the
    /// drafts whole.
    public var isIncomplete: Bool

    @_spi(IsiXHost)
    public init(drafts: [IsiXMaskLayerDraft], isIncomplete: Bool) {
        self.drafts = drafts
        self.isIncomplete = isIncomplete
    }
}
