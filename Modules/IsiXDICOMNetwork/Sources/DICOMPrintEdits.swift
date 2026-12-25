//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// How the user wants one image of the film, from the print preview.
public struct DICOMPrintEdit: Sendable, Equatable {
    public var zoom = 1.0
    public var quarterTurns = 0
    public var annotations: Bool

    public init(annotations: Bool) {
        self.annotations = annotations
    }
}

/// The edits of the images of a print job.
public struct DICOMPrintEdits: Sendable, Equatable {
    private let initial: DICOMPrintEdit
    private var edits: [DICOMPrintEdit]

    /// `annotated`: whether the preview opens with the annotations on.
    public init(imageCount: Int, annotated: Bool) {
        initial = DICOMPrintEdit(annotations: annotated)
        edits = Array(repeating: initial, count: max(0, imageCount))
    }

    public var count: Int { edits.count }

    public subscript(index: Int) -> DICOMPrintEdit {
        get { edits[index] }
        set { edits[index] = newValue }
    }

    /// Takes the image at `index` back to how the preview opened with it.
    public mutating func reset(_ index: Int) {
        edits[index] = initial
    }

    /// Whether the image at `index` is as the preview opened with it: its film
    /// image is then the one written when the images were captured.
    public func isUnedited(_ index: Int) -> Bool {
        edits[index] == initial
    }

    /// How many images have annotations.
    public var annotatedCount: Int { edits.count { $0.annotations } }

    /// Turns the annotations of every image on or off, and leaves their zoom
    /// and rotation.
    public mutating func setAnnotationsOfAll(_ shown: Bool) {
        for index in edits.indices { edits[index].annotations = shown }
    }
}
