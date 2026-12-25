//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreData
import Synchronization

/// An image a movie was made without, and its file as it was then: nil when
/// there was none. The movie is good while both are the same.
struct PortalMovieGap: Hashable {
    let image: URL
    let file: String?

    init(_ image: DicomImage) {
        self.image = image.objectID.uriRepresentation()
        file = image.completePathResolved().flatMap(FileRevision.cacheKey(forPath:))
    }

    /// The images each movie on the disk lacks, by its path; one that has them all is not here.
    static let ofMovies = Mutex<[String: Set<PortalMovieGap>]>([:])

    /// Whether the movie at `path` lacks an image of `images` that may be there now.
    static func mayBeFilled(inMovieAt path: String, of images: [Any]?) -> Bool {
        guard let gaps = ofMovies.withLock({ $0[path] }) else { return false }
        let lacking = Set(gaps.map(\.image))
        let now = (images ?? []).compactMap { $0 as? DicomImage }.filter { lacking.contains($0.objectID.uriRepresentation()) }
        return !gaps.isSubset(of: now.map(PortalMovieGap.init))
    }
}
