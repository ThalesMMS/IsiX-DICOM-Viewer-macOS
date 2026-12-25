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
import Testing
@testable import IsiXROI

@Suite struct ROIViewLinksTests {

    /// A ROI's side of the link, as the application's ROI keeps it.
    private final class LinkedROI: ROIViewLinked {
        private(set) var view: UnsafeRawPointer?
        private(set) var forgotten = 0

        func show(in view: NSObject) { self.view = ROIViewLinks.add(self, to: view) }
        func forgetView(at address: UnsafeRawPointer) {
            forgotten += 1
            if view == address { view = nil }
        }
    }

    @Test func aReleasedViewIsForgottenByEveryROIItShowed() {
        let slices = (0..<4).map { _ in LinkedROI() }
        autoreleasepool {
            let tile = NSObject()
            for roi in slices { roi.show(in: tile) }
            #expect(slices.allSatisfy { $0.view != nil })
        }
        #expect(slices.allSatisfy { $0.view == nil && $0.forgotten == 1 })
    }

    @Test func theLinksGoWithTheViewNotWithThePool() {
        let roi = LinkedROI()
        autoreleasepool {
            var tile: NSObject? = NSObject()
            roi.show(in: tile!)
            roi.show(in: tile!)
            tile = nil
            // Still inside the pool: a view of the same address may come next.
            #expect(roi.view == nil && roi.forgotten == 1)
        }
    }

    @Test func aROIShownElsewhereSinceKeepsItsView() {
        let roi = LinkedROI(), first = NSObject()
        autoreleasepool {
            let tile = NSObject()
            roi.show(in: tile)
            roi.show(in: first)
        }
        #expect(roi.view == UnsafeRawPointer(Unmanaged.passUnretained(first).toOpaque()))
        // Shown again in a view it had left, it still follows the end of that one.
        autoreleasepool {
            let tile = NSObject()
            roi.show(in: tile)
            roi.show(in: first)
            roi.show(in: tile)
        }
        #expect(roi.view == nil)
        withExtendedLifetime(first) {}
    }

    @Test func aViewKeepsNoROIAlive() {
        let view = NSObject()
        weak var released: LinkedROI?
        autoreleasepool {
            let roi = LinkedROI()
            roi.show(in: view)
            released = roi
        }
        #expect(released == nil)
        withExtendedLifetime(view) {}
    }
}
