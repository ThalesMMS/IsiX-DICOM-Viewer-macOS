/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, ?version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. ?See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. ?If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: ? OsiriX
 ?Copyright (c) OsiriX Team
 ?All rights reserved.
 ?Distributed under GNU - LGPL
 ?
 ?See http://www.osirix-viewer.com/copyright.html for details.
 ? ? This software is distributed WITHOUT ANY WARRANTY; without even
 ? ? the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 ? ? PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit

/// Whether the application may quit now, as the database window sees it, and
/// what that window does before the quit: the viewers closed, the database
/// saved and let go.
///
/// With `asking` false, when the system ends the session and nobody has to be
/// there, the two questions are not put and their operations are cancelled, as
/// the Quit button answers; the drafts of reports are saved, or copied, without
/// a question. A full screen window still refuses, and so does the copy of an
/// index to the current model, whose thread goes on working; a rebuild of the
/// index is still waited for: quitting then would leave the index half written.
@MainActor struct BrowserQuitAgreement {
    /// Nil before the application has its database window.
    let browser: BrowserController?
    /// Whether what is refused for a copy made first is a quit that goes on by
    /// itself after it. The installation of an update, or a move of the database,
    /// is not: the user asks for it again, or had given it up meanwhile.
    var goesOnQuitting = false

    /// A database move needs the database detached as soon as the user agrees.
    func given(asking: Bool) -> Bool {
        guard allowsQuit(asking: asking) else { return false }
        // The files being deleted have their paths in the folder about to move.
        browser?.transferState.deleteQueue.waitForBatch()
        closeViewersAndDetachDatabase()
        return true
    }

    /// The regular quit can still be refused by AppKit or a busy reader.
    /// Leave the viewers and their databases intact until the gate drains.
    func allowsQuit(asking: Bool) -> Bool {
        // At the launch too, where AppKit asks although a modal session runs.
        if !DatabaseModelUpgrade.copying.isEmpty {
            NSSound.beep()
            return false
        }
        // No database window yet: nothing else is under way that a question would
        // protect, and nothing to close or save.
        guard let browser else { return true }
        // Is there a full screen window displayed?
        for window in NSApp.orderedWindows where window is NSFullScreenWindow {
            NSSound.beep()
            return false
        }
        if !DatabaseRebuildService.waitForRebuildsBeforeQuitting() { return false }
        // ROIs and key images made on a disc: copied, the quit starts over.
        if asking && !browser.sourceList.discAnnotations.allowsQuit(goesOn: goesOnQuitting) { return false }
        if asking && (ThreadsManager.default()?.threadsCount() ?? 0) > 0 {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("Background Operations", comment: "")
            alert.informativeText = NSLocalizedString("Background operations are currently running. Are you sure you want to quit now? These operations will be cancelled.", comment: "")
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("Quit", comment: ""))

            // The modal loop can nest another panel. Identify this window
            // without retaining its frame past the end of the question.
            let timer = Timer(timeInterval: 0.3, target: browser,
                              selector: #selector(BrowserController.shouldTerminateCallback(_:)),
                              userInfo: ObjectIdentifier(alert.window), repeats: true)
            RunLoop.current.add(timer, forMode: .modalPanel)
            defer { timer.invalidate() }

            // A Cancel click remains a refusal even when an operation ends
            // before runModal returns. The timer sends the same code as Quit.
            guard alert.runModal() == .alertSecondButtonReturn else { return false }
        }

        if asking && SendController.sendControllerObjects() > 0 {
            if HorosAlertPanel.runInformational(
                title: NSLocalizedString("DICOM Sending - STORE", comment: ""),
                message: NSLocalizedString("Files are currently being sent to a DICOM node. Are you sure you want to quit now? The sending will be stopped.", comment: ""),
                defaultButton: NSLocalizedString("No", comment: ""), alternateButton: NSLocalizedString("Quit", comment: ""),
                otherButton: nil) == HorosAlertDefaultResponse {
                return false
            }
        }

        if asking && !ViewerUnstoredROIs.allowsLeaving(ViewerController.viewerRegistry.displayedViewers) { return false }

        // Last, with the viewers and the database still there: a draft is
        // saved through them.
        return UnsavedDrafts.allowQuit(asking: asking)
    }

    func closeViewersAndDetachDatabase() {
        guard let browser else { return }
        ViewerController.closeAllWindows()
        let shown = browser.horos_databaseIvar
        _ = shown?.save(nil)
        // Save both the databases represented by search rows and those
        // last held by a viewer or the patient history.
        FederatedStudySearch.saveOrigins(of: (browser.horos_outlineViewArray ?? []) + (browser.horos_originalOutlineViewArray ?? []),
                                         besides: shown)
        FederatedStudySearch.saveOpenDatabases(besides: shown)
        browser.reports.isLeavingToQuit = true
        defer { browser.reports.isLeavingToQuit = false }
        browser.database = nil
    }
}
