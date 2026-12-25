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

/// The data source that Word merges into a report: a line with the names of the
/// fields and one with their values, each name and each value ended by a tab.
public enum ReportMergeData {
    /// `fields` in the order of the columns; no value leaves its column empty.
    public static func text(_ fields: [(name: String, value: String?)]) -> String {
        fields.map { $0.name + "\t" }.joined() + "\r" + fields.map { column($0.value ?? "") + "\t" }.joined()
    }

    /// The value as the index has it, but for what would end its column or its
    /// line, or make Word read on past them: the control characters, tabs and
    /// line ends among them, which become one space where they are, and the
    /// double quote, within which Word takes a tab for text.
    static func column(_ value: String) -> String {
        var column = String.UnicodeScalarView(), endsInSpace = false
        for scalar in value.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator:
                if !endsInSpace { column.append(" ") }
                endsInSpace = true
            default:
                column.append(scalar == "\"" ? "'" : scalar)
                endsInSpace = false
            }
        }
        return String(column)
    }
}
