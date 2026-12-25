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
@testable import IsiXSegmentation

/// The study adapter receives one isolated, labelled body per temporary crop.
/// All projected heights, feature extraction and predictions use the module.
private struct Crop: Decodable {
    var level: Int
    var x, y, z: Int
    var origin: [Double]
    var ct: Bool
}
private struct Reading: Encodable {
    var level: Int
    var result: String
    var features: [Double]?
    var heights: [Double]?
}
private let root = URL(fileURLWithPath: CommandLine.arguments[1])
private let crops = try JSONDecoder().decode([Crop].self, from: Data(contentsOf: root.appendingPathComponent("crops.json")))
private var pieces = [AnatomyMaskReview.Piece]()
private var images = [String: [Float]]()
private let key = MaskVolumeKey(studyInstanceUID: "1", seriesInstanceUID: "2", frameOfReferenceUID: "3", phase: 0)
for crop in crops {
    let name = AnatomyMaskReview.levels[crop.level]
    let bytes = try Data(contentsOf: root.appendingPathComponent(name + ".mask"))
    let volume = try MaskLabelVolume(columns: crop.x, rows: crop.y, slices: crop.z, storage: .uint8(bytes))
    let origins = (0..<crop.z).map { i in SIMD3(crop.origin[0],crop.origin[1],crop.origin[2]+Double(i)) }
    let placement = MaskPlacement(orientation: [1,0,0,0,1,0], origins: origins, columnSpacing: 1, rowSpacing: 1)
    func layer(_ label: String) throws -> MaskLayer {
        try MaskLayer(name: label, key: key, volume: volume, labels: [
            MaskLabel(value: 1, name: label, red: 1, green: 0, blue: 0)
        ], placement: placement)
    }
    let source = try layer("Vertebral body")
    let review = try AnatomyMaskReview(source: source, label: source.labels[0], context: layer(name + " vertebra"))
    guard review.pieces.count == 1, let item = review.pieces.first, item.level == name else {
        throw AnatomyMaskReview.Failure.label
    }
    pieces.append(item)
    if crop.ct {
        let data = try Data(contentsOf: root.appendingPathComponent(name + ".hu"))
        guard data.count == bytes.count * 4 else { throw AnatomyMaskReview.Failure.geometry }
        images[name] = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}
private let readings = pieces.map { piece -> Reading in
    let level = AnatomyMaskReview.levels.firstIndex(of: piece.level!)!
    switch VertebralCompression.measurements(piece, among: pieces) {
    case .failure(let reason): return Reading(level: level, result: reason.rawValue)
    case .success(let features):
        let h = piece.vertebra!.heights
        let image = images[piece.level!]
        let result = image == nil ? "features" : VertebralCompression.assess(piece, among: pieces) { image?[$0] }.rawValue
        return Reading(level: level, result: result, features: features, heights: [h.x,h.y,h.z])
    }
}
FileHandle.standardOutput.write(try JSONEncoder().encode(readings))
