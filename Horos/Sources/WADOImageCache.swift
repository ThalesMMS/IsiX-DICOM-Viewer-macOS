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

extension DCMPix {
    /// Whether its file could not be read, or was read and does not have the
    /// pixels of this frame, or not all: the codec refused it, or there are
    /// none. The image is black there, which a view says over it; the portal
    /// sends a picture, where it would pass for a dark image.
    final var lacksPixels: Bool { notAbleToLoadImage || missingPixelsReason != nil }
}

/// One image as the portal holds it for WADO: its DCMPix, and the answers
/// already made from it. The portal's threads share both.
final class WADOHeldImage: @unchecked Sendable {
    private let lock = NSLock()
    private let pix: DCMPix
    private var answers: [String: Data] = [:]

    init(_ pix: DCMPix) { self.pix = pix }

    /// Runs `body` while no other request reads or draws this image.
    func exclusively<T>(_ body: (DCMPix, inout [String: Data]) -> T) -> T {
        lock.withLock { body(pix, &answers) }
    }

    /// Whether its file was read and gave no image. The DCMPix has a black one then.
    var isUnreadable: Bool { exclusively { pix, _ in pix.lacksPixels } }

    /// The bytes it takes: 4 for the value and 1 for the grey of each pixel,
    /// and the answers.
    var cost: Int {
        exclusively { pix, answers in WADOImageCache.cost(width: pix.pwidth, height: pix.pheight) + answers.values.reduce(0) { $0 + $1.count } }
    }
}

/// The images the portal keeps for WADO, within a limit of bytes: a thousand
/// radiographs would take tens of gigabytes, a thousand CT slices one. The
/// system empties it when memory runs low. An image taken out goes when the
/// request that draws it ends.
final class WADOImageCache: @unchecked Sendable {
    private let images = NSCache<NSManagedObjectID, WADOHeldImage>()

    init(byteLimit: Int = 256 << 20) { images.totalCostLimit = byteLimit }

    static func cost(width: Int, height: Int) -> Int { width * height * 5 }

    /// What is held of the image in the row `id`, or a new one of what `make`
    /// answers, with the size the row says; nil when it answers none.
    func image(for id: NSManagedObjectID, width: Int, height: Int, making make: () -> DCMPix?) -> WADOHeldImage? {
        if let held = images.object(forKey: id) { return held }
        guard let made = make().map(WADOHeldImage.init) else { return nil }
        // Another request may have made it meanwhile.
        if let held = images.object(forKey: id) { return held }
        images.setObject(made, forKey: id, cost: Self.cost(width: width, height: height))
        return made
    }

    /// Counts what `image` takes now that it has been read and answered.
    func update(_ image: WADOHeldImage, for id: NSManagedObjectID) {
        images.setObject(image, forKey: id, cost: image.cost)
    }

    func remove(_ id: NSManagedObjectID) { images.removeObject(forKey: id) }
}
