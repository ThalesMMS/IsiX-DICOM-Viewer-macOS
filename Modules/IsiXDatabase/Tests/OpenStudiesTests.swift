//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import IsiXDatabase
import Testing

@Suite struct OpenStudiesTests {
    @Test func aStudyIsOpenUntilTheLastWindowThatShowsItCloses() {
        let open = OpenStudies()
        #expect(open.studies.isEmpty && !open.contains("1.2"))

        var viewer: OpenStudies.Hold? = open.hold(["1.2", "1.3"])
        var reconstruction: OpenStudies.Hold? = open.hold(["1.2"])
        #expect(open.studies == ["1.2", "1.3"])

        withExtendedLifetime(viewer) {}
        viewer = nil
        #expect(open.contains("1.2") && !open.contains("1.3"))

        withExtendedLifetime(reconstruction) {}
        reconstruction = nil
        #expect(open.studies.isEmpty)
    }

    @Test func aWindowThatChangesItsSeriesGivesTheFormerStudyBack() {
        let open = OpenStudies()
        var shown = open.hold(["1.2"])
        withExtendedLifetime(shown) {}
        shown = open.hold(["1.3"])
        #expect(open.studies == ["1.3"])
        withExtendedLifetime(shown) {}
    }
}
