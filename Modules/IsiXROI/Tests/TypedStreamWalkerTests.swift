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

/// The walk that reads the class names of a typedstream before NSUnarchiver
/// decodes it. The bytes may come from any node, so none of them may end the
/// process or keep the thread.
@Suite struct TypedStreamWalkerTests {

    /// A stream whose root is an NSObject with one group of the types `types`,
    /// followed by `body`: the group's values, and the end of the object.
    func stream(_ types: String, _ body: [UInt8]) -> Data {
        let text = Array(types.utf8)
        let length = text.count < 128 ? [UInt8(text.count)] : [0x81, UInt8(text.count & 0xff), UInt8(text.count >> 8)]
        return Data([4, 11] + Array("streamtyped".utf8) + [0x81, 0xe8, 0x03]     // version, signature, system version
                    + [0x84, 1, UInt8(ascii: "@")]                              // a group of one object
                    + [0x84, 0x84, 0x84, 8] + Array("NSObject".utf8) + [0, 0x85] // it, its class, no superclass
                    + [0x84] + length + text + body)
    }

    func refused(_ data: Data) -> Bool {
        do {
            _ = try TypedStreamWalker.classNames(in: data)
            return false
        } catch {
            return error is TypedStreamError
        }
    }

    @Test func aStreamWrittenByHandIsWalked() throws {
        #expect(try TypedStreamWalker.classNames(in: stream("i", [5, 0x86])) == ["NSObject"])
        // The first entry, by the one byte and by the eight of its reference.
        #expect(try TypedStreamWalker.classNames(in: stream("@", [0x92, 0x86])) == ["NSObject"])
        #expect(try TypedStreamWalker.classNames(in: stream("@", [0x87, 0x92, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x86])) == ["NSObject"])
        // An empty array of characters is a value an archiver may write.
        #expect(try TypedStreamWalker.classNames(in: stream("[0c]", [0x86])) == ["NSObject"])
    }

    @Test(arguments: [Int64.max, .max - 109, .max - 110, .min, -111, -107, 1 << 40])
    func aReferenceOutsideTheEntriesIsRefused(_ reference: Int64) {
        let number = [0x87] + withUnsafeBytes(of: reference.littleEndian, Array.init)
        for type in ["@", "#", ":", "*"] {
            #expect(refused(stream(type, number + [0x86])))
        }
    }

    /// Types that take no byte ask for any number of steps: 512 million of the
    /// first stream, which has a thousand bytes, and 64 million of the second.
    @Test func aWalkLongerThanItsBytesIsRefusedAtOnce() {
        let nested = stream("[800[800[800[0c]]]]", [UInt8](repeating: 0, count: 900))
        let chain = stream(String(repeating: "[0c]", count: 8000), [UInt8](repeating: 0x94, count: 8000) + [0x86])
        let longName = stream("{" + String(repeating: "n", count: 30000) + "=c}", [0] + (0..<20000).flatMap { _ in [0x94, 0] as [UInt8] } + [0x86])
        for data in [nested, chain, longName] {
            // The least of three runs: another process may take the processor in
            // one. A tenth of the time is enough optimized, as the application is.
            let time = (0..<3).map { _ in ContinuousClock().measure { #expect(refused(data)) } }.min()!
            #expect(time < .seconds(1))
        }
    }

    /// Thousands of short values, structures and shared classes, which cost
    /// the walk the most for their bytes, are far from the limit.
    @Test func whatAnArchiverWritesIsWalked() throws {
        let values = NSMutableArray()
        for index in 0..<5000 {
            values.add(NSNumber(value: index % 100))
            values.add(NSValue(point: NSPoint(x: 1, y: 2)))
            values.add(NSValue(rect: .zero))
            values.add("")
            values.add(Data())
            values.add([:] as NSDictionary)
        }
        let names = try TypedStreamWalker.classNames(in: NSArchiver.archivedData(withRootObject: values))
        #expect(names.contains("NSMutableArray") && names.contains("NSValue") && names.contains("NSNumber"))
    }

    /// Every byte of a small archive, given every value: walked or refused.
    @Test func noChangedByteEndsTheProcess() throws {
        let archive = [UInt8](NSArchiver.archivedData(withRootObject:
            [["name": "é", "points": [NSValue(point: NSPoint(x: 1.5, y: 2))], "data": Data([1, 2, 3])] as NSDictionary] as NSArray))
        #expect(!refused(Data(archive)))
        for index in archive.indices {
            for value in UInt8.min...UInt8.max {
                var bytes = archive
                bytes[index] = value
                _ = try? TypedStreamWalker.classNames(in: Data(bytes))
            }
        }
    }
}
