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
import XCTest
@testable import IsiXImaging

final class ReleasedVolumeTests: XCTestCase {
    private let sliceBytes = 16, slices = 4

    /// A volume as the series loader makes it, and the note of it.
    private func volume() -> (data: NSData, start: UnsafeRawPointer, note: ReleasedVolume) {
        let length = sliceBytes * slices
        let bytes = malloc(length)!
        let data = NSData(bytesNoCopy: bytes, length: length, freeWhenDone: true)
        return (data, UnsafeRawPointer(bytes), ReleasedVolume(volume: data, bytes: data.bytes, length: data.length))
    }

    func testAVolumeStillOwnedIsRead() {
        let made = volume()
        // Another owner holds it: a window opened from the viewer, a load still decoding.
        XCTAssertFalse(made.note.hasFreed(made.start))
        XCTAssertFalse(made.note.hasFreed(made.start + sliceBytes * (slices - 1)))
        withExtendedLifetime(made.data) {}
    }

    func testBorrowedSliceReversalAndCopies() {
        weak var kept: NSData?
        var duplicate: SharedPixelBuffer?
        autoreleasepool {
            let made = volume()
            kept = made.data
            let base = UnsafeMutableRawPointer(mutating: made.start).assumingMemoryBound(to: Float.self)
            let stride = sliceBytes / MemoryLayout<Float>.stride
            for i in 0..<slices {
                let pixels = base + i * stride
                pixels[0] = Float(100 + i)
                var shared: SharedPixelBuffer?
                if i == 1 {
                    shared = SharedPixelBuffer(takingOwnershipOf: pixels)
                    duplicate = shared
                }
                XCTAssertTrue(SharedPixelBuffer.borrowIfContained(pixels, in: made.data, shared: &shared))
                XCTAssertNil(shared)
            }
            var owner: SharedPixelBuffer?
            XCTAssertFalse(SharedPixelBuffer.borrowIfContained(nil, in: made.data, shared: &owner))
            XCTAssertFalse(SharedPixelBuffer.borrowIfContained(base + slices * stride, in: made.data, shared: &owner))
            let own = malloc(sliceBytes)!.assumingMemoryBound(to: Float.self)
            owner = SharedPixelBuffer(takingOwnershipOf: own)
            XCTAssertFalse(SharedPixelBuffer.borrowIfContained(own, in: made.data, shared: &owner))
            XCTAssertNotNil(owner)
            SliceStack.reverseSlices(base, sliceCount: slices, sliceFloatCount: stride)
            XCTAssertEqual((0..<slices).map { base[$0 * stride] }, [103, 102, 101, 100])
        }
        withExtendedLifetime(duplicate) { XCTAssertNotNil(kept) }
        duplicate = nil
        XCTAssertNil(kept)
    }

    func testEverySliceOfAFreedVolumeIsRefused() {
        var note: ReleasedVolume!
        var start: UnsafeRawPointer!
        autoreleasepool {
            let made = volume()
            (note, start) = (made.note, made.start)
        }
        for slice in 0..<slices {
            XCTAssertTrue(note.hasFreed(start + slice * sliceBytes), "slice \(slice)")
        }
        XCTAssertTrue(note.hasFreed(start + sliceBytes * slices - 1))
    }

    func testPixelsElsewhereAreNotTakenForTheVolume() {
        var note: ReleasedVolume!
        var start: UnsafeRawPointer!
        autoreleasepool {
            let made = volume()
            (note, start) = (made.note, made.start)
        }
        // The image was given pixels of its own since, or never had any.
        XCTAssertFalse(note.hasFreed(start + sliceBytes * slices))
        XCTAssertFalse(note.hasFreed(start - 1))
        XCTAssertFalse(note.hasFreed(nil))
        let own = UnsafeMutableRawPointer.allocate(byteCount: sliceBytes, alignment: 16)
        defer { own.deallocate() }
        if UInt(bitPattern: own) < UInt(bitPattern: start) || UInt(bitPattern: own) >= UInt(bitPattern: start) + UInt(sliceBytes * slices) {
            XCTAssertFalse(note.hasFreed(UnsafeRawPointer(own)))
        }
    }

    func testAVolumeOfNoLengthHoldsNothing() {
        var note: ReleasedVolume!
        let somewhere = UnsafeMutableRawPointer.allocate(byteCount: sliceBytes, alignment: 16)
        defer { somewhere.deallocate() }
        autoreleasepool {
            note = ReleasedVolume(volume: NSObject(), bytes: UnsafeRawPointer(somewhere), length: 0)
        }
        XCTAssertFalse(note.hasFreed(UnsafeRawPointer(somewhere)))
    }
}
