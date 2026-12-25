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
@testable import IsiXImaging

@Suite struct VoxelSizeEntryTests {

    private func read(_ height: String, _ width: String, _ thickness: String, _ locale: String) throws -> [Float] {
        let texts: [VoxelSizeEntry.Field: String] = [.pixelHeight: height, .pixelWidth: width, .sliceThickness: thickness]
        let size = try VoxelSizeEntry(locale: Locale(identifier: locale)) { texts[$0] ?? "" }
        return [size.pixelHeight, size.pixelWidth, size.sliceThickness]
    }

    @Test(arguments: ["pt_BR", "de_DE"])
    func aDecimalCommaAndADecimalPointAreTheSameSizeWhereTheCommaIsUsed(locale: String) throws {
        #expect(try read("0,5", "0.5", "0,625", locale) == [0.5, 0.5, 0.625])
        #expect(try read("1,25", "12,5", "0.5", locale) == [1.25, 12.5, 0.5])
    }

    /// The formatter the fields had dropped the comma, and read 5 mm here.
    @Test func aCommaIsRefusedWhereTheDecimalPointIsUsed() throws {
        #expect(try read("0.5", "0.625", "3", "en_US") == [0.5, 0.625, 3])
        #expect(throws: VoxelSizeEntry.Refused(field: .pixelHeight)) { try read("0,5", "1", "1", "en_US") }
        #expect(throws: VoxelSizeEntry.Refused(field: .pixelWidth)) { try read("1", "0,5", "1", "en_US") }
        #expect(throws: VoxelSizeEntry.Refused(field: .sliceThickness)) { try read("1", "1", "0,5", "en_US") }
    }

    @Test(arguments: ["pt_BR", "de_DE", "en_US"], ["", "  ", "0", "-1", "0.0000001", "1 mm", "abc"])
    func whatIsNotASizeIsRefusedInAnyField(locale: String, text: String) {
        #expect(throws: VoxelSizeEntry.Refused(field: .pixelHeight)) { try read(text, "1", "1", locale) }
        #expect(throws: VoxelSizeEntry.Refused(field: .pixelWidth)) { try read("1", text, "1", locale) }
        #expect(throws: VoxelSizeEntry.Refused(field: .sliceThickness)) { try read("1", "1", text, locale) }
    }
}
