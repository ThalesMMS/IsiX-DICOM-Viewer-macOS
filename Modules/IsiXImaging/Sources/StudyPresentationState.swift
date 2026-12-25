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

/// A presentation state that came with a study, as a viewer offers it: what its
/// author called it and the images it is of. The file is read by the
/// application; which states belong to the images shown is decided here.
public struct StudyPresentationState: Equatable, Sendable {

    /// An object the state refers to, and the frames of it, counted from 1; nil for every frame.
    public struct Reference: Equatable, Sendable {
        public let sopInstanceUID: String
        public let frames: [Int]?

        public init(sopInstanceUID: String, frames: [Int]?) {
            self.sopInstanceUID = sopInstanceUID
            self.frames = frames
        }
    }

    /// An image a viewer shows: its object and the frame, counted from 1.
    public struct ShownImage: Hashable, Sendable {
        public let sopInstanceUID: String
        public let frame: Int

        public init(sopInstanceUID: String, frame: Int) {
            self.sopInstanceUID = sopInstanceUID
            self.frame = frame
        }
    }

    public let path: String
    public let sopInstanceUID: String
    /// Its Content Label, Content Description and Content Creator's Name; empty for none.
    public let label: String, contentDescription: String, author: String
    /// When it was made (`PresentationStateOverlay.creationStamp`).
    public let created: String
    public let references: [Reference]

    public init(path: String, sopInstanceUID: String, label: String, contentDescription: String, author: String,
                created: String, references: [Reference]) {
        self.path = path
        self.sopInstanceUID = sopInstanceUID
        self.label = label
        self.contentDescription = contentDescription
        self.author = author
        self.created = created
        self.references = references
    }

    /// How a menu names it: label, description and author, those it has, and when it was made.
    public var title: String {
        let person = author.split(separator: "^", omittingEmptySubsequences: true).joined(separator: " ")
        let parts = [label, contentDescription, person].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return PresentationStateOverlay.stateName(label: parts.joined(separator: " \u{2013} "), sopInstanceUID: sopInstanceUID, created: created)
    }

    public func refers(to image: ShownImage) -> Bool {
        references.contains { $0.sopInstanceUID == image.sopInstanceUID && ($0.frames?.contains(image.frame) ?? true) }
    }

    /// Those of `states` that refer to any of the images shown, the most recent
    /// first. A second copy of a state is not another state.
    public static func offered(_ states: [StudyPresentationState], for images: some Sequence<ShownImage>) -> [StudyPresentationState] {
        guard !states.isEmpty else { return [] }
        let frames = Dictionary(grouping: images, by: \.sopInstanceUID).mapValues { Set($0.map(\.frame)) }
        var seen: Set<String> = []
        return states.filter { state in
            state.references.contains { reference in
                guard let shown = frames[reference.sopInstanceUID] else { return false }
                return reference.frames.map { !shown.isDisjoint(with: $0) } ?? true
            } && (state.sopInstanceUID.isEmpty || seen.insert(state.sopInstanceUID).inserted)
        }.enumerated().sorted { ($1.element.created, $0.offset) < ($0.element.created, $1.offset) }.map(\.element)
    }
}
