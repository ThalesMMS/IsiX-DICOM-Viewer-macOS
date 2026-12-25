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
import simd

/// Experimental review of a segmented thoracic or lumbar body. A candidate
/// requires verification on CT and gives no information about cause or age.
public enum VertebralCompression {
    public static let version = "VC1"
    public enum Outcome: String, Equatable, Sendable, Error {
        case candidate, noCandidate, numbering, incomplete, metal, unstable, context, missingCT
    }

    public static func assess(_ piece: AnatomyMaskReview.Piece,
                              among pieces: [AnatomyMaskReview.Piece],
                              hu: (Int) -> Float?) -> Outcome {
        switch measurements(piece, among: pieces) {
        case .failure(let reason): return reason
        case .success(let values):
            if let reason = checkCT(piece, hu: hu) { return reason }
            return classify(values)
        }
    }

    // Check the source voxels inside the current contour, not an interpolated
    // preview. Reject missing or uncalibrated data and high-density material.
    static func checkCT(_ piece: AnatomyMaskReview.Piece, hu: (Int) -> Float?) -> Outcome? {
        var dense = 0
        var sum = 0.0
        for i in piece.component.indices {
            guard let value = hu(i), value.isFinite else { return .missingCT }
            if value > 1800 {
                dense += 1
                if dense >= 3 { return .metal }
            }
            sum += Double(value)
        }
        let average = sum / Double(piece.component.indices.count)
        return (-100...900).contains(average) ? nil : .missingCT
    }

    static func measurements(_ piece: AnatomyMaskReview.Piece,
                             among pieces: [AnatomyMaskReview.Piece]) -> Result<[Double],Outcome> {
        switch piece.limitation {
        case .numbering: return .failure(.numbering)
        case .implant: return .failure(.metal)
        case .previousDeformity, .endplates: return .failure(.unstable)
        case nil: break
        }
        guard !piece.touchesBoundary else { return .failure(.incomplete) }
        guard let level = piece.level, let index = AnatomyMaskReview.levels.firstIndex(of: level),
              pieces.lazy.filter({ $0.level == level }).count == 1 else { return .failure(.numbering) }
        guard let body = piece.vertebra else { return .failure(.unstable) }

        // Only use immediately adjacent, measurable levels. A numbering
        // inversion or a missing neighbour is not evidence of compression.
        let midpoint = (body.lines[1].superior + body.lines[1].inferior) / 2
        var heights = [Double]()
        for adjacent in [index - 1,index + 1] where AnatomyMaskReview.levels.indices.contains(adjacent) {
            let matches = pieces.filter { $0.level == AnatomyMaskReview.levels[adjacent] }
            guard matches.count <= 1 else { return .failure(.numbering) }
            guard let other = matches.first, other.limitation == nil, !other.touchesBoundary,
                  let profile = other.vertebra else { continue }
            let center = (profile.lines[1].superior + profile.lines[1].inferior) / 2
            guard (midpoint.z - center.z) * Double(adjacent - index) > 0 else { return .failure(.numbering) }
            guard (6...65).contains(distance(midpoint, center)) else { continue }
            heights.append(profile.heights.sum() / 3)
        }
        guard !heights.isEmpty else { return .failure(.context) }

        let h = body.heights, expected = heights.reduce(0,+) / Double(heights.count)
        let mean = h.sum() / 3
        let depth = distance(body.lines[0].superior + body.lines[0].inferior,
                             body.lines[2].superior + body.lines[2].inferior) / 1.2
        guard depth > 0, piece.volumeMM3 > 0 else { return .failure(.unstable) }
        return .success([
            max(0, 1 - h.x / h.z),
            max(0, 1 - 2 * h.y / (h.x + h.z)),
            1 - mean / expected,
            mean / depth,
            log(piece.volumeMM3 / (mean * mean * mean)),
            body.spread.sum() / (3 * mean),
            Double(index)
        ])
    }

    // Fitted once on VerSe 2019 training bodies, with the decision offset
    // selected on validation. The order is anterior wedge, central depression,
    // shortening relative to adjacent levels, height/depth, volume relative to
    // height cubed, sagittal variation, level. The score is not a probability.
    private static let coefficients = [4.17841989, 12.75606961, 0.10113172, -3.80649543,
                                       1.76250330, -0.88424905, 0.05524882]
    static func classify(_ values: [Double]) -> Outcome {
        guard values.count == coefficients.count, values.allSatisfy(\.isFinite) else { return .unstable }
        guard max(values[0], values[1], values[2]) >= 0.10 else { return .noCandidate }
        let margin = zip(values, coefficients).reduce(-0.45710982) { $0 + $1.0 * $1.1 }
        return margin >= 0 ? .candidate : .noCandidate
    }
}
