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
import IsiXDatabase

@Suite struct RawDataFileTooShortTests {
    /// 16 bits unsigned.
    private let layout = RawDataLayout(pixelType: 2)

    private func refusal(rows: UInt = 512, columns: UInt = 512, slices: UInt = 1, offset: UInt = 0, of available: UInt) -> RawDataFileTooShort? {
        RawDataFileTooShort(layout, rows: rows, columns: columns, slices: slices, offset: offset, available: available)
    }

    @Test func aShortFileIsRefusedWithBothSizes() throws {
        #expect(refusal(of: 524_288) == nil)
        #expect(refusal(offset: 100, of: 524_388) == nil)
        let short = try #require(refusal(offset: 100, of: 524_387))
        #expect(short.needed == 524_388 && short.available == 524_387)
        let message = short.localizedDescription
        #expect(message.contains(UInt(524_388).formatted()) && message.contains(UInt(524_387).formatted()))
        #expect(try #require(refusal(slices: 3, of: 524_288)).needed == 1_572_864)
    }

    /// Multiplied without looking, these come to a size any file has, and the
    /// slices are then read past its end.
    @Test func valuesTooLargeToMultiplyAreRefused() {
        let half: UInt = 1 << 32
        #expect(refusal(rows: half, columns: half, of: 10)?.needed == .max)
        #expect(refusal(rows: 1, columns: 1, offset: .max, of: 10)?.needed == .max)
        #expect(refusal(rows: half, columns: half, slices: 0, offset: 4, of: 10) == nil)
        #expect(layout.refusal(rows: 65_536, columns: 65_536, slices: half, offset: 0, available: 10) is RawDataFileTooShort)
    }

    /// Any file is long enough for no pixels, and nothing would come out of it.
    @Test func aSizeOfZeroIsRefused() {
        for (rows, columns, slices) in [(0, 512, 1), (512, 0, 1), (512, 512, 0)] as [(UInt, UInt, UInt)] {
            #expect(layout.refusal(rows: rows, columns: columns, slices: slices, offset: 0, available: 524_288) is RawDataSizeZero)
        }
        #expect(layout.refusal(rows: 512, columns: 512, slices: 1, offset: 0, available: 131_072) is RawDataFileTooShort)
        #expect(layout.refusal(rows: 512, columns: 512, slices: 1, offset: 0, available: 524_288) == nil)
    }

    @Test func aSliceThatIsNotWrittenEndsTheImportAndIsCounted() throws {
        var asked: [UInt] = []
        let stopped = try #require(RawDataImportIncomplete(slices: 5) { asked.append($0); return $0 != 1 })
        #expect(asked == [0, 1] && stopped.imported == 1 && stopped.requested == 5)
        #expect(stopped.localizedDescription.contains("1 of 5"))
        asked = []
        #expect(RawDataImportIncomplete(slices: 3) { asked.append($0); return true } == nil)
        #expect(asked == [0, 1, 2])
    }
}
