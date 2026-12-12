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
import IsiXImaging

extension SecondaryCaptureExport {
    public static let radiographAttributes: [UInt32] = [
        0x0018_1164, 0x0018_1114, 0x0028_0030, 0x0028_0A02, 0x0028_0A04
    ]

    /// Return the calibration for a stored radiograph. A nil result means
    /// the detector grid cannot be reconstructed for this output.
    static func radiographEdits(_ image: Image, source: Source) -> [Edit]? {
        let tags = source.keptValues
        func pair(_ tag: UInt32) -> SIMD2<Double>? {
            guard let values = tags[tag]?.components(separatedBy: "\\"), values.count == 2,
                  let row = Double(values[0].trimmingCharacters(in: .whitespaces)),
                  let column = Double(values[1].trimmingCharacters(in: .whitespaces)),
                  row > 0, column > 0, row.isFinite, column.isFinite else { return nil }
            return SIMD2(row, column)
        }
        guard let detector = pair(0x0018_1164) else { return nil }
        if isInPlace(of: source, image) {
            // Group 0018 survives the export. Restore only the removed group.
            return radiographAttributes.compactMap { tag in
                guard tag >> 16 == 0x0028, let value = tags[tag] else { return nil }
                return .put(tag, value)
            }
        }

        let pixel = pair(0x0028_0030)
        let calibration = tags[0x0028_0A02]
        let usesDetector = RadiographSpacing.isDetectorSpacing(pixel: pixel, detector: detector, calibration: calibration)
        let factor = tags[0x0018_1114].flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? 1
        guard factor > 0, factor.isFinite, image.spacingY > 0, image.spacingX > 0,
              image.spacingY.isFinite, image.spacingX.isFinite else { return nil }
        let output = SIMD2(Double(image.spacingY), Double(image.spacingX))
        let corrected = usesDetector && factor != 1 && source.hasImagePosition != true
        let original = corrected ? detector / factor : (pixel ?? detector)
        var ratio = detector / original
        if image.transform.quarterTurns % 2 != 0 { ratio = SIMD2(ratio.y, ratio.x) }
        func string(_ v: SIMD2<Double>) -> String {
            String(format: "%.9g\\%.9g", v.x, v.y)
        }
        var edits: [Edit] = [.put(0x0018_1164, string(output * ratio)), .put(0x0028_0030, string(output))]
        if corrected {
            edits += [.put(0x0028_0A02, "GEOMETRY"),
                      .put(0x0028_0A04, "Detector spacing divided by estimated radiographic magnification")]
        } else if let calibration {
            edits.append(.put(0x0028_0A02, calibration))
            if let description = tags[0x0028_0A04] { edits.append(.put(0x0028_0A04, description)) }
        }
        return edits
    }
}
