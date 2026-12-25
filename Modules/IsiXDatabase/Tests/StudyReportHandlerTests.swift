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
import IsiXDatabase

@Suite struct StudyReportHandlerTests {

    @Test func theDocumentOfAStudyIsOpenedWhateverTheEditorOfNewReports() {
        for editor in [0, 1, 2, 5] {
            #expect(StudyReportHandler.of(editor: editor, hasDocument: true, isPluginReport: { Issue.record("a plugin is asked"); return true }) == .document)
            #expect(StudyReportHandler.of(editor: editor, hasDocument: false, isPluginReport: { true }) == .creation)
        }
        #expect(StudyReportHandler.of(editor: 3, hasDocument: true, isPluginReport: { false }) == .document)
    }

    @Test func aReportThePluginKnowsIsThePlugins() {
        #expect(StudyReportHandler.of(editor: 3, hasDocument: true, isPluginReport: { true }) == .plugin)
        #expect(StudyReportHandler.of(editor: 3, hasDocument: false, isPluginReport: { true }) == .plugin)
        // It makes the new ones.
        #expect(StudyReportHandler.of(editor: 3, hasDocument: false, isPluginReport: { false }) == .plugin)
    }
}
