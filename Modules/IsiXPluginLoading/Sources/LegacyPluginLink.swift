//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Darwin
import Foundation

/// Only for a former plugin that has passed admission. This runs initializers.
/// Keep the image open until Foundation takes its own reference to the bundle.
public enum LegacyPluginLink {
    public static func load(_ bundle: Bundle, failureDescription: String) throws {
        guard let executable = bundle.executablePath, !executable.isEmpty else {
            throw CocoaError(.executableNotLoadable)
        }
        // Preflight and an ordinary bundle load can both succeed with an
        // unresolved function in a menu action. Let dyld bind the functions
        // now, including dependencies and the normal weak-import semantics.
        // Keep the global visibility of a Foundation bundle. Other plugins
        // can declare this one as a prerequisite and use its exported API.
        guard let image = dlopen((executable as NSString).fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL | RTLD_FIRST) else {
            let reason = dlerror().map { String(cString: $0) }
            var info: [String: Any] = [NSURLErrorKey: bundle.bundleURL, NSLocalizedDescriptionKey: failureDescription]
            if let reason { info[NSDebugDescriptionErrorKey] = reason }
            throw NSError(domain: NSCocoaErrorDomain, code: NSExecutableLinkError, userInfo: info)
        }
        defer { dlclose(image) }
        try bundle.loadAndReturnError()
    }
}
