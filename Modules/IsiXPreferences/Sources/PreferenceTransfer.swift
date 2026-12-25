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

/// Preferences that can be copied between installations without switching
/// databases, carrying folder permissions or overriding system preferences.
public enum PreferenceTransfer {
    private static let localKeys: Set<String> = [
        DatabasePreferences.databaseLocation.name, DatabasePreferences.databaseLocationURL.name,
        DatabasePreferences.defaultDatabaseLocation.name, DatabasePreferences.defaultDatabaseLocationURL.name,
        DatabasePreferences.defaultDatabasePathDescription.name, DatabasePreferences.webPortalDatabasePath.name,
        DatabasePreferences.localDatabaseSources.name, DatabasePreferences.sandboxFolderBookmarks.name,
        DatabasePreferences.databaseLocationChoiceCompleted.name, DatabasePreferences.databaseLocationChoicePending.name,
        DatabasePreferences.adoptedHorosDirectories.name, DatabasePreferences.keptHorosDirectories.name,
        DatabasePreferences.erasesEntireDatabaseAtStartup.name, DatabasePreferences.databaseVersion.name,
        DatabasePreferences.iCloudDriveSyncRiskIgnored.name, DatabasePreferences.cloudActiveDatabaseWarningIgnored.name,
        DatabasePreferences.monochrome1ThumbnailsRebuiltDatabases.name, "DatabasesWithFractionalTimeDatesRepaired",
        // A display of this computer.
        ViewerPreferences.databaseScreen.name, ViewerPreferences.databaseScreenPlace.name
    ]

    /// What this computer did, saw or measured, not what its user chose: when the
    /// portal last wrote to its users, when a crash report was last looked for,
    /// since when the studies not opened count, the release that was skipped, and
    /// what each launch works out again. Those of another computer would send
    /// emails again and offer again a crash already seen.
    private static let machineState: Set<String> = [
        WebPortalPreferences.lastNotificationsDate.name,
        "FRFeedbackReporter.lastCrashCheckDate", // CrashReportFinder.lastCheckKey, of a module above this one.
        DatabasePreferences.notOpenedCountingStart.name, ApplicationPreferences.skippedUpdateBuild.name,
        ApplicationPreferences.startCount.name, ApplicationPreferences.timeZone.name,
        VolumeRenderingPreferences.vramAmount.name, NetworkPreferences.linkSchemePreviousHandlers.name,
        ApplicationPreferences.is12BitPluginAvailable.name, ApplicationPreferences.osiEnvironmentActivated.name,
        ApplicationPreferences.is64Bit.name
    ]

    /// The recent searches AppKit keeps under the names the search fields give
    /// it (`recentsAutosaveName`, in Query.xib, XMLViewer.xib and XMLController),
    /// and the last query, which earlier versions stored: names, identifiers,
    /// birth dates and accession numbers of patients.
    private static let recentSearches: Set<String> = [
        NetworkPreferences.savedQuerySettings.name,
        "LastQueryPatientName", "LastQueryPatientID", "LastQueryPatientAccessionNumber", "LastQueryPatientStudyDescription",
        "LastQueryReferingPhysician", "LastQueryPatientComments", "LastQueryInstitutionName", "LastCustomField",
        "xml meta data search", "XMLSearchSaveName"
    ]

    /// Not a setting: in an exported file, the names of the settings that were
    /// at their default value when it was saved, which have no value there.
    static let atDefaultKey = "IsiXSettingsAtDefault"

    /// Settings whose default value is made from this computer or this build:
    /// at its default in a file, one says nothing about another computer.
    private static let defaultsOfThisMac: Set<String> = [
        NetworkPreferences.aeTitle.name, VolumeRenderingPreferences.maximum3DTexture.name,
        VolumeRenderingPreferences.maximum3DTextureWithShading.name, ApplicationPreferences.macAppStore.name
    ]

    /// Settings a launch takes for those of an earlier version when nothing is
    /// stored, opening the listener or the links to any address: the default
    /// value is stored rather than the user's own removed.
    private static let alwaysStored: Set<String> = [
        NetworkPreferences.listenerQueryScope.name, NetworkPreferences.linkSchemeSupport.name
    ]

    /// Clinical records of the lesion follow-up that earlier versions kept
    /// among the preferences and that wait there to be moved to the database
    /// folder. They are not settings: none is reset, exported or imported.
    private static func isRecord(_ key: String) -> Bool {
        key.hasPrefix("IsiX.FollowUp.") || key.hasPrefix("IsiX.CTResponse.")
    }

    private static func portable(_ values: [String: Any], defaults: UserDefaults) -> [String: Any] {
        let global = defaults.persistentDomain(forName: UserDefaults.globalDomain) ?? [:]
        return values.filter { key, _ in
            guard !localKeys.contains(key), !machineState.contains(key), !recentSearches.contains(key), key != atDefaultKey, !isRecord(key),
                  global[key] == nil else { return false }
            // Older exports contain system keys even if this Mac has never set them.
            return !["Apple", "NS", "com.apple.", "WebKit", "AKLast", "CGFont", "Country", "KB_"].contains(where: key.hasPrefix)
        }
    }

    /// The settings the user changed, and the names of those at their default
    /// value, so that loading the file over other settings brings these back too.
    public static func export(from defaults: UserDefaults, domain: String, registered: [String: Any]) -> [String: Any] {
        let persisted = defaults.persistentDomain(forName: domain) ?? [:]
        var settings = portable(persisted, defaults: defaults).filter { key, value in
            guard let original = registered[key] else { return true }
            return !(value as AnyObject).isEqual(original)
        }
        // A value imposed by a managed profile is not the default.
        let atDefault = portable(registered, defaults: defaults).keys.filter {
            settings[$0] == nil && !defaultsOfThisMac.contains($0) && !defaults.objectIsForced(forKey: $0)
        }
        if !atDefault.isEmpty { settings[atDefaultKey] = atDefault.sorted() }
        return settings
    }

    /// Takes every setting back to its default value.
    public static func reset(_ defaults: UserDefaults) {
        for key in defaults.dictionaryRepresentation().keys where !isRecord(key) {
            defaults.removeObject(forKey: key)
        }
    }

    /// Writes the settings of a file. With `registered`, the default values of
    /// the application, the settings the file names as being at their default
    /// go back to it: for a file the user chose to replace the settings with.
    /// Without, as at each launch, the settings are only added to.
    public static func apply(_ values: [String: Any], to defaults: UserDefaults, restoringDefaults registered: [String: Any]? = nil) {
        if let registered, let atDefault = values[atDefaultKey] as? [String] {
            let restorable = portable(registered, defaults: defaults)
            for key in atDefault where values[key] == nil && !defaultsOfThisMac.contains(key) {
                guard let original = restorable[key] else { continue }
                defaults.set(alwaysStored.contains(key) ? original : nil, forKey: key)
            }
        }
        for (key, value) in portable(values, defaults: defaults) {
            defaults.set(value, forKey: key)
        }
    }
}
