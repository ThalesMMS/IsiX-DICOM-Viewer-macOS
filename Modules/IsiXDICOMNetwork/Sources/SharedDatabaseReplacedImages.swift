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

/// `RMIMG`: images a client of a shared database gave to another study, by an
/// edit of their patient or Study Instance UID, or other identifiers of their
/// own: a Series or a SOP Instance UID. The edited files arrive in an upload,
/// which only adds; this takes the images they replace out of the study they
/// were in, once the server has those that take their place.
///
/// Without images it changes nothing, and asks whether the server has the study
/// and knows the request, before the client edits a file.
public struct SharedDatabaseReplacedImages: Sendable, Equatable {
    /// How many images the client names in one request.
    public static let maximumInstances = 400

    /// An image that is replaced: its identifiers in the index, an empty one
    /// when it has none, and those of the edited file.
    public struct Image: Sendable, Hashable, Codable {
        public struct Identifiers: Sendable, Hashable, Codable {
            /// The Series Instance UID.
            public var series: String
            /// The SOP Instance UID. All the frames of one go.
            public var instance: String

            /// Without the padding a file has after a UID, which an index can keep.
            public init(series: String, instance: String) {
                let padding = CharacterSet(charactersIn: "\0 ")
                self.series = series.trimmingCharacters(in: padding)
                self.instance = instance.trimmingCharacters(in: padding)
            }
        }

        public var former: Identifiers
        public var new: Identifiers

        /// The same `new` identifiers for an image that only changes study.
        public init(former: Identifiers, new: Identifiers) {
            self.former = former
            self.new = new
        }

        /// Whether the edit gave it other identifiers: it may then be in the study it was in.
        public var isRenamed: Bool { former != new }
    }

    /// The study they are in.
    public var studyInstanceUID: String
    /// Its patient identifier in the index; nil when it has none.
    public var patientUID: String?
    public var images: [Image]

    public init(studyInstanceUID: String, patientUID: String?, images: [Image]) {
        self.studyInstanceUID = studyInstanceUID
        self.patientUID = patientUID
        self.images = images
    }

    /// The parameters as they come, the images in one string: four identifiers of each.
    init(studyInstanceUID: String, patientUID: String?, list: String?) {
        let uids = list?.split(separator: "\\", omittingEmptySubsequences: false).map(String.init) ?? []
        self.init(studyInstanceUID: studyInstanceUID, patientUID: patientUID, images: stride(from: 0, to: uids.count - 3, by: 4).map {
            Image(former: .init(series: uids[$0], instance: uids[$0 + 1]), new: .init(series: uids[$0 + 2], instance: uids[$0 + 3]))
        })
    }

    /// The request, with its command. nil goes as a string of no length.
    public var request: Data {
        var data = Data(SharedDatabaseCommand.replacedImages.rawValue.utf8) + [0]
        let uids = images.flatMap { [$0.former.series, $0.former.instance, $0.new.series, $0.new.instance] }
        // The separator is in no valid UID; one that has it names no image there.
        let list: String? = uids.isEmpty ? nil : uids.map { $0.replacingOccurrences(of: "\\", with: "") }.joined(separator: "\\")
        for value in [studyInstanceUID, patientUID, list] {
            guard let value else {
                data.append(SharedDatabaseReply.integer(0))
                continue
            }
            let bytes = value.utf8.filter { $0 != 0 } + [0]
            data.append(SharedDatabaseReply.integer(UInt32(truncatingIfNeeded: bytes.count)))
            data.append(contentsOf: bytes)
        }
        return data
    }

    /// What the server answered.
    public enum Answer: Sendable, Equatable {
        /// The images are gone from the study, or stay for good: there are no
        /// others that take their place.
        case done
        /// The index has no such study.
        case unknownStudy
        /// The connection failed, the index was not saved, or the server does
        /// not know the request.
        case unanswered

        public init(_ reply: Data?) {
            guard let reply, reply.count == 4 else { self = .unanswered; return }
            self = reply.elementsEqual(SharedDatabaseReply.answer(true)) ? .done : .unknownStudy
        }
    }
}

/// What a client still has to ask the server to take out of its studies: the
/// images replaced by files that are on their way there, or have arrived when
/// the request that follows them got no answer.
public struct SharedDatabaseReplacedImagesQueue: Sendable, Equatable, Codable {
    /// An image that leaves a study, or its place in it.
    public struct Image: Sendable, Equatable, Codable {
        /// The edited file.
        public var path: String
        public var image: SharedDatabaseReplacedImages.Image
        /// The study it was in, and its patient.
        public var studyInstanceUID: String
        public var patientUID: String?

        public init(path: String, image: SharedDatabaseReplacedImages.Image, studyInstanceUID: String, patientUID: String?) {
            self.path = path
            self.image = image
            self.studyInstanceUID = studyInstanceUID
            self.patientUID = patientUID
        }
    }

    private var onTheirWay: [Image] = []
    private var arrived: [Image] = []

    public init() {}

    var isEmpty: Bool { onTheirWay.isEmpty && arrived.isEmpty }

    /// Forgets the images whose files have not arrived and are not among `paths`.
    mutating func forget(waitingFor paths: Set<String>) {
        onTheirWay.removeAll { !paths.contains($0.path) }
    }

    /// Whether files arrived whose former images the server still has.
    public var hasArrived: Bool { !arrived.isEmpty }

    /// `image` is leaving its place for one in the study of `studyInstanceUID`
    /// and `patientUID`. One that comes back to a place it was still to be taken
    /// out of stays there. A file edited again before it was sent arrives as the
    /// last edit left it, and that is what takes the place of the first image.
    public mutating func add(_ image: Image, goingTo studyInstanceUID: String?, patientUID: String?) {
        func comesBack(_ other: Image) -> Bool {
            other.image.former == image.image.new && other.studyInstanceUID == studyInstanceUID && other.patientUID == patientUID
        }
        onTheirWay.removeAll { comesBack($0) || $0 == image }
        arrived.removeAll(where: comesBack)
        for index in onTheirWay.indices where onTheirWay[index].path == image.path && onTheirWay[index].image.new == image.image.former {
            onTheirWay[index].image.new = image.image.new
        }
        onTheirWay.append(image)
    }

    /// The server filed the files at `paths`.
    public mutating func filed(_ paths: [String]) {
        let paths = Set(paths)
        arrived += onTheirWay.filter { paths.contains($0.path) }
        onTheirWay.removeAll { paths.contains($0.path) }
    }

    /// The images whose files arrived, which no longer wait.
    public mutating func take() -> [Image] {
        defer { arrived = [] }
        return arrived
    }

    /// Images of `take` whose request got no answer: they wait for the next.
    public mutating func keep(_ images: [Image]) { arrived += images }

    /// The requests for `images`: a study in each, and no more images than one takes.
    public static func requests(for images: [Image]) -> [(request: SharedDatabaseReplacedImages, images: [Image])] {
        var studies: [[Image]] = []
        for image in images {
            if let at = studies.firstIndex(where: {
                $0[0].studyInstanceUID == image.studyInstanceUID && $0[0].patientUID == image.patientUID && $0.count < SharedDatabaseReplacedImages.maximumInstances
            }) {
                studies[at].append(image)
            } else {
                studies.append([image])
            }
        }
        return studies.map { images in
            (.init(studyInstanceUID: images[0].studyInstanceUID, patientUID: images[0].patientUID, images: images.map(\.image)), images)
        }
    }
}
