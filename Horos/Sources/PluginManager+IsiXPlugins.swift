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
import IsiXPluginLoading
import IsiXPreferences
import IsiXStorage

/// The plugin manager's entries for `.isixplugin` bundles, the plugin API
/// version 1, and the admission it shares with the plugins made for Horos or
/// OsiriX. Discovery, `DoNotLoad.txt`, duplicates, `--LoadPlugin`, the
/// isolated development folders, protected mode, the signature check and the
/// crash marker are the plugin manager's; what the bundle is, which loader it
/// goes to, and whether it may run or be installed, is decided by
/// IsiXPluginLoading before any of its code is loaded, and IsiXPluginHost runs
/// a version 1 plugin.
///
/// The store package has none of that discovery: it loads the version 1
/// plugins inside itself that `PluginChannelRule` lets through, each with a
/// switch the user keeps, and this is its only loader.
extension PluginManager {
    @objc(loadIsiXPluginAtPath:)
    class func loadIsiXPlugin(atPath path: String!) {
        #if MACAPPSTORE
        // Whoever asks, and whatever the path: only what the rule of the store
        // package lets through is opened.
        let verdict = PluginManager.embeddedPluginRule().verdict(for: EmbeddedPlugins.candidate(
            forBundleAt: URL(fileURLWithPath: path ?? ""), plugInsFolder: Bundle.main.builtInPlugInsURL))
        guard verdict == .load else {
            NSLog("Plugin not loaded by the store package: %@ (%@)", path ?? "", String(describing: verdict))
            return
        }
        #endif
        let diagnosticPath = (path as NSString?)?.resolvingAlias()
        guard DCMPix.isRunOsiriXInProtectedModeActivated() == false else {
            PluginManagerCAPIRecordLoad(diagnosticPath, NSLocalizedString("Blocked", comment: ""), NSLocalizedString("Loading is disabled by protected mode or the plugin signature policy. Check protected mode and obtain a compatible plugin from its author.", comment: ""))
            return
        }
        // Records its own refusal.
        guard PluginManager.isPluginBundleSignatureValid(path) else { return }
        let resolved = (path as NSString).resolvingAlias() as String
        PluginManager.startProtectForCrash(withPath: resolved)
        defer { PluginManager.endProtectForCrash() }
        var outcome: IsiXPluginHost.Outcome?
        // Loading the bundle runs its initializers: an Objective-C or C++
        // exception that escapes them is caught here, as one that escapes the
        // plugin's activation is in the host.
        do {
            try IsiXPluginExceptionGuard.perform {
                outcome = onMainActorSync { IsiXPluginHost.shared.loadPlugin(at: URL(fileURLWithPath: resolved)) }
            }
        } catch {
            let exception = IsiXPluginException(error as NSError)
            PluginManager.recordNotLoaded(diagnosticPath, state: NSLocalizedString("Load failed", comment: ""),
                                          reason: String(format: NSLocalizedString("Plugin initialization failed: %@. Obtain an updated plugin from its author.", comment: ""),
                                                         exception.description as NSString))
            NSLog("******** IsiX plugin loading exception: %@", exception.description)
            return
        }
        guard let outcome else { return }
        switch outcome.state {
        case .loaded:
            PluginManagerCAPIRecordLoad(diagnosticPath, NSLocalizedString("Loaded", comment: ""),
                                        NSLocalizedString("The bundle and its principal class loaded and registration completed in this session.", comment: ""))
        case .incompatible:
            PluginManager.recordNotLoaded(diagnosticPath, state: NSLocalizedString("Incompatible", comment: ""), reason: outcome.reason)
            NSLog("IsiX plugin not loaded: %@: %@", resolved, outcome.reason)
        case .duplicate:
            // Nothing is wrong with the bundle: the list and the notice say
            // that it is a second copy, and the notice which one.
            PluginManager.recordNotLoaded(diagnosticPath,
                                          state: NSLocalizedString("Duplicate plugin", comment: "State, in the plugins list, of a plugin that was not loaded because another one with its identifier was"),
                                          reason: outcome.reason, duplicate: true)
            NSLog("IsiX plugin not loaded, a duplicate: %@: %@", resolved, outcome.reason)
        case .failed:
            PluginManager.recordNotLoaded(diagnosticPath, state: NSLocalizedString("Load failed", comment: ""), reason: outcome.reason)
            NSLog("IsiX plugin load failed: %@: %@", resolved, outcome.reason)
        }
    }

    #if MACAPPSTORE
    /// The rule of the store package, with the switches as the preferences
    /// hold them now.
    class func embeddedPluginRule() -> PluginChannelRule {
        PluginChannelRule(channel: .appStore,
                          switches: PluginSwitches(stored: PreferencesSource.process.preferences[ApplicationPreferences.embeddedPluginsSwitchedOff]))
    }

    /// The plugin bundles of the PlugIns folder of the application's package,
    /// read from their files: the only folder the store package looks in.
    class func embeddedPlugins() -> [EmbeddedPlugin] {
        EmbeddedPlugins.list(inPlugInsFolder: Bundle.main.builtInPlugInsURL)
    }

    /// The discovery of the store package: every bundle inside the package is
    /// offered to the version 1 loader, which asks the rule. Nothing is moved,
    /// installed or removed, no folder of the user or of the computer is read,
    /// and the command line names no plugin. A plugin the previous launch
    /// did not finish loading is switched off before any is opened.
    class func loadEmbeddedPlugins() {
        PluginManager.switchOffEmbeddedPluginThatStoppedTheLaunch()
        for plugin in PluginManager.embeddedPlugins() {
            PluginManager.loadIsiXPlugin(atPath: plugin.url.path)
        }
    }

    /// Reads the note the loader keeps while a plugin loads or runs
    /// (`startProtectForCrash`), which a run that ended inside a plugin left
    /// behind, and removes it. When it names a plugin inside the package that
    /// was loading, that plugin is switched off, as the user would in the
    /// plugin manager, and the user is told which one it was
    /// (`EmbeddedPluginRecovery`): the package is sealed, so nothing is moved
    /// or restored as the direct package does. The note is gone before the
    /// alert, so this happens once.
    class func switchOffEmbeddedPluginThatStoppedTheLaunch() {
        let notePath: String = PluginManager.crashMarkerPath()
        guard FileManager.default.fileExists(atPath: notePath) else { return }
        // An unreadable note reads as an empty path, which is nobody's plugin.
        let note = PluginCrashMarker(contents: (try? String(contentsOfFile: notePath, encoding: .utf8)) ?? "")
        try? FileManager.default.removeItem(atPath: notePath)
        let recovery = EmbeddedPluginRecovery(note: note, embedded: PluginManager.embeddedPlugins(), rule: PluginManager.embeddedPluginRule())
        guard let stopped = recovery.stopped else {
            NSLog("Plugin note left by the previous run: %@ (%@); no plugin is switched off", (note.pluginPath as NSString).lastPathComponent as NSString,
                  note.phase.rawValue as NSString)
            return
        }
        PreferencesSource.process.preferences.set(recovery.switches.stored, for: ApplicationPreferences.embeddedPluginsSwitchedOff)
        NSLog("Plugin switched off: %@ did not finish loading in the previous launch", stopped.url.lastPathComponent as NSString)
        _ = HorosAlertPanel.runInformational(
            title: NSLocalizedString("Plugins", comment: ""),
            message: String(format: NSLocalizedString("IsiX DICOM Viewer did not finish loading the plugin “%@” the last time it opened, so the plugin has been switched off. You can switch it on again in Plugin Manager.", comment: "The name of the plugin"),
                            stopped.name as NSString),
            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }
    #endif

    /// Whether an item whose target is this class is enabled. The "No plugins
    /// available for this menu" items say that a menu is empty and lead
    /// nowhere: they are text, disabled in every channel.
    @MainActor @objc(validateMenuItem:)
    class func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != NSSelectorFromString("noPlugins:")
    }

    /// Whether the bundle's metadata and executable make it loadable by its
    /// format's loader, read without loading it.
    class func isIsiXPluginCompatible(atPath path: String) -> Bool {
        PluginInspector().inspect(bundleAt: URL(fileURLWithPath: path)).isLoadable
    }

    /// Why a bundle cannot be installed, or nil when it can: a bundle that does
    /// not inspect clean by its format's rules, such as one for another
    /// architecture or a former plugin renamed to `.isixplugin`, read from its
    /// files only; and a plugin made for Horos or OsiriX whose port to the
    /// current API is installed, which would stay beside the port and never load.
    class func pluginInstallRefusal(atPath path: String!) -> String? {
        guard let path, !path.isEmpty else { return NSLocalizedString("Check the plugin bundle, architecture and signature.", comment: "") }
        if let refusal = PluginAdmission.refusal(forBundleAt: URL(fileURLWithPath: path)) { return refusal.summary }
        guard PluginAdmission.kind(of: path) == .formerAPI else { return nil }
        let folders = [PluginManager.activeDirectories(), PluginManager.inactiveDirectories()].flatMap { $0 as? [String] ?? [] }
        guard let port = SameNamePlugins.installed(namedAs: path, in: folders).first(where: { PluginAdmission.kind(of: $0) == .version1 }) else { return nil }
        return String(format: NSLocalizedString("%@, the version of this plugin for the current plugin API, is installed and is the one that loads. To install this one, delete that one in Plugins Manager first.", comment: "The file name of the installed plugin"),
                      (port as NSString).lastPathComponent)
    }

    /// Whether the plugin manager may activate, deactivate, move or delete the
    /// bundle `name` of `folder`: a plugin bundle of any of the three formats.
    class func mayManagePlugin(inFolder folder: Any?, named name: String) -> Bool {
        guard let folder = folder as? String else { return false }
        return PluginAdmission.mayManage(bundleAt: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }

    /// Whether a catalog's download is a version 1 plugin package: the update
    /// catalogs offer only those.
    class func isVersion1Download(_ downloadURL: Any?) -> Bool {
        guard let text = downloadURL as? String, let url = URL(string: text) else { return false }
        var name = url.lastPathComponent
        if (name as NSString).pathExtension.lowercased() == "zip" { name = (name as NSString).deletingPathExtension }
        return PluginAdmission.kind(of: name) == .version1
    }

    class func addIsiXPluginMenuItems(_ filtersMenu: NSMenu?, _ roisMenu: NSMenu?, _ othersMenu: NSMenu?, _ dbMenu: NSMenu?,
                                      _ reportMenu: NSMenu?) {
        nonisolated(unsafe) let menus = (filtersMenu, roisMenu, othersMenu, dbMenu, reportMenu)
        onMainActorSync {
            IsiXPluginHost.shared.addMenuItems(filters: menus.0, rois: menus.1, others: menus.2, database: menus.3, report: menus.4)
        }
    }

    /// The identifier of the Report item of the Plugins menu (MainMenu.xib).
    static let reportMenuItemIdentifier = "org.horos.menu.plugins.report"

    /// The Report menu that stands beside `dbMenu` in the application's
    /// Plugins menu; nil for menus that are not the application's own.
    /// +setMenus:::: takes four menus, and plugins made for Horos or OsiriX
    /// call it as it is: the fifth is found from the fourth.
    class func reportMenu(beside dbMenu: NSMenu?) -> NSMenu? {
        dbMenu?.supermenu?.items.first { $0.identifier?.rawValue == reportMenuItemIdentifier }?.submenu
    }
}
