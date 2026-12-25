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
import IsiXStorage
import Synchronization

/// What a database asks before it opens: whether another copy of the application
/// has it. Two of them would write in one index, and the quit of one empties the
/// folders the other is receiving into. The launch asks the same of the main
/// database (ApplicationLifecycle); this process may open what it already has.
/// And whether the App Sandbox keeps its folder from this one.
struct DatabaseHold {
    /// Kept for as long as the database is open; nil on a volume without such
    /// locks, or that cannot be written on, where a database opens all the same.
    private(set) var lock: DatabaseUseLock?
    /// Another copy has it, the application may not read it, or the folder of
    /// its images is not there, which has been said: nothing of it may be touched.
    private(set) var isRefused = false

    /// Of a database that needs none: one that belongs to another already open.
    init() {}

    init(onFolder folder: String?) {
        guard let folder else { return }
        if DatabaseModelUpgrade.underWay.contains((folder as NSString).appendingPathComponent(DatabaseLocation.indexFileName)) {
            // Asked for by what the main thread serves meanwhile, or by another
            // thread. The opening under way is what the user sees: nothing to say.
            isRefused = true
            NSLog("---- the database in %@ is being opened, and its index upgraded: it is not opened a second time", folder as NSString)
            return
        }
        if SandboxFileAccess.isKept(folder) {
            // Its index is there and does not open, as a damaged one does not.
            isRefused = true
            NSLog("---- the application has no permission to read the database in %@: it is not opened", folder as NSString)
            DatabaseNotice.notOpened(title: NSLocalizedString("Cannot Open Database", comment: ""),
                                     message: String(format: NSLocalizedString("IsiX DICOM Viewer does not have permission to read the folder of this database: %@\n\nThe database was left as it is. To give the permission, choose its folder again: with the Choose Folder button while the application starts, or with File > Open Database Folder.", comment: "App Store edition: a database folder chosen in an earlier session, whose permission could not be given back"), folder as NSString))
            return
        }
        switch DatabaseUseLock.take(inFolder: folder) {
        case .taken(let lock):
            self.lock = lock
        case .unavailable(let error):
            NSLog("---- whether another copy uses the database in %@ cannot be known here: %@", folder as NSString, error.localizedDescription as NSString)
        case .inUse(let holder):
            isRefused = true
            NSLog("---- the database in %@ is open in another copy of the application (process %d): it is not opened here", folder as NSString, holder ?? 0)
            DatabaseNotice.notOpened(title: NSLocalizedString("Cannot Open Database", comment: ""),
                                     message: String(format: NSLocalizedString("Another copy of IsiX DICOM Viewer is using the database in %@. Two copies cannot use the same database at the same time.\n\nTo open it here, quit the other copy first.", comment: "A database chosen while a second copy of the application has it open"), folder as NSString))
        }
    }

    /// Whether it was said that the images of the default database are not there.
    private static let saidOfTheDefault = Mutex(false)

    /// The folder the database in `folder` keeps its images in, when it is another
    /// one. A database that already has an index (`mustBeThere`) is refused when
    /// that folder is not there: made anew, it would show every study without its
    /// images and take in the new ones, away from the others. The default database
    /// is asked for again and again while it is not open: that is said once, and
    /// each time the user asks for it.
    mutating func dataFolder(ofDatabaseIn folder: String?, mustBeThere: Bool) -> String? {
        guard let folder, let dataFolder = DatabaseVolume.dataFolder(ofDatabaseIn: folder) else { return nil }
        guard mustBeThere, !DatabaseVolume.isThere(dataFolder: dataFolder) else { return dataFolder }
        isRefused = true
        // This start did not crash: the next one has nothing to offer to rebuild.
        try? FileManager.default.removeItem(atPath: (folder as NSString).appendingPathComponent("Loading"))
        lock = nil
        NSLog("******** the database in %@ keeps its images in %@, which is not there: it is not opened, and the folder is not made", folder as NSString, dataFolder as NSString)
        let message = String(format: NSLocalizedString("The images of the database in %@ are kept in another folder, %@, which was not found. The database was not opened, and no new folder was made in its place.\n\nConnect the disk that holds this folder, or correct the path in the DBFOLDER_LOCATION file of the database, then open the database again.", comment: "A database whose DBFOLDER_LOCATION file names a folder that is not there"),
                             folder as NSString, dataFolder as NSString)
        if DatabaseNotice.keepsForLaunch(message) { return dataFolder }
        let defaultFolder = (DatabaseLocation.defaultPath(in: PreferencesSource.process.preferences) as NSString?)?.resolvingSymlinksAndAliases()
        if folder == defaultFolder {
            let said = Self.saidOfTheDefault.withLock { said in
                defer { said = true }
                return said
            }
            if said && !DatabaseNotice.isAskedOnScreen { return dataFolder }
        }
        DatabaseNotice.openingTrouble(title: NSLocalizedString("Cannot Open Database", comment: ""), message: message)
        return dataFolder
    }

    /// Whether another copy has the database at `path`, for what goes through
    /// several databases on its own, again and again: it leaves that one out.
    static func isInUseElsewhere(_ path: String?) -> Bool {
        guard let folder = (DatabaseLocation.baseDirectory(forPath: path) as NSString?)?.resolvingSymlinksAndAliases(),
              case .inUse = DatabaseUseLock.take(inFolder: folder) else { return false }
        return true
    }
}
