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
@testable import IsiXDatabase

@Suite struct ReportMergeDataTests {
    /// The values as Word finds them: by the place of each name.
    private func merged(_ fields: [(name: String, value: String?)]) throws -> [String: String] {
        let lines = ReportMergeData.text(fields).split(separator: "\r", omittingEmptySubsequences: false).map {
            $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        }
        try #require(lines.count == 2 && lines[0].count == fields.count + 1 && lines[1].count == lines[0].count)
        return Dictionary(uniqueKeysWithValues: zip(lines[0], lines[1]).dropLast())
    }

    @Test func aCommentWithTabsAndLineEndsMovesNoOtherField() throws {
        let values = try merged([("comment", "CLINICO\tDOR\r\nTORAX\nESQ\u{0B}\u{2028}FIM"), ("name", "DOE^JANE"), ("dateOfBirth", nil),
                                 ("patientID", "42"), ("comment2", "5\" lesion"), ("patientSex", "F")])
        #expect(values == ["comment": "CLINICO DOR TORAX ESQ FIM", "name": "DOE^JANE", "dateOfBirth": "", "patientID": "42",
                           "comment2": "5' lesion", "patientSex": "F"])
    }

    @Test func numbersAndDatesArriveAsTheIndexHasThem() throws {
        let values = try merged([("accessionNumber", "2024/123"), ("patientID", "A,7/B"), ("date", "12/24/26"), ("comment", "\u{1F468}\u{200D}\u{2695}, ok")])
        #expect(values == ["accessionNumber": "2024/123", "patientID": "A,7/B", "date": "12/24/26", "comment": "\u{1F468}\u{200D}\u{2695}, ok"])
    }
}
