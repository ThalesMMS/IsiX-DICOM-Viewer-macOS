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
@testable import IsiXDICOMNetwork

/// Which rows stay selected when the results are replaced.
struct QueryResultSelectionTests {
    private func studies(_ uids: String?...) -> [QueryResultSelection.Row?] {
        uids.map { $0.map { QueryResultSelection.Row(studyInstanceUID: $0) } }
    }

    @Test func theSelectionFollowsTheStudies() {
        // Another study arrives above the selected one.
        #expect(QueryResultSelection.rows(of: studies("silva"), in: studies("abreu", "alves", "costa", "silva")) == [3])
        // The selected study is gone: nothing takes its place.
        #expect(QueryResultSelection.rows(of: studies("silva"), in: studies("abreu", "alves", "costa")).isEmpty)
        // Several, one of them gone.
        #expect(QueryResultSelection.rows(of: studies("alves", "costa", "silva"), in: studies("silva", "abreu", "alves")) == [0, 2])
        #expect(QueryResultSelection.rows(of: [], in: studies("abreu")).isEmpty)
    }

    @Test func aRowWithoutAUIDOrOfASeriesIsNotTakenForAStudy() {
        #expect(QueryResultSelection.rows(of: studies(nil), in: studies(nil, "abreu")).isEmpty)
        let series = QueryResultSelection.Row(studyInstanceUID: "silva", seriesInstanceUID: "1")
        #expect(QueryResultSelection.rows(of: [series], in: studies("silva")).isEmpty)
        #expect(QueryResultSelection.rows(of: [series], in: studies("silva") + [series]) == [1])
    }
}
