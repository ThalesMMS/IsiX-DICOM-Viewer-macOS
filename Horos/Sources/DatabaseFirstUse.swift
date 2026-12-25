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

import AppKit
import IsiXPreferences
import IsiXStorage
import Synchronization

/// Chooses a storage location before the first database is opened. Existing
/// installations and explicit launch locations keep their configured behavior,
/// except that an installation still opening the Horos database is recommended,
/// at the same point of the start, to move to a database of its own.
@objc(HorosDatabaseFirstUse)
public final class DatabaseFirstUse: NSObject {
    /// The data directory of an installation, as it is called now and as it
    /// was called in earlier versions, newest first. `Horos Data` is not one:
    /// it belongs to Horos, unless this installation already used it.
    static let dataDirectoryNames = [DatabaseLocation.dataDirectoryName] + DatabaseLocation.previousDataDirectoryNames

    static func needsChoice(defaults: UserDefaults, documents: URL) -> Bool {
        if DatabasePreferences.location.isGivenAsLaunchArgument(in: defaults)
            || DatabasePreferences.defaultLocation.isGivenAsLaunchArgument(in: defaults) {
            return false
        }
        if defaults[DatabasePreferences.databaseLocationChoiceCompleted] || defaults[DatabasePreferences.defaultDatabaseLocation] != 0 {
            return false
        }
        if defaults[DatabasePreferences.databaseLocationChoicePending] { return true }
        // Even a damaged or partially created database belongs to an existing
        // installation. Location setup must not redirect it to a new empty one.
        if dataDirectoryNames.contains(where: { FileManager.default.fileExists(atPath: documents.appendingPathComponent($0).path) }) {
            return false
        }
        let horos = documents.appendingPathComponent(DatabaseLocation.horosDataDirectoryName).path
        return !DatabaseLocation.isAdopted(horos, in: DatabaseLocation.adoptedHorosDirectories(defaults))
    }

    /// The Horos database on this Mac, if there is one: where the Horos
    /// preferences place it, or else `Horos Data` in Documents. First use says
    /// it was left alone and how to import its studies.
    @objc(horosDatabaseWithHorosPreferences:documents:)
    static func horosDatabase(horosPreferences: [String: Any]?, documents: URL) -> String? {
        return horosDatabase(horosPreferenceDomains: [horosPreferences], documents: documents)
    }

    /// The same, with the preferences of several Horos identifiers, in order.
    static func horosDatabase(horosPreferenceDomains: [[String: Any]?], documents: URL) -> String? {
        var candidates: [String] = []
        let name = DatabaseLocation.horosDataDirectoryName
        for case let preferences? in horosPreferenceDomains
        where (preferences["DEFAULT_DATABASELOCATION"] as? NSNumber)?.intValue == 1 {
            guard let folder = preferences["DEFAULT_DATABASELOCATIONURL"] as? String, !folder.isEmpty else { continue }
            // Horos keeps its database in `Horos Data`, inside the chosen folder
            // or as the folder itself.
            let components = (folder as NSString).pathComponents
            if let index = components.lastIndex(of: name) {
                candidates.append(NSString.path(withComponents: Array(components[0...index])))
            } else {
                candidates.append((folder as NSString).appendingPathComponent(name))
            }
        }
        candidates.append(documents.appendingPathComponent(name).path)
        return candidates.first { path in
            var directory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
        }
    }

    /// The first-use explanation, with what became of a Horos database. Its
    /// studies come through the import of Horos and OsiriX databases, which
    /// leaves out the files the database no longer lists: importing its image
    /// folder as files would bring back the studies deleted in Horos.
    @objc(explanationForDocuments:horosDatabase:)
    static func explanation(documents: URL, horosDatabase: String?) -> String {
        var text = String(format: NSLocalizedString("IsiX DICOM Viewer stores its index and imported images in an IsiX Data folder. This folder grows as you import studies.\n\nDocuments: %@\n\nYou can choose another folder or drive. Choosing a location does not move or duplicate existing data. Change it later in Settings > Database.", comment: "First use storage explanation"), documents.path)
        if let horosDatabase {
            text += "\n\n" + String(format: NSLocalizedString("A Horos database was found at %@. It was not opened or changed: IsiX DICOM Viewer keeps a database of its own.\n\nTo bring its studies over, choose File > Import > Import Studies from Horos or OsiriX… once this step is done. The import takes the studies the Horos database lists, with their albums, comments, states and locks, leaves out the files of studies deleted in Horos, and asks whether to copy the files or only link to them.", comment: "First use, Horos database left alone"), horosDatabase)
        }
        return text
    }

    /// Set and cleared at launch on the main thread. +[DicomDatabase
    /// defaultDatabase] asks `hasPendingChoice` on every call, from whichever
    /// thread, so that answer is an atomic flag kept beside the URL.
    private static let pendingDocuments = Mutex<URL?>(nil)
    private static let pendingHorosDatabase = Mutex<(directory: String, upgrade: Bool)?>(nil)
    private static let pendingChoice = Atomic<Bool>(false)

    @objc(prepareWithAlternateDefault:currentDatabaseVersion:)
    public static func prepare(alternateDefault: String?, currentDatabaseVersion: String) {
        #if MACAPPSTORE
        return
        #else
        guard alternateDefault.map({ !FileManager.default.fileExists(atPath: $0) }) ?? true,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        if needsChoice(defaults: .standard, documents: documents) {
            PreferencesSource.process.preferences.set(true, for: DatabasePreferences.databaseLocationChoicePending)
            pendingDocuments.withLock { $0 = documents }
            pendingChoice.store(true, ordering: .releasing)
        } else if let horos = horosDatabaseToOpen(defaults: .standard, documents: documents) {
            let upgrade = openingUpgrades(horosDirectory: horos, currentVersion: currentDatabaseVersion)
            guard upgrade || !keepsWithoutAsking(horosDirectory: horos, defaults: .standard) else { return }
            pendingHorosDatabase.withLock { $0 = (horos, upgrade) }
            pendingChoice.store(true, ordering: .releasing)
        }
        #endif
    }

    @objc public static var hasPendingChoice: Bool { pendingChoice.load(ordering: .acquiring) }

    /// What had to wait for the database of the first use: the portal made
    /// before it opened, and the studies of a Horos database the user chose to
    /// import.
    @MainActor static func databaseDidOpen() {
        WebPortal.adoptOpenedDatabase()
        ForeignDatabaseChoice.startPendingImport()
    }

    // Present after class initialization, when AppKit can service accessibility
    // and window events, but before the browser opens its database.
    @objc(choosePreparedLocation)
    @MainActor public static func choosePreparedLocation() -> Bool {
        if let horos = pendingHorosDatabase.withLock({ $0 }) {
            let answer = askAboutHorosDatabase(horos.directory, upgrade: horos.upgrade)
            applyHorosDatabaseAnswer(answer, horosDirectory: horos.directory, upgrade: horos.upgrade, defaults: .standard,
                                     startImport: { ForeignDatabaseChoice.importAfterSetup($0) })
            pendingHorosDatabase.withLock { $0 = nil }
            pendingChoice.store(false, ordering: .releasing)
            return true
        }
        guard let documents = pendingDocuments.withLock({ $0 }) else { return true }
        let chosen = chooseLocation(defaults: .standard, documents: documents)
        pendingDocuments.withLock { $0 = nil }
        pendingChoice.store(false, ordering: .releasing)
        return chosen
    }

    /// The folder the user picks for the database, or nil: the panel was
    /// cancelled, or the folder cannot keep a database, which was said, or
    /// holds a Horos database the user leaves alone. Nothing of the location
    /// is stored. `remembers` keeps the access to the folder of the panel.
    @MainActor static func pickFolder(startingAt folder: URL, defaults: UserDefaults, remembers: (URL) -> Bool = { _ in true }) -> URL? {
        let panel = NSOpenPanel()
        panel.title = NSLocalizedString("Choose database folder", comment: "First use")
        panel.message = NSLocalizedString("Select a folder for IsiX Data, or select an existing database to reopen it. No data will be moved or copied.", comment: "First use")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let selected = panel.url, remembers(selected) else { return nil }
        // A Horos database is opened only once the user has read what
        // that does to it. Importing keeps it as it is and puts this
        // application's database beside it.
        guard let horos = DatabaseLocation.horosDataDirectory(
            forChosenPath: selected.path, adopted: DatabaseLocation.adoptedHorosDirectories(defaults)) else {
            return canKeepDatabase(inFolder: selected.path) ? selected : nil
        }
        let decision = ForeignDatabaseChoice.ask(horosDirectory: horos)
        guard decision != .cancel else { return nil }
        // Opened, it is the Horos directory itself, which a folder
        // also holding a database of this application would hide;
        // imported, this application's database goes beside it.
        let location = decision == .open ? horos : (horos as NSString).deletingLastPathComponent
        guard canKeepDatabase(inFolder: location) else { return nil }
        _ = ForeignDatabaseChoice.apply(decision, horosDirectory: horos, defaults: defaults,
                                        startImport: { ForeignDatabaseChoice.importAfterSetup($0) })
        return URL(fileURLWithPath: location)
    }

    /// Whether the database chosen as `folder`, there already or to be made,
    /// can be kept there. If not, says why; the caller stores nothing.
    @MainActor static func canKeepDatabase(inFolder folder: String) -> Bool {
        guard let refusal = DatabaseLocationCheck.refusal(ofDatabaseIn: DatabaseLocation.baseDirectory(forPath: folder) ?? folder) else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("The database cannot be kept in this folder", comment: "Choosing where the database is stored: title")
        switch refusal {
        case .occupied(let path):
            alert.informativeText = String(format: NSLocalizedString("A file is in the place of the folder of the database: %@\n\nThe location of the database was not changed. Choose another folder.", comment: "Choosing where the database is stored; the path of the file"), path)
        case .notWritable(let path, let reason):
            alert.informativeText = String(format: NSLocalizedString("New files cannot be written in %@: %@\n\nThe location of the database was not changed. Choose another folder.", comment: "Choosing where the database is stored; the folder, then the reason the system gives"), path, reason)
        }
        alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
        alert.runModal()
        NSLog("Database: %@ refused as the location of the database: %@", folder, String(describing: refusal))
        return false
    }

    /// Whether to go on with a folder that a cloud provider may synchronize:
    /// asked only for one of these.
    @MainActor static func acceptsCloudFolder(_ location: URL) -> Bool {
        guard CloudFileAccess.providerName(forPath: location.path) != nil else { return true }
        let warn = NSAlert()
        warn.messageText = NSLocalizedString(
            "Cloud storage is not validated for an active database",
            comment: "First use cloud warning")
        warn.informativeText = CloudFileAccess.activeDatabaseWarning(forPath: location.path)
        warn.addButton(withTitle: NSLocalizedString("Choose a different folder", comment: "First use"))
        warn.addButton(withTitle: NSLocalizedString("Continue anyway", comment: "First use"))
        return warn.runModal() != .alertFirstButtonReturn
    }

    @MainActor static func chooseLocation(defaults: UserDefaults, documents: URL) -> Bool {
        while true {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("Choose where to store your database", comment: "First use")
            alert.informativeText = explanation(
                documents: documents,
                horosDatabase: horosDatabase(horosPreferenceDomains: PreferencesContinuity.horosIdentifiers.map { defaults.persistentDomain(forName: $0) },
                                             documents: documents))
            alert.addButton(withTitle: NSLocalizedString("Use Documents", comment: "First use"))
            alert.addButton(withTitle: NSLocalizedString("Choose Folder…", comment: "First use"))
            alert.addButton(withTitle: NSLocalizedString("Quit", comment: "First use"))
            let response = alert.runModal()
            if response == .alertThirdButtonReturn {
                defaults.synchronize()
                return false
            }
            var location = documents
            if response == .alertSecondButtonReturn {
                guard let chosen = pickFolder(startingAt: documents, defaults: defaults) else { continue }
                location = chosen
            }
            // A folder picked was looked at before anything was done about a Horos database in it.
            if response != .alertSecondButtonReturn, !canKeepDatabase(inFolder: location.path) { continue }
            guard acceptsCloudFolder(location) else { continue }
            // Store Documents explicitly too: subsequent launches reopen the
            // same selected folder through the existing location contract.
            defaults.set(.folder(location.path), for: DatabasePreferences.defaultLocation)
            defaults.set(true, for: DatabasePreferences.databaseLocationChoiceCompleted)
            defaults.remove(DatabasePreferences.databaseLocationChoicePending)
            defaults.synchronize()
            return true
        }
    }

    // MARK: An installation still on the Horos database

    /// The Horos database the start is about to open, or `nil`: the configured
    /// location resolves to a `Horos Data` directory, because this installation
    /// adopted it or because the location names it. A location given on the
    /// command line is opened as given, as it skips first use.
    static func horosDatabaseToOpen(defaults: UserDefaults, documents: URL) -> String? {
        if DatabasePreferences.location.isGivenAsLaunchArgument(in: defaults)
            || DatabasePreferences.defaultLocation.isGivenAsLaunchArgument(in: defaults) {
            return nil
        }
        let location = defaults[DatabasePreferences.defaultLocation]
        let folder = location.usesFolder ? location.folder : documents.path
        let adopted = DatabaseLocation.adoptedHorosDirectories(defaults)
        guard let folder, !folder.isEmpty,
              let resolved = DatabaseLocation.baseDirectory(forPath: folder, horosDataAdopted: { DatabaseLocation.isAdopted($0, in: adopted) }),
              (resolved as NSString).lastPathComponent == DatabaseLocation.horosDataDirectoryName else { return nil }
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved, isDirectory: &directory), directory.boolValue else { return nil }
        return resolved
    }

    /// Whether opening the database in `horosDirectory` upgrades its model,
    /// after which Horos no longer opens it: its `DB_VERSION` names another
    /// model than `currentVersion`.
    static func openingUpgrades(horosDirectory: String, currentVersion: String) -> Bool {
        let path = (horosDirectory as NSString).appendingPathComponent("DB_VERSION")
        guard let version = try? String(contentsOfFile: path, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty else { return false }
        return version != currentVersion
    }

    static func keepsWithoutAsking(horosDirectory: String, defaults: UserDefaults) -> Bool {
        return DatabaseLocation.isAdopted(horosDirectory, in: defaults[DatabasePreferences.keptHorosDirectories] ?? [])
    }

    struct HorosDatabaseAnswer {
        var move: Bool
        var doNotAskAgain: Bool
    }

    /// Recommends a database of this application to an installation that still
    /// opens the Horos database. Asking again is offered off only when the
    /// start would not upgrade the database.
    @MainActor static func askAboutHorosDatabase(_ horosDirectory: String, upgrade: Bool) -> HorosDatabaseAnswer {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("IsiX DICOM Viewer is using the Horos database", comment: "Installation on the Horos database")
        let reason = upgrade
            ? String(format: NSLocalizedString("%@ is the database of Horos, and this version of IsiX DICOM Viewer is about to upgrade it to a newer format. Horos will then no longer open it, and the two applications working on one database can damage it.", comment: "Installation on the Horos database"), horosDirectory)
                + "\n\n" + NSLocalizedString("Upgrading a large database can take several minutes.", comment: "Before opening a Horos database")
            : String(format: NSLocalizedString("%@ is the database of Horos. An upgrade of its format by IsiX DICOM Viewer can leave Horos unable to open it, and the two applications working on one database can damage it.", comment: "Installation on the Horos database"), horosDirectory)
        alert.informativeText = reason + "\n\n" + NSLocalizedString("Move to IsiX Data opens a database of IsiX DICOM Viewer beside it and imports its studies. The Horos database is left as it is.", comment: "Installation on the Horos database")
        alert.addButton(withTitle: NSLocalizedString("Move to IsiX Data", comment: "Installation on the Horos database"))
        alert.addButton(withTitle: NSLocalizedString("Keep Using Horos Data", comment: "Installation on the Horos database"))
        alert.showsSuppressionButton = !upgrade
        let move = alert.runModal() == .alertFirstButtonReturn
        return HorosDatabaseAnswer(move: move, doNotAskAgain: !upgrade && alert.suppressionButton?.state == .on)
    }

    /// Moving stops opening `horosDirectory`: the location becomes the folder
    /// holding it, where a database of this application is opened or created,
    /// and its studies are imported once that database is open. Keeping it can
    /// stop the question for that directory.
    static func applyHorosDatabaseAnswer(_ answer: HorosDatabaseAnswer, horosDirectory: String, upgrade: Bool,
                                         defaults: UserDefaults, startImport: (String) -> Void) {
        if answer.move {
            DatabaseLocation.unadoptHorosDirectory(horosDirectory, defaults: defaults)
            defaults.set(.folder((horosDirectory as NSString).deletingLastPathComponent), for: DatabasePreferences.defaultLocation)
            defaults.synchronize()
            NSLog("Database: moving from the Horos database %@ to a database of this application beside it", horosDirectory)
            startImport(DatabaseLocation.importFolder(forDataDirectory: horosDirectory))
        } else if answer.doNotAskAgain && !upgrade {
            var kept = defaults[DatabasePreferences.keptHorosDirectories] ?? []
            if !DatabaseLocation.isAdopted(horosDirectory, in: kept) { kept.append(horosDirectory) }
            defaults.set(kept, for: DatabasePreferences.keptHorosDirectories)
        }
    }
}
