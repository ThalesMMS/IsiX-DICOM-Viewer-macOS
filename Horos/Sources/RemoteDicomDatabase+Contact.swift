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
import IsiXDatabase
import Synchronization

/// What one update of the index of a shared database leaves for the next, which
/// runs on another thread.
final class SharedDatabaseUpdates: Sendable {
    let contact = Mutex(SharedServerContact())
    let dates = Mutex(SharedIndexDates())
    /// The name or the address the server was entered by.
    let location = Mutex<String?>(nil)
}

/// Whether the server of a shared database answers. Nothing announces that one
/// entered by its address is gone: only the updates of the index find out.
extension RemoteDicomDatabase {
    /// What the list says while the updates fail.
    var contactNotice: SharedServerContact.Notice? { updates.contact.withLock { $0.notice() } }

    /// Takes note of how an update ended, on any thread. The list says so when
    /// it changes something for the person, without an alert: the timer tries
    /// again every two minutes.
    func record(_ update: SharedServerContact.Update) {
        guard updates.contact.withLock({ $0.record(update) }) else { return }
        let me = ObjectIdentifier(self)
        onMainRunLoop {
            guard let browser = BrowserDatabaseSource.process.processGraph.currentBrowser,
                  browser.database.map(ObjectIdentifier.init) == me else { return }
            browser.studyList.showDescription()
        }
    }

    /// A new file for the index an update brings; nil when none can be made. The
    /// folders of this database are in the temporary one of the application,
    /// which may have been emptied since: they are made again when they are not
    /// there. The file manager raises, which is not an error of the update.
    func newIndexFile() -> String? {
        var path: String?
        if let refusal = HorosObjCException.caught({
            for folder in [self.baseDirPath, self.tempDirPath()] { FileManager.default.confirmDirectory(atPath: folder) }
            path = FileManager.default.tmpFilePath(inDir: self.baseDirPath)
        }) {
            NSLog("**** no file for the index of a shared database: %@", LogText.exception(refusal))
        }
        return path
    }

    /// Whether the index in use is the one the server dates `date`, and does
    /// not have to be brought again.
    func isIndexOfNow(dated date: TimeInterval) -> Bool {
        let editsWait = waitingEdits.withLock { !$0.isEmpty }
        return updates.dates.withLock { !$0.needsDownload(serverDate: date, editsWait: editsWait) }
    }

    /// After an update that failed, on its thread, since the resolver takes its
    /// time: a server entered by its name may have another address now, which
    /// the next update asks. One entered by its address stays there.
    func followServer() {
        guard !Thread.isMainThread, let name = updates.location.withLock({ $0 }),
              name.rangeOfCharacter(from: .letters) != nil else { return }
        // A new object: one that was resolved keeps what it found.
        let host = Host(name: name)
        guard let address = SharedServerContact.newAddress(current: self.address, resolved: [host.address].compactMap { $0 } + host.addresses) else { return }
        // The title of the window asks for the name, on the main thread.
        _ = host.name
        NSLog("-- Remote database: the name of the server has another address, which the next update asks")
        self.serverMoved(to: host, at: address)
        // The database is known by its address: its row in Sources, listed by the
        // name, learns the new one, or it would no longer be that of the database shown.
        let addresses = RemoteDatabaseNodeIdentifier.addresses(of: host, at: name)
        onMainRunLoop {
            BrowserDatabaseSource.process.processGraph.currentBrowser?.sourceList.sharedDatabase(enteredAs: name, answersAt: addresses)
        }
    }
}
