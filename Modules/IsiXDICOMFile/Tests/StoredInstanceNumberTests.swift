//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Testing
import IsiXDICOMFile

@Suite struct StoredInstanceNumberTests {
    /// The number stored for a file, as the reader asks for it.
    private func stored(_ number: Int32?, location: Double = 0, hasPosition: Bool = false, frames: Int = 1) -> Int32 {
        let read = number.map { DICOMImportRules.imageIdentifier(instanceNumber: $0) }
        let identifier = DICOMImportRules.needsLocationIdentifier(read) ? DICOMImportRules.imageIdentifier(sliceLocation: location) : read
        return DICOMImportRules.storedInstanceNumber(read: read, identifier: identifier, hasPosition: hasPosition, frames: frames)
    }

    @Test func aLargeNumberIsKeptWhereThereIsNoPosition() {
        #expect((100_001...100_012).map { stored($0) } == Array(100_001...100_012))
        #expect(stored(99999) == 99999 && stored(.max) == .max)
    }

    @Test func aPositionNumbersTheImageAsBefore() {
        #expect(stored(100_001, location: 12.5, hasPosition: true) == 10125)
        #expect(stored(100_001, hasPosition: true) == 10000)
        #expect(stored(nil, location: -3, hasPosition: true) == 9970)
    }

    @Test func otherFilesAreNumberedAsBefore() {
        #expect(stored(nil) == 10000 && stored(7) == 7 && stored(99998, hasPosition: true) == 99998)
        // The frames count from the identifier that names the file's series.
        #expect(stored(100_001, frames: 60) == 10000 && stored(5, frames: 60) == 5)
    }
}
