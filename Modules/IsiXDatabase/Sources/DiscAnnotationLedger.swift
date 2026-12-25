//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// What was annotated on the discs being browsed and is nowhere else.
///
/// A disc read with its studies left on it is shown through an index in a
/// temporary folder, where the ROIs and the key images marked meanwhile go too:
/// they look saved, and are gone once the disc is ejected or the application
/// quits. The annotations are given by any name that is one of each, and that
/// changes when the annotation is made again; the discs by the folder of
/// their index. A disc with a database of its own never enters here: what is
/// annotated in it stays on it.
public struct DiscAnnotationLedger: Sendable {
    private struct Disc: Sendable {
        /// Those that came on the disc, and those copied from it since.
        var kept: Set<String>
        var isTold = false
    }

    private var discs: [String: Disc] = [:]

    public init() {}

    /// The index of a disc is ready, with the annotations found on the disc.
    public mutating func began(_ disc: String, holding annotations: Set<String>) {
        discs[disc] = Disc(kept: annotations)
    }

    public mutating func ended(_ disc: String) {
        discs[disc] = nil
    }

    /// Whether a change in the index of `disc` can still lead to its notice.
    public func awaitsNotice(_ disc: String) -> Bool {
        discs[disc]?.isTold == false
    }

    /// Those of `annotations`, all that the index of `disc` has now, that go with it.
    public func unkept(_ disc: String, holding annotations: Set<String>) -> Set<String> {
        guard let disc = discs[disc] else { return [] }
        return annotations.subtracting(disc.kept)
    }

    /// Whether to say now that the annotations of `disc` are not kept: with the
    /// first one, once for each disc.
    public mutating func tells(_ disc: String, holding annotations: Set<String>) -> Bool {
        guard awaitsNotice(disc), !unkept(disc, holding: annotations).isEmpty else { return false }
        discs[disc]?.isTold = true
        return true
    }

    /// `annotations` are in another database now.
    public mutating func copied(_ annotations: Set<String>, of disc: String) {
        discs[disc]?.kept.formUnion(annotations)
    }
}
