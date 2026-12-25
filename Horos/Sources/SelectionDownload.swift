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

/// The database the files of a selection come from. What it raises stays in
/// SelectionDownload.
@MainActor protocol SelectionFileSource {
    /// Where the file of `image` is on this computer, once it was fetched.
    func path(of image: Any) -> String?
    /// The file of `image`, fetched when it is not here; nil when it cannot be.
    func file(of image: Any) -> String?
    /// Whether the database answers at all.
    func isAnswering() -> Bool
}

/// The files of the images selected in a shared database, fetched before a
/// command works on them, behind a progress window that can be cancelled.
///
/// A file that cannot be had is left out with its images, and the others are
/// still fetched. An exception ends nothing either: raised through the loop,
/// it left the progress window on screen with its modal session open, and no
/// other window of the application answered any more.
@MainActor enum SelectionDownload {
    struct Outcome {
        /// The images whose files are here, and these files, in step.
        var images: [Any] = []
        var files: [String] = []
        /// The files that could not be had, each counted once.
        var missing = Set<String>()
        /// Whether the files of all the images are here.
        var isWhole = false
    }

    static func run(_ images: [Any], from source: some SelectionFileSource, sender: Any?) -> Outcome {
        var outcome = Outcome(), isCancelled = false, answers = true
        // Out of what may raise, and closed whatever comes of it: a Swift frame
        // that an exception goes through releases nothing.
        let wait = Wait(string: NSLocalizedString("Downloading files...", comment: ""))
        wait?.showWindow(sender)
        wait?.setCancel(true)
        wait?.progress()?.maxValue = Double(images.count)

        let raised = HorosObjCException.caught {
            for image in images {
                isCancelled = wait?.aborted() == true
                if isCancelled { break }
                autoreleasepool {
                    let path = source.path(of: image) ?? ""
                    // The frames of a file are images of their own: it is asked for once.
                    if let file = outcome.missing.contains(path) ? nil : Self.file(of: image, at: path, from: source, answers: &answers) {
                        outcome.images.append(image)
                        outcome.files.append(file)
                    } else {
                        outcome.missing.insert(path)
                    }
                    wait?.increment(by: 1)
                }
            }
            isCancelled = isCancelled || wait?.aborted() == true
        }
        wait?.close()

        if let raised { LogText.log(raised, stack: true, in: "SelectionDownload.run") }
        if isCancelled { return Outcome() }
        outcome.isWhole = raised == nil && outcome.missing.isEmpty
        return outcome
    }

    /// The file of `image`. One that does not come may be the only one the
    /// server lost; when the server no longer answers, `answers` ends and the
    /// images left take the files that are already here, without waiting for
    /// the connection to fail again for each.
    private static func file(of image: Any, at path: String, from source: some SelectionFileSource, answers: inout Bool) -> String? {
        guard answers else { return FileManager.default.fileExists(atPath: path) ? path : nil }
        var file: String?, stillAnswers = false
        if let raised = HorosObjCException.caught({ file = source.file(of: image) }) {
            LogText.log(raised, stack: true, in: "SelectionDownload.file")
        }
        if file == nil {
            HorosObjCException.caught { stillAnswers = source.isAnswering() }
            answers = stillAnswers
        }
        return file
    }

    /// Tells the person how many files a command goes on without. Nothing is
    /// said of a selection that is whole, or whose download was cancelled.
    static func tellMissing(_ count: Int) {
        guard count > 0 else { return }
        NSLog("---- shared database: %ld file(s) of the selection could not be downloaded", count)
        let message = String(format: NSLocalizedString("Files that could not be downloaded from the shared database: %ld. Their images are left out. Check the connection with the other computer, and that it still has these files.", comment: "Before a command on the images selected in a shared database goes on without some of them; the number of files"), count)
        _ = HorosAlertPanel.runCritical(title: NSLocalizedString("Download failed", comment: ""), message: message,
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }
}
