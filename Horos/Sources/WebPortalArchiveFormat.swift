//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import IsiXHTTPServer

/// Which archive the Web Portal hands a client, and how it labels it.
///
/// The download has always been a plain zip made by `/usr/bin/zip`; what was
/// application specific was the label. WADO always answered
/// `application/osirixzip` with an `.osirixzip` name, and the `/zip` route sent
/// no content type and no file name at all, so a common zip client had a file it
/// did not recognise and a name taken from the URL.
///
/// The legacy label is what tells Horos on the other end to import the archive
/// into its database, so it stays available and stays the default for the links
/// a Mac client follows.
@objc(HorosWebPortalArchiveFormat)
public final class WebPortalArchiveFormat: NSObject, Sendable {
    /// `osirixzip`, which Horos imports, or `zip`, which every client opens.
    @objc public let pathExtension: String
    @objc public let mimeType: String
    /// True for the application specific label.
    @objc public let isLegacy: Bool

    private init(pathExtension: String, mimeType: String, isLegacy: Bool) {
        self.pathExtension = pathExtension
        self.mimeType = mimeType
        self.isLegacy = isLegacy
        super.init()
    }

    @objc public static let standard = WebPortalArchiveFormat(
        pathExtension: "zip", mimeType: "application/zip", isLegacy: false)
    @objc public static let legacy = WebPortalArchiveFormat(
        pathExtension: "osirixzip", mimeType: "application/osirixzip", isLegacy: true)

    /// Decides from what the request already carries.
    ///
    /// The requested path settles it when it names one — those links are what
    /// the portal's own pages generate. Otherwise an explicit `archive`
    /// parameter settles it. With neither, which is the WADO case, a macOS
    /// client keeps the legacy archive it has always been sent and everyone
    /// else gets the standard one.
    @objc(formatForRequestedPath:parameters:clientIsMacOS:)
    public static func format(forRequestedPath path: String?,
                              parameters: [String: Any]?,
                              clientIsMacOS: Bool) -> WebPortalArchiveFormat {
        if let path = path?.lowercased() {
            if path.hasSuffix(".osirixzip") { return legacy }
            if path.hasSuffix(".zip") { return standard }
        }
        switch (parameters?["archive"] as? String)?.lowercased() {
        case "osirixzip", "legacy": return legacy
        case "zip", "standard": return standard
        default: return clientIsMacOS ? legacy : standard
        }
    }

    /// The name to save under, without a path and with the right extension.
    ///
    /// Anything that would let the name escape its header or its directory is
    /// removed: separators, quotes, control characters. An empty result falls
    /// back to a fixed name rather than producing a file called ".zip".
    @objc(fileNameForStudyName:)
    public func fileName(forStudyName studyName: String?) -> String {
        var name = studyName ?? ""
        name = name.components(separatedBy: CharacterSet(charactersIn: "/\\:\"")).joined(separator: " ")
        name = name.components(separatedBy: .controlCharacters).joined(separator: " ")
        name = name.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        // A leading dot hides the file, and a leading run of them is what is
        // left of a relative path once the separators are gone.
        name = String(name.drop { $0 == "." || $0 == " " })
        name = name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = "IsiX DICOM Viewer" }
        return "\(name).\(pathExtension)"
    }

    /// A Content-Disposition value for that name.
    ///
    /// A study name is patient text and is regularly not ASCII, so the quoted
    /// `filename` carries a transliterated form for clients that read only that,
    /// and `filename*` carries the real one, per RFC 6266.
    @objc(contentDispositionForStudyName:)
    public func contentDisposition(forStudyName studyName: String?) -> String {
        let name = fileName(forStudyName: studyName)
        let ascii = asciiFallback(for: name)
        var disposition = "attachment; filename=\"\(ascii)\""
        if name != ascii {
            let allowed = CharacterSet(charactersIn:
                "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            if let encoded = name.addingPercentEncoding(withAllowedCharacters: allowed) {
                disposition += "; filename*=UTF-8''\(encoded)"
            }
        }
        return disposition
    }

    private func asciiFallback(for name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let scalars = folded.unicodeScalars.map { $0.isASCII && $0.value >= 0x20 && $0 != "\"" ? Character($0) : "_" }
        let ascii = String(scalars)
        return ascii.isEmpty ? "IsiX DICOM Viewer.\(pathExtension)" : ascii
    }
}

/// An archive for an account whose archives are encrypted.
///
/// The password of the account cannot open it: the portal keeps no password,
/// and what it has in its place is the same for every account. The first
/// request for the archive answers a page instead, with a password made for
/// this download and a link that asks for the file. The page stays open while
/// the browser saves the file, and works for the links of every page, those of
/// the user's own pages too.
enum WebPortalEncryptedArchive {
    enum Answer {
        case archive(password: String)
        case page(String)
    }

    /// Shared by every connection: a browser may ask for the file on another one.
    static let passwords = PortalArchivePasswords()
    private static let codeParameter = "archiveCode"

    /// What a request with these parameters gets, once the account may have the
    /// study or series that `xid` names.
    static func answer(to parameters: [String: Any]?, account: String, passwords: PortalArchivePasswords = passwords) -> Answer {
        let item = parameters?["xid"] as? String ?? ""
        if let code = parameters?[codeParameter] as? String, let password = passwords.password(for: code, item: item, account: account) {
            return .archive(password: password)
        }
        // A code that is no longer good gets another password, never a file
        // that the password on the screen does not open.
        let offer = passwords.offer(item, to: account)
        // To the address of this request, which names the study and the format.
        var query = [("xid", item), (codeParameter, offer.code)]
        if let archive = parameters?["archive"] as? String { query.append(("archive", archive)) }
        let link = "?" + query.map { "\($0)=" + ($1.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") }.joined(separator: "&amp;")
        let title = NSLocalizedString("Encrypted ZIP file", comment: "web portal, page shown before an encrypted archive is downloaded")
        return .page("""
            <!doctype html><html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
            <title>\(title)</title>
            <style>body{font:1rem system-ui;margin:10vh auto;max-width:32em;padding:1em;color-scheme:light dark}
            code{display:block;padding:1em 0;font-size:1.4em;user-select:all}</style>
            <main><h1>\(title)</h1>
            <p>\(NSLocalizedString("This password opens the file. It is made for this download only: copy it before you leave this page.", comment: "web portal, page shown before an encrypted archive is downloaded"))</p>
            <code>\(offer.password)</code>
            <p><a href="\(link)">\(NSLocalizedString("Download", comment: "web portal, page shown before an encrypted archive is downloaded"))</a></p></main></html>
            """)
    }

    /// The headers of the page: the password stays out of the caches, and the
    /// address with its code is told to no other site.
    static let pageHeaders = ["Cache-Control": "no-store", "Referrer-Policy": "no-referrer",
                              "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'"]

    /// Why a WADO request, which has no page to show a password in, gets no archive.
    static var refusal: String {
        NSLocalizedString("The ZIP files of this account are encrypted with a password that the web portal shows at each download. Download this study from its page in the web portal.", comment: "web portal, answer to a WADO request for a whole study or series")
    }
}
