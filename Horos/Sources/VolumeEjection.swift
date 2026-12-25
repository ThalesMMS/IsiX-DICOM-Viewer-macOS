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

/// Ejects a volume of the Sources list and says when it stays mounted: nobody
/// may take a disk away believing it was ejected.
enum VolumeEjection {
    /// Unmounts and ejects the volume at a URL, or throws why not.
    typealias Unmounter = @Sendable (URL) throws -> Void

    /// Off the main thread: a busy disk can take seconds to answer. `refused`
    /// is called on the main run loop, where it may show an alert, only when
    /// the volume is still mounted: a device that was unmounted and could not
    /// be ejected left the list as any other.
    static func start(volumeAtPath path: String,
                      unmounter: @escaping Unmounter = { try NSWorkspace.shared.unmountAndEjectDevice(at: $0) },
                      isMounted: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                      refused: @escaping @MainActor @Sendable () -> Void) {
        ActivityThread.startUnlisted(name: "Eject") { _ in
            do {
                try unmounter(URL(fileURLWithPath: path))
            } catch {
                NSLog("Sources: %@ was not ejected: %@", path as NSString, error.localizedDescription as NSString)
                if isMounted(path) { onMainRunLoop { refused() } }
            }
        }
    }

    @MainActor static func tellRefusal(ofVolumeNamed name: String) {
        _ = HorosAlertPanel.runCritical(title: name,
                                        message: NSLocalizedString("Unable to unmount this disk. This disk is probably in used by another application.", comment: ""),
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }
}
