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

/// The anti-forgery field of the forms of a page template. The pages a user
/// customized take the place of the bundled ones, and the copies made before
/// the portal asked for the field do not have it: the server completes them.
public enum PortalFormFields {
    /// The field, for the template engine to fill. A page may turn its form
    /// into a GET as it is sent, to open a viewer: the field stays out of the
    /// address then. The page's own handler, an attribute of the form, runs first.
    static let field = #"<input type="hidden" name="formToken" value="%X:Info.formToken%" />"#
        + #"<script type="text/javascript">(function (field) { field.form.addEventListener('submit', function () { "#
        + #"field.disabled = field.form.method == 'get'; }); })(document.currentScript.previousElementSibling);</script>"#

    /// `html`, a template with its includes in place, with the field in every
    /// form that is posted to the portal and has none. The form that starts a
    /// new account used to be a GET, which the portal refuses now: it is posted.
    /// The other GET forms stay as they are, and so do uploads, whose file has
    /// to be the first part, and forms sent elsewhere, which must not learn it.
    public static func completing(_ html: String) -> String {
        let source = html as NSString
        // Comments and scripts are matched to be passed over: what looks like
        // a form there may be inside a string.
        let marks = pieces.matches(in: html, range: NSRange(location: 0, length: source.length))
        let result = NSMutableString(string: html)
        // From the end, so that the ranges ahead stay valid.
        for (index, mark) in marks.enumerated().reversed() where mark.range(at: 1).location != NSNotFound {
            let inside = mark.range(at: 1)
            let attributes = Self.attributes(source, in: inside)
            let method = attributes["method"], action = (attributes["action"]?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let isPost = method?.value.lowercased() == "post"
            guard isPost || action == "/admin/user",
                  attributes["enctype"]?.value.lowercased().hasPrefix("multipart/") != true,
                  action.range(of: "^([a-z][a-z0-9+.-]*:|//)", options: [.regularExpression, .caseInsensitive]) == nil else { continue }

            let start = NSMaxRange(mark.range)
            let end = marks[(index + 1)...].first { $0.range(at: 1).location != NSNotFound || $0.range(at: 2).location != NSNotFound }?.range.location ?? source.length
            let contents = source.substring(with: NSRange(location: start, length: end - start))
            if contents.range(of: #"\s(?i:name)\s*=\s*["']?formToken["'\s/>]"#, options: .regularExpression) == nil {
                result.insert(field, at: start)
            }
            if !isPost {
                if let method { result.replaceCharacters(in: method.range, with: #"method="post""#) }
                else { result.insert(#" method="post""#, at: inside.location) }
            }
        }
        return result as String
    }

    /// Each attribute of a tag, by its lowercase name, with where it is. The
    /// first of a name counts, as in a browser.
    private static func attributes(_ source: NSString, in range: NSRange) -> [String: (value: String, range: NSRange)] {
        var found: [String: (value: String, range: NSRange)] = [:]
        for match in attribute.matches(in: source as String, range: range) {
            let name = source.substring(with: match.range(at: 1)).lowercased()
            let value = (2...4).map { match.range(at: $0) }.first { $0.location != NSNotFound }
            if found[name] == nil { found[name] = (value.map(source.substring(with:)) ?? "", match.range) }
        }
        return found
    }

    /// A comment, a script, a form (1: its attributes) or the end of one (2).
    private static let pieces = expression(#"<!--.*?-->|<script\b.*?</script\s*>|<form(?=[\s>])((?:"[^"]*"|'[^']*'|[^"'>])*+)>|(</form\s*>)"#)
    private static let attribute = expression(#"([^\s=>"'/]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?"#)

    private static func expression(_ pattern: String) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) }
        catch { fatalError("invalid pattern \(pattern): \(error)") }
    }
}
