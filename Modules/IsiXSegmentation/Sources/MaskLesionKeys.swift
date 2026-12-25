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

/// What the lesion follow-up knows the labels of a mask layer by: where the
/// layer comes from, its voxels and labels, and where its slices lie. The
/// slices are counted along the normal of their plane: a stack turned end for
/// end, as a 3D window leaves it, lays the same segmentation in the other order
/// than the one it opens with.
public struct MaskLesionKeys: Sendable {
    private struct Order: Sendable { let digest: String, grid: String }

    private let layer: MaskLayer
    private let along: Order
    private let against: Order

    /// Nil for a layer whose slices have no positions.
    public init?(_ layer: MaskLayer) {
        guard let grid = layer.placement, let first = grid.origins.first, let last = grid.origins.last,
              let turned = MaskPlacement(orientation: grid.orientation, origins: grid.origins.reversed(),
                                         columnSpacing: grid.columnSpacing, rowSpacing: grid.rowSpacing,
                                         sliceThickness: grid.sliceThickness) else { return nil }
        let slices = Array(0..<layer.volume.slices), o = grid.orientation, span = last - first
        let laid = Order(digest: Self.digest(slices, of: layer), grid: String(describing: grid))
        let other = Order(digest: Self.digest(slices.reversed(), of: layer), grid: String(describing: turned))
        let normal = SIMD3(o[1] * o[5] - o[2] * o[4], o[2] * o[3] - o[0] * o[5], o[0] * o[4] - o[1] * o[3])
        self.layer = layer
        (along, against) = (span * normal).sum() >= 0 ? (laid, other) : (other, laid)
    }

    public func key(for label: MaskLabel) -> String { key(label, along) }

    /// The key an earlier version, which counted the slices as the stack did,
    /// gave the label on a stack that runs against the normal. On the other
    /// its key was the one of now.
    public func formerKey(for label: MaskLabel) -> String { key(label, against) }

    private func key(_ label: MaskLabel, _ order: Order) -> String {
        let source = layer.currentSeriesInstanceUID ?? layer.id.uuidString
        let name = layer.isSavedHere ? MaskSegmentPlan.readBackName(of: label) : label.name
        var fields = [source, order.digest, String(label.value), name, order.grid]
        if let contrast = layer.anatomyReview?.contrast.rawValue { fields.append(contrast) }
        return lesionFingerprint(fields)
    }

    /// A layer saved here has the bytes its file gives back, so that it is the
    /// same source when it is loaded again; one read from a file has its own.
    private static func digest(_ slices: [Int], of layer: MaskLayer) -> String {
        var hash = SHA256()
        for slice in slices {
            hash.update(data: layer.isSavedHere ? MaskSegmentPlan.readBack(slice: slice, of: layer.volume, labels: layer.labels)
                : layer.volume.plane(slice))
        }
        return Data(hash.finalize()).base64EncodedString()
    }

    /// From each key of a layer no file held to the one it has as `saved`, the
    /// same voxels and labels in a segmentation. A layer that already was a
    /// segmentation keeps its links: they name the file it came from.
    public static func moved(from layer: MaskLayer, to saved: MaskLayer) -> [String: String] {
        guard layer.currentSeriesInstanceUID == nil, saved.currentSeriesInstanceUID != nil,
              let old = MaskLesionKeys(layer), let new = MaskLesionKeys(saved) else { return [:] }
        return Dictionary(uniqueKeysWithValues: layer.labels.map { (old.key(for: $0), new.key(for: $0)) })
    }
}
