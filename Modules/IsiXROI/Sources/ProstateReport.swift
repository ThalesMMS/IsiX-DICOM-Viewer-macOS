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

/// A reader's observations. No category or negative finding is inferred.
public struct ProstateReport: Codable, Equatable, Sendable {
    public enum Field: String, Codable, Sendable {
        case indication, technique, comparison, prostateSize, psaDensity, quality, hemorrhage
        case peripheralZone, transitionZone, extensionAssessment, bundles, vesicles, nodes, otherOrgans, impression
        case location, size, t2, diffusion, contrast, margin
        public static let study: [Self] = [.indication, .technique, .comparison, .prostateSize, .psaDensity,
                                          .quality, .hemorrhage, .peripheralZone, .transitionZone, .extensionAssessment,
                                          .bundles, .vesicles, .nodes, .otherOrgans, .impression]
        public static let lesion: [Self] = [.location, .size, .t2, .diffusion, .contrast, .margin]
    }

    public struct Findings: Codable, Equatable, Sendable {
        public var fields: [Field: String] = [:]
        public var category: Int?
        public init() {}
    }

    public struct Source: Codable, Equatable, Hashable, Sendable {
        public let studyKey: String
        public let seriesUID: String
        public let instanceUID: String
        /// Zero-based DICOM frame, independent of the current viewer's slice order.
        public let frame: Int
        public let roi: UUID

        public init(studyKey: String, seriesUID: String, instanceUID: String, frame: Int, roi: UUID) {
            self.studyKey = studyKey
            self.seriesUID = seriesUID
            self.instanceUID = instanceUID
            self.frame = frame
            self.roi = roi
        }
    }

    public struct Illustration: Codable, Equatable, Sendable {
        public let source: Source
        public let fingerprint: String
        public let caption: String
        public let image: Data

        public init(source: Source, fingerprint: String, caption: String, image: Data) {
            self.source = source
            self.fingerprint = fingerprint
            self.caption = caption
            self.image = image
        }
    }

    public struct Lesion: Codable, Equatable, Sendable {
        public var findings = Findings()
        public var images: [Illustration] = []
        public init() {}
    }

    /// The study and patient a draft was saved for, in words that outlive its key.
    public struct Owner: Codable, Equatable, Sendable {
        public let studyInstanceUID: String
        public let patientID: String
        /// The patient as shown to the reader who has to recognize them.
        public let patient: String

        public init(studyInstanceUID: String, patientID: String, patient: String) {
            self.studyInstanceUID = studyInstanceUID
            self.patientID = patientID
            self.patient = patient
        }
    }

    public let studyKey: String
    /// Nil in the drafts of the versions that did not record it.
    public private(set) var owner: Owner?
    public var findings = Findings()
    public var lesions: [Lesion] = []

    public init(studyKey: String) { self.studyKey = studyKey }

    /// The same draft under another key, which every linked image carries too.
    public func rekeyed(to key: String, owner: Owner) -> Self {
        var result = Self(studyKey: key)
        result.owner = owner
        result.findings = findings
        result.lesions = lesions
        for lesion in lesions.indices {
            result.lesions[lesion].images = lesions[lesion].images.map {
                let source = Source(studyKey: key, seriesUID: $0.source.seriesUID, instanceUID: $0.source.instanceUID,
                                    frame: $0.source.frame, roi: $0.source.roi)
                return Illustration(source: source, fingerprint: $0.fingerprint, caption: $0.caption, image: $0.image)
            }
        }
        return result
    }

    public enum Review: Error, Equatable {
        case study, invalid, duplicate, edited, missing
    }

    public func validate(for key: String) throws {
        guard !key.isEmpty, key == studyKey else { throw Review.study }
        var seen = Set<Source>()
        for part in [findings] + lesions.map(\.findings) {
            if let score = part.category, !(1...5).contains(score) { throw Review.invalid }
        }
        for image in lesions.flatMap(\.images) {
            let id = image.source
            guard id.studyKey == key else { throw Review.study }
            guard !id.seriesUID.isEmpty, !id.instanceUID.isEmpty, id.frame >= 0,
                  !image.fingerprint.isEmpty, !image.image.isEmpty else { throw Review.invalid }
            guard seen.insert(id).inserted else { throw Review.duplicate }
        }
    }

    /// Each attachment must resolve uniquely on its original frame.
    /// A text-only lesion needs an explicit new association before export.
    public func verify(for key: String, fingerprints: (Source) -> [String]) throws {
        try validate(for: key)
        for lesion in lesions {
            guard !lesion.images.isEmpty else { throw Review.missing }
            for image in lesion.images {
                let matches = fingerprints(image.source)
                guard !matches.isEmpty else { throw Review.missing }
                guard matches.count == 1 else { throw Review.duplicate }
                guard matches[0] == image.fingerprint else { throw Review.edited }
            }
        }
    }
}
