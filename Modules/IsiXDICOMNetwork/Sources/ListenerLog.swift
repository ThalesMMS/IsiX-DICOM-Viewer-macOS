//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import os

/// The lines of the system log that tell whoever administers this Mac which
/// computer the DICOM listener did not serve, and why. The log shows the
/// string arguments of `NSLog` as `<private>`, so such a line named neither the
/// address to add to Locations nor what was missing; these are public whole.
///
/// Only text that names no patient and no study goes here: commands, network
/// addresses, AE titles, the nodes of Locations, DCMTK conditions and settings.
public enum ListenerLog {
    /// Shared with the lines the DCMTK adapter writes.
    public static let subsystem = "org.isix.DICOMListener"
    public static let category = "Associations"

    private static let logger = Logger(subsystem: subsystem, category: category)

    /// Writes `line` as anyone who reads the log sees it.
    public static func notice(_ line: String) {
        logger.notice("\(line, privacy: .public)")
    }
}
