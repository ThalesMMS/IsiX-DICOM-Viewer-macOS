//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXImaging

/// What a person types a number in: a text field, or a cell of a form or of a matrix.
@MainActor protocol TypedNumberSource: AnyObject {
    var stringValue: String { get }
    var objectValue: Any? { get }
}

extension NSControl: TypedNumberSource {}
extension NSCell: TypedNumberSource {}

/// The number typed in a field without a formatter, read as a whole entry in
/// the user's region (CalibrationNumber). -floatValue stops at a decimal comma
/// in every region and gives what comes before it.
@MainActor enum TypedNumber {
    /// The number `source` holds: the one the application put there, to its
    /// last bit, until something is typed; then what the text stands for, nil
    /// when that is not a number. An empty text is `empty`. No source is 0.
    static func value(in source: (any TypedNumberSource)?, empty: Float? = nil, locale: Locale = .current) -> Float? {
        guard let source else { return 0 }
        // The text is asked first: that ends the editing under way.
        let text = source.stringValue
        if let number = source.objectValue as? NSNumber { return number.floatValue }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return empty }
        return CalibrationNumber.parse(text, locale: locale)
    }

    /// `value(in:)`; when there is none, says which text is not a number.
    static func accepted(in source: (any TypedNumberSource)?, empty: Float? = nil) -> Float? {
        let number = value(in: source, empty: empty)
        if number == nil { refuse(source?.stringValue ?? "") }
        return number
    }

    /// Says that `text` is not a number.
    static func refuse(_ text: String) {
        let reason = NSLocalizedString("This field must contain a numeric value.", comment: "")
        _ = HorosAlertPanel.run(title: NSLocalizedString("Error", comment: ""), message: text.isEmpty ? reason : reason + "\n\n" + text,
                                defaultButton: nil, alternateButton: nil, otherButton: nil)
    }
}
