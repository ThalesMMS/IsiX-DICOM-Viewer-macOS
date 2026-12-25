//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

/// Who opens and deletes the report of a study.
///
/// The editor the preferences choose is that of new reports. The report a study
/// has may come from another one, or be a file somebody attached: the report
/// decides, before the preferences.
public enum StudyReportHandler: Sendable, Equatable {
    /// The report plugin the preferences choose.
    case plugin
    /// The document or the web address of the study.
    case document
    /// Nothing: the editor of the preferences makes a report.
    case creation

    /// The editor of the preferences that is a report plugin.
    public static let pluginEditor = 3

    /// - Parameters:
    ///   - editor: the editor of new reports, as the preferences number it.
    ///   - hasDocument: whether the study has a web address or a file that is there.
    ///   - isPluginReport: whether the plugin gives the report of the study a
    ///     date. Asked only when the preferences choose a plugin; one of an
    ///     earlier application may keep its own document as the study's.
    public static func of(editor: Int, hasDocument: Bool, isPluginReport: () -> Bool) -> StudyReportHandler {
        let usesPlugin = editor == pluginEditor
        if usesPlugin && isPluginReport() { return .plugin }
        if hasDocument { return .document }
        return usesPlugin ? .plugin : .creation
    }
}
