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

/// DICOM PS3.3 C.7.6.2.1.1 defines the axes. C.7.6.1.1.1 gives their
/// abbreviations. A region changes the names, never the direction cosines.
public enum AnatomicalOrientation: Sendable, Equatable {
    case biped, head, trunk, proximalLimb, distalForelimb, distalHindlimb, distalLimb, unknown

    public var incomplete: Bool { self == .unknown || self == .distalLimb }

    public func letters(biped: OrientationLetters = .english) -> OrientationLetters {
        let y: (String, String), z: (String, String)
        switch self {
        case .biped: return biped
        case .head: y = ("V", "D"); z = ("CD", "R")
        case .trunk: y = ("V", "D"); z = ("CD", "CR")
        case .proximalLimb: y = ("CD", "CR"); z = ("DI", "PR")
        case .distalForelimb: y = ("PA", "D"); z = ("DI", "PR")
        case .distalHindlimb: y = ("PL", "D"); z = ("DI", "PR")
        case .distalLimb: y = ("", "D"); z = ("DI", "PR")
        case .unknown: y = ("", ""); z = ("", "")
        }
        return OrientationLetters(right: "RT", left: "LE", anterior: y.0, posterior: y.1,
                                  inferior: z.0, superior: z.1)
    }

    /// Prefer the coded region (PS3.16 CID 7483 and 4031) over Body Part
    /// Examined. Never infer the coordinate convention from the species.
    public init(type: String?, bodyPart: String?, scheme: String? = nil, code: String? = nil) {
        guard type?.trimmingCharacters(in: .whitespaces).uppercased() == "QUADRUPED" else {
            self = .biped
            return
        }
        if let code, !code.isEmpty {
            switch (scheme, code) {
            case ("SCT", "69536005"), ("SCT", "89546000"), ("SRT", "T-D1100"), ("SRT", "T-11100"):
                self = .head
            case ("SCT", "818981001"), ("SCT", "818982008"), ("SCT", "816094009"), ("SCT", "416550000"),
                 ("SCT", "416775004"), ("SCT", "816092008"), ("SCT", "18149002"), ("SCT", "45048000"),
                 ("SRT", "T-D3000"), ("SRT", "T-D4000"), ("SRT", "T-D1600"), ("SRT", "T-D6000"):
                self = .trunk
            case ("SCT", "16953009"), ("SCT", "71341001"), ("SCT", "24136001"), ("SCT", "85050009"),
                 ("SCT", "16982005"), ("SCT", "110536004"), ("SCT", "14975008"), ("SCT", "72696002"),
                 ("SCT", "110535000"), ("SRT", "T-12403"),
                 ("SRT", "T-15430"), ("SRT", "T-12710"), ("SRT", "T-15710"), ("SRT", "T-12410"),
                 ("SRT", "T-D2220"), ("SRT", "T-12701"), ("SRT", "T-D8500"), ("SRT", "T-D9200"):
                self = .proximalLimb
            case ("SCT", "8205005"), ("SCT", "13190002"), ("SCT", "419176008"), ("SCT", "36455000"),
                 ("SCT", "30518006"), ("SCT", "31329001"), ("SCT", "85562004"), ("SRT", "T-D8600"),
                 ("SRT", "T-D8640"), ("SRT", "T-D04F2"), ("SRT", "T-12540"), ("SRT", "T-D8700"):
                self = .distalForelimb
            case ("SCT", "113351006"), ("SCT", "416804009"), ("SCT", "280711000"), ("SCT", "75772009"),
                 ("SCT", "18525008"), ("SCT", "108371006"), ("SCT", "56459004"), ("SRT", "T-D9540"),
                 ("SRT", "T-D9713"), ("SRT", "T-12847"), ("SRT", "T-12761"), ("SRT", "T-D9700"):
                self = .distalHindlimb
            case ("SCT", "82680008"), ("SRT", "T-D0310"): self = .distalLimb
            default: self = .unknown
            }
            return
        }
        switch bodyPart?.trimmingCharacters(in: .whitespaces).uppercased() {
        case "HEAD", "SKULL", "BRAIN", "FACE", "JAW", "MANDIBLE", "MAXILLA", "ORBIT": self = .head
        case "TRUNK", "NECK", "CHEST", "THORAX", "ABDOMEN", "ABDOMENPELVIS", "PELVIS", "TAIL",
             "SPINE", "CSPINE", "TSPINE", "LSPINE", "SACRUM", "HEART", "LUNG": self = .trunk
        case "SHOULDER", "ARM", "HUMERUS", "ELBOW", "FOREARM", "RADIUS", "ULNA", "HIP", "FEMUR",
             "THIGH", "KNEE", "STIFLE", "TIBIA", "FIBULA", "PROXIMALLIMB": self = .proximalLimb
        case "FOREFOOT", "CARPUS", "METACARPUS", "HAND", "WRIST", "FINGER", "FOREPAW": self = .distalForelimb
        case "HINDFOOT", "TARSUS", "METATARSUS", "FOOT", "ANKLE", "TOE", "HINDPAW", "HOCK": self = .distalHindlimb
        case "DIGIT", "HOOF", "PAW", "DISTALLIMB": self = .distalLimb
        default: self = .unknown
        }
    }

    public init(dataset: DICOMAttributeSource, frame: Int) {
        let type = dataset.attributeValue(forKey: "0010,2210") as? String
        guard type?.trimmingCharacters(in: .whitespaces).uppercased() == "QUADRUPED" else {
            self = .biped
            return
        }
        func item(_ source: DICOMAttributeSource?, _ key: String, at index: Int = 0) -> DICOMAttributeSource? {
            guard let source, case .items(let items) = source.sequence(named: key), items.indices.contains(index)
            else { return nil }
            return items[index]
        }
        let perFrame = item(dataset, "Per-frameFunctionalGroupsSequence", at: frame)
        let shared = item(dataset, "SharedFunctionalGroupsSequence")
        let anatomy = item(perFrame, "FrameAnatomySequence") ?? item(shared, "FrameAnatomySequence")
        let region = item(anatomy, "AnatomicRegionSequence") ?? item(dataset, "AnatomicRegionSequence")
        self.init(type: type, bodyPart: dataset.attributeValue(forKey: "0018,0015") as? String,
                  scheme: region?.attributeValue(forKey: "0008,0102") as? String,
                  code: region?.attributeValue(forKey: "0008,0100") as? String)
    }
}

/// The letters that say which way a direction of the patient points (right or
/// left, anterior or posterior, inferior or superior), in the language the
/// viewer shows them in.
public struct OrientationLetters: Sendable, Equatable {
    public var right: String, left: String
    public var anterior: String, posterior: String
    public var inferior: String, superior: String

    public init(right: String, left: String, anterior: String, posterior: String, inferior: String, superior: String) {
        self.right = right
        self.left = left
        self.anterior = anterior
        self.posterior = posterior
        self.inferior = inferior
        self.superior = superior
    }

    /// The letters of the English catalogue, which are also its keys.
    public static let english = OrientationLetters(right: "R", left: "L", anterior: "A", posterior: "P", inferior: "I", superior: "S")

    /// The letters Patient Orientation (0020,0020) names a biped's directions
    /// with (PS3.3 C.7.6.1.1.1): head and foot, where a viewer writes superior
    /// and inferior. Those of a quadruped are the ones it is shown with.
    public static let bipedAttribute = OrientationLetters(right: "R", left: "L", anterior: "A", posterior: "P", inferior: "F", superior: "H")

    public enum Direction: Sendable, Equatable, CaseIterable {
        case right, left, anterior, posterior, inferior, superior

        public var opposite: Direction {
            switch self {
            case .right: .left
            case .left: .right
            case .anterior: .posterior
            case .posterior: .anterior
            case .inferior: .superior
            case .superior: .inferior
            }
        }
    }

    public func text(for direction: Direction) -> String {
        switch direction {
        case .right: right
        case .left: left
        case .anterior: anterior
        case .posterior: posterior
        case .inferior: inferior
        case .superior: superior
        }
    }

    /// The directions `text` names in these letters, in its order; nil when it
    /// is empty, holds anything else or names an axis twice.
    public func directions(of text: String) -> [Direction]? {
        // Match two-letter terms first. R is rostral, RT is right,
        // and the D of dorsal is also the first letter of DI (distal).
        let terms = Direction.allCases.map { (direction: $0, text: self.text(for: $0)) }
            .filter { !$0.text.isEmpty }.sorted { $0.text.count > $1.text.count }
        var remaining = text[...], result: [Direction] = []
        while !remaining.isEmpty {
            guard let term = terms.first(where: { remaining.hasPrefix($0.text) }),
                  !result.contains(term.direction), !result.contains(term.direction.opposite) else { return nil }
            result.append(term.direction)
            remaining = remaining.dropFirst(term.text.count)
        }
        return result.isEmpty ? nil : result
    }

    /// The letters of `vector` (x, y, z of the patient), or of its opposite when
    /// `inverted`: the component with the largest magnitude first, then the
    /// others, each only while it is above 0.2, at most three letters. A tie
    /// goes to x, then y. Empty when no component is above 0.2.
    public func text(_ vector: (Float, Float, Float), inverted: Bool) -> String {
        var result = ""
        Self.forEachDirection(vector, inverted: inverted) { result += text(for: $0) }
        return result
    }

    /// The term of the component of `vector` with the largest magnitude alone;
    /// empty when none is above 0.2, or when the region has no term for it.
    public func dominantText(_ vector: (Float, Float, Float), inverted: Bool) -> String {
        var dominant: Direction?
        Self.forEachDirection(vector, inverted: inverted) { dominant = dominant ?? $0 }
        return dominant.map { text(for: $0) } ?? ""
    }

    /// Orientation cube faces, in positive and negative axis pairs.
    public var faces: [String] { [left, right, posterior, anterior, superior, inferior] }

    public static func forEachDirection(_ vector: (Float, Float, Float), inverted: Bool, _ visit: (Direction) -> Void) {
        let x = inverted ? -vector.0 : vector.0
        let y = inverted ? -vector.1 : vector.1
        let z = inverted ? -vector.2 : vector.2

        var absX = abs(vector.0), absY = abs(vector.1), absZ = abs(vector.2)
        for _ in 0 ..< 3 {
            // The float is compared with the double 0.2, as the C did.
            if Double(absX) > 0.2 && absX >= absY && absX >= absZ {
                visit(x < 0 ? .right : .left); absX = 0
            } else if Double(absY) > 0.2 && absY >= absX && absY >= absZ {
                visit(y < 0 ? .anterior : .posterior); absY = 0
            } else if Double(absZ) > 0.2 && absZ >= absX && absZ >= absY {
                visit(z < 0 ? .inferior : .superior); absZ = 0
            } else {
                break
            }
        }
    }
}
