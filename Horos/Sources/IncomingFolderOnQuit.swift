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

/// What quitting does to the INCOMING folder when `DoNotEmptyIncomingDir` is off.
///
/// The cleanup used to list INCOMING.noindex and then delete, and trash, each
/// name *inside TEMP.noindex*: the paths were composed from the wrong folder. The
/// only thing that ever emptied INCOMING was the fallback after those loops,
/// which sent the whole folder to the Trash. That accident is the right
/// behaviour: whatever is still in INCOMING when the app quits was received and
/// never imported, and the Trash keeps it recoverable where a delete would not.
/// So that is now the rule, stated once, with no stray calls on TEMP.noindex.
/// `IncomingQueueOnQuit` says when the folder is a queue the next opening takes,
/// and stays where it is.
@objc(HorosIncomingFolderOnQuit)
public final class IncomingFolderOnQuit: NSObject {

    /// Entries that make the folder worth sending to the Trash. Finder's
    /// `.DS_Store` alone does not: it holds nothing that was received.
    @objc(pendingEntriesInFolder:)
    public class func pendingEntries(inFolder path: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        return names.filter { $0 != ".DS_Store" }.sorted()
    }

    /// Sends the folder to the Trash of its volume when it still holds anything.
    ///
    /// Returns without doing anything when there is nothing pending. On success
    /// `resultingPath` is where the system put the folder (nil when nothing was
    /// sent); on failure the folder is left where it was and the error says why.
    /// The caller recreates the empty folder afterwards.
    @objc(sendToTrashIfPending:resultingPath:error:)
    public class func sendToTrashIfPending(_ path: String,
                                           resultingPath: AutoreleasingUnsafeMutablePointer<NSString?>?) throws {
        resultingPath?.pointee = nil
        guard !path.isEmpty, !pendingEntries(inFolder: path).isEmpty else { return }
        var resulting: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path, isDirectory: true), resultingItemURL: &resulting)
        resultingPath?.pointee = resulting?.path as NSString?
    }
}

/// Whether the files received and not imported yet are a queue the next opening
/// of the database takes, which quitting leaves in place.
///
/// With the import paused, by a full volume or an index that did not open, the
/// application says that incoming files are preserved, and quitting is what the
/// user does next: to free space, or to open the index again. In the Trash,
/// nothing would bring them back. In protected mode nothing imports them by
/// itself, and quitting is the way out of it.
struct IncomingQueueOnQuit {
    /// `DoNotEmptyIncomingDir`.
    var keptByPreference = false
    /// The application opens again as soon as it has quit.
    var reopensAtOnce = false
    /// The pause for want of space was announced and has not ended.
    var pauseAnnounced = false
    /// The volume is below the limit of free space, announced or not.
    var volumeFull = false
    /// The database has no index open to import into.
    var indexClosed = false
    /// The application ran in protected mode, without the automatic import.
    var importLeftOff = ProtectedMode.isActive

    /// INCOMING.noindex, and DECOMPRESSION.noindex, whose files the next
    /// opening puts back in it.
    var staysInPlace: Bool {
        keptByPreference || reopensAtOnce || pauseAnnounced || volumeFull || indexClosed || importLeftOff
    }

    /// TEMP.noindex. A pause is no reason to keep it: a reception that did not
    /// end was not confirmed to its sender, and a full volume needs the space.
    var keepsUnfinishedReceptions: Bool {
        keptByPreference || reopensAtOnce
    }
}
