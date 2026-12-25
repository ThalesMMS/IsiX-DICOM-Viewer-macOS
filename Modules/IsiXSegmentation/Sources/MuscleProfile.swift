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

/// Match the actual task names, including laterality. A segment number can
/// change in a binary SEG and is never used to deduce anatomy.
public enum MuscleProfile: String, Sendable {
    case head = "head_muscles"
    case abdomen = "abdominal_muscles"

    private static func bilateral(_ terms: [String]) -> [String] {
        terms.flatMap { [$0 + "_right", $0 + "_left"] }
    }

    private static let headParts = bilateral([
        "masseter", "temporalis", "lateral_pterygoid", "medial_pterygoid", "digastric"
    ]) + ["tongue"]
    private static let abdomenParts = bilateral([
        "pectoralis_major", "rectus_abdominis", "serratus_anterior", "latissimus_dorsi",
        "trapezius", "external_oblique", "internal_oblique", "erector_spinae",
        "transversospinalis", "psoas_major", "quadratus_lumborum"
    ])

    public var names: [String] { self == .head ? Self.headParts : Self.abdomenParts }
    public var right: Int { names.count + 1 }
    public var left: Int { names.count + 2 }

    public func slot(_ label: MaskLabel) -> Int? {
        let key = label.name.lowercased().replacingOccurrences(of: " ", with: "_")
        return names.firstIndex(of: key).map { $0 + 1 }
    }

    func side(of slot: Int) -> Int? {
        guard names.indices.contains(slot - 1) else { return nil }
        let key = names[slot - 1]
        if key.hasSuffix("_right") { return right }
        if key.hasSuffix("_left") { return left }
        return nil
    }

    /// Odd slots are right, even slots left. The final tongue slot is midline.
    func includingSides(_ bits: UInt32) -> UInt32 {
        let paired = bits & ((1 << (self == .head ? 11 : 23)) - 1)
        var result = bits
        if paired & 0xAAAAAAAA != 0 { result |= 1 << right }
        if paired & 0x55555554 != 0 { result |= 1 << left }
        return result
    }

    /// Paint only over background or erase this label. Preserve every other
    /// label even where the brush overlaps a neighbouring muscle.
    public func correctedPlane(layer: MaskLayer, slice: Int, plane: Data, label: Int,
                               x: Int, y: Int, adding: Bool) throws -> Data {
        let volume = layer.volume, width = volume.columns, stride = volume.bytesPerLabel
        guard (0..<volume.slices).contains(slice), plane.count == volume.rows * width * stride,
              (0..<width).contains(x), (0..<volume.rows).contains(y),
              layer.labels.contains(where: { $0.value == label && slot($0) != nil }) else {
            throw MaskRegions.Failure.incompatible
        }
        var copy = plane
        copy.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
            for row in max(0,y - 2)...min(volume.rows - 1,y + 2) {
                for col in max(0,x - 2)...min(width - 1,x + 2) {
                    guard (row-y)*(row-y) + (col-x)*(col-x) <= 4 else { continue }
                    let index = (row * width + col) * stride
                    let old = stride == 2 ? Int(p.loadUnaligned(fromByteOffset: index, as: UInt16.self)) : Int(p[index])
                    guard old == (adding ? 0 : label) else { continue }
                    let new = adding ? label : 0
                    if stride == 1 { p[index] = UInt8(new) }
                    else { p.storeBytes(of: UInt16(new), toByteOffset: index, as: UInt16.self) }
                }
            }
        }
        return copy
    }
}

extension SpineLevels {
    /// A hidden, ambiguous or conflicting level is left to manual selection.
    public var suggestedL3: Int? {
        guard let index = landmarks.indices.first(where: { displayed($0) == "L3" }) else { return nil }
        return landmarks[index].location.z
    }
}
