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

/// The paths of the web portal that answer without a sign-in when the portal
/// requires one. Every other path needs a signed-in user.
///
/// A path is given as the router serves it: decoded, and without the query. A
/// query judged with the path would exempt any page whose last parameter ends
/// like a style sheet.
public enum PortalPublicPaths {
    /// The login page, the forgotten password, the liveness probe, and WADO,
    /// which has its own switch in the preferences.
    private static let paths: Set<String> = ["/", "/favicon.ico", "/password_forgotten", "/password_reset", "/testdbalive", "/wado"]

    /// The router answers every path of these with the login page and with the
    /// files of the bundled viewer: no page of patient data begins like them.
    private static let prefixes = ["/index", "/weasis/"]

    /// How the router recognizes the pages it does not name in full. They are
    /// pages whatever else their path looks like: /image.js is an image of a
    /// study, and /images/a.zip is an archive of one.
    public static let pagePrefixes = ["/report", "/image.", "/imageAsScreenCapture.", "/index"]
    public static let pageSuffixes = [".zip", ".osirixzip", "weasis.jnlp"]

    public static func contains(_ path: String) -> Bool {
        if paths.contains(path) || prefixes.contains(where: path.hasPrefix) { return true }
        if pagePrefixes.contains(where: path.hasPrefix) || pageSuffixes.contains(where: path.hasSuffix) { return false }
        return path.hasPrefix("/images/") || path.hasSuffix(".js") || path.hasSuffix(".css")
    }
}

/// The second portal, for a viewer that asks for images by WADO and has no
/// account. It asks for no sign-in, so it serves nothing else: any other page
/// would be open to whoever reaches its port, also when the portal requires a
/// sign-in.
public enum PortalWADOOnlyRules {
    /// The status that refuses a request for `path`, as the router serves it
    /// (decoded, without the query); nil for WADO, which is answered.
    public static func refusal(path: String?) -> Int? { path == "/wado" ? nil : 404 }

    /// The status that refuses every body, unread: a request for an image has none.
    public static func bodyRefusal(path: String?) -> Int { refusal(path: path) ?? 405 }
}
