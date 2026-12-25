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
import ObjectiveC

/// What keeps the address of the view it was last shown in, without retaining it.
public protocol ROIViewLinked: AnyObject {
    /// The view at `address` is being released: a link to it must be dropped.
    /// The view can no longer be messaged or retained.
    func forgetView(at address: UnsafeRawPointer)
}

/// The ROIs that name a view, told when the view goes.
///
/// Several views show the same lists of ROIs: the tiles of a viewer, and the
/// planes of a reconstruction opened from it. A ROI names the last one that
/// showed it, in a field plugins read directly at its offset, which therefore
/// cannot be `weak`. A tile that is removed, or a reconstruction that is
/// closed, would leave its address in the ROIs of every slice it had shown,
/// while the views that remain still list them.
///
/// The links belong to the view as an associated object, which the runtime
/// releases with it, whatever the class of the view and on whichever slice,
/// phase or undo step the ROI is.
public final class ROIViewLinks {
    private let view: UnsafeRawPointer
    private let rois = NSHashTable<AnyObject>(options: [.weakMemory, .objectPointerPersonality])

    private init(view: UnsafeRawPointer) { self.view = view }

    deinit {
        for case let roi as any ROIViewLinked in rois.allObjects { roi.forgetView(at: view) }
    }

    /// A selector is unique in the process, and so an address for the key.
    private static var key: UnsafeRawPointer { unsafeBitCast(NSSelectorFromString("isixROIViewLinks"), to: UnsafeRawPointer.self) }
    /// ROIs can be given their view off the main thread.
    private static let lock = NSLock()

    /// `roi` names `view` from now on. Answers the address `forgetView(at:)`
    /// will be given.
    public static func add(_ roi: any ROIViewLinked, to view: AnyObject) -> UnsafeRawPointer {
        let address = UnsafeRawPointer(Unmanaged.passUnretained(view).toOpaque())
        lock.withLock {
            let links: ROIViewLinks
            if let known = objc_getAssociatedObject(view, key) as? ROIViewLinks {
                links = known
            } else {
                links = ROIViewLinks(view: address)
                // Nonatomic: read back without an autorelease, which would keep
                // the links, and the addresses in the ROIs, longer than the view.
                objc_setAssociatedObject(view, key, links, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }
            links.rois.add(roi)
        }
        return address
    }
}
