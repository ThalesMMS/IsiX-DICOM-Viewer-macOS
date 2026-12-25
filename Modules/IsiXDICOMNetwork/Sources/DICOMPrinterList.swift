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

/// The list of DICOM printers of the settings, and a saved list loaded into it.
///
/// A print server has several printers at one address and port, told apart by
/// their AE title, and one printer may be listed under several names, each with
/// its film: two entries are the same printer only when the address, the port,
/// the AE title and the name are the same.
public enum DICOMPrinterList {
    private static let defaultKey = "defaultPrinter"

    /// The list after `loaded` is added to `current`, or put in its place when
    /// `replacing`. A loaded printer already listed is left out: the settings
    /// of the one in the list stay. Exactly one printer is the default: the one
    /// that was, then the one of the loaded list, then the first.
    public static func merging(_ loaded: [[String: Any]], into current: [[String: Any]], replacing: Bool) -> [[String: Any]] {
        var printers = replacing ? [] : current
        var listed = Set(printers.map(identity))
        for printer in loaded where listed.insert(identity(printer)).inserted {
            printers.append(printer)
        }
        let chosen = printers.firstIndex(where: isDefault)
            // The default of the loaded list may be a repeated entry, left out.
            ?? loaded.first(where: isDefault).flatMap { marked in printers.firstIndex { identity($0) == identity(marked) } }
            ?? 0
        for index in printers.indices {
            printers[index][defaultKey] = index == chosen ? "1" : nil
        }
        return printers
    }

    private static func identity(_ printer: [String: Any]) -> [String] {
        ["host", "port", "aeTitle", "printerName"].map { text(printer[$0]) }
    }

    private static func isDefault(_ printer: [String: Any]) -> Bool {
        text(printer[defaultKey]) == "1"
    }

    /// The text of a value; a list written by hand may have the port as a number.
    private static func text(_ value: Any?) -> String {
        (value as? String) ?? (value as? NSNumber)?.stringValue ?? ""
    }
}
