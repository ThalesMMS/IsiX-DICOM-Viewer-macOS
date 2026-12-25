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
import Foundation
import IsiXPreferences

/// Persistent menu shortcuts for plugins and reconstruction viewers.
///
/// The Hot Keys pane still owns single-key viewer tools. This catalogue is
/// the in-app preference for menu items that currently have no equivalent:
/// 2D/3D MPR, curved MPR, MIP, volume and surface rendering, endoscopy, the
/// filters the application provides itself, and each plugin title: the menu
/// titles a former plugin declares, and the commands a plugin of the current
/// API registers.
/// An assignment that would steal another command is refused. Who has a key
/// already is MenuShortcutRules of IsiXPreferences.
@objc(HorosMenuShortcutCatalog)
public final class MenuShortcutCatalog: NSObject {
    @objc public static let defaultsKey = "HorosMenuShortcuts"
    /// The shortcuts commands suggested for themselves and were offered
    /// once, by command: the keys each one asked for.
    static let offersDefaultsKey = "HorosMenuShortcutOffers"
    /// What the identifier of a command of a plugin of the current API
    /// starts with; a former plugin's starts with "plugin.".
    static let kitCommandPrefix = "isixplugin."
    @objc public static let didChangeNotification = Notification.Name("HorosMenuShortcutsDidChange")

    @objc public static let orthogonalMPRID = "reconstruction.orthogonalMPR"
    @objc public static let threeDMPRID = "reconstruction.3dMPR"
    @objc public static let curvedMPRID = "reconstruction.curvedMPR"
    /// The curved MPR's action with tag 11: Vessel Analysis.
    @objc public static let vesselAnalysisID = "reconstruction.vesselAnalysis"
    @objc public static let mipID = "reconstruction.mip"
    @objc public static let volumeRenderingID = "reconstruction.vr"
    @objc public static let surfaceRenderingID = "reconstruction.sr"
    @objc public static let endoscopyID = "reconstruction.endoscopy"

    /// ROI > Show/Hide Masks: every mask layer of the 2D viewer hidden or
    /// shown at once. It has no key until the user gives it one.
    @objc public static let toggleMasksID = "viewer.toggleMasks"

    private static var viewerActions: [(action: String, id: String, title: String)] {
        [
            ("toggleMasks:", toggleMasksID, toggleMasksTitle),
            ("saveWindowsState:", "viewer.saveWorkspace", NSLocalizedString("Save Workspace State", comment: "")),
            ("loadWindowsState:", "viewer.loadWorkspace", NSLocalizedString("Load Workspace State", comment: "")),
            ("SyncSeries:", "viewer.syncSeries", NSLocalizedString("Sync Series (Different Studies) at Current Position", comment: "")),
            ("toggleViewerToolbar:", "viewer.toolbar", NSLocalizedString("Show 2D Viewer Toolbar", comment: "")),
            ("toggleViewerTitles:", "viewer.titles", NSLocalizedString("Hide Tiled Viewer Titles", comment: "")),
        ]
    }

    /// The filters the application provides itself, in the Plugins menu with
    /// no bundle behind them.
    @objc public static let t1FitMapID = "native.t1FitMap"
    @objc public static let t2FitMapID = "native.t2FitMap"
    @objc public static let roiEnhancementID = "native.roiEnhancement"

    /// Each of those filters: the title it is registered under, which is the
    /// title of its menu item in every language, and its identifier, which
    /// does not follow the title.
    static let nativeFilters: [(title: String, id: String)] = [
        ("T1 Fit Map", t1FitMapID), ("T2 Fit Map", t2FitMapID), ("ROI Enhancement", roiEnhancementID),
    ]

    private static let commandFlag = NSEvent.ModifierFlags.command.rawValue
    private static let shiftFlag = NSEvent.ModifierFlags.shift.rawValue
    private static let optionFlag = NSEvent.ModifierFlags.option.rawValue
    private static let controlFlag = NSEvent.ModifierFlags.control.rawValue
    private static let modifierMask: UInt = commandFlag | shiftFlag | optionFlag | controlFlag

    @objc public static func reconstructionCommands() -> [[String: Any]] {
        [
            command(id: orthogonalMPRID, title: NSLocalizedString("2D Orthogonal MPR", comment: "Reconstruction command"), selector: "orthogonalMPRViewer:", tag: 8),
            command(id: threeDMPRID, title: NSLocalizedString("3D MPR", comment: "Reconstruction command"), selector: "mprViewer:", tag: 10),
            command(id: curvedMPRID, title: NSLocalizedString("3D Curved-MPR", comment: "Reconstruction command"), selector: "cprViewer:", tag: 1),
            command(id: vesselAnalysisID, title: NSLocalizedString("Vessel Analysis", comment: "Reconstruction command"), selector: "cprViewer:", tag: 11),
            command(id: mipID, title: NSLocalizedString("3D MIP", comment: "Reconstruction command"), selector: "VRViewer:", tag: 3),
            command(id: volumeRenderingID, title: NSLocalizedString("3D Volume Rendering", comment: "Reconstruction command"), selector: "VRViewer:", tag: 4),
            command(id: surfaceRenderingID, title: NSLocalizedString("3D Surface Rendering", comment: "Reconstruction command"), selector: "SRViewer:", tag: 5),
            command(id: endoscopyID, title: NSLocalizedString("3D Endoscopy", comment: "Reconstruction command"), selector: "endoscopyViewer:", tag: 9),
        ]
    }

    /// The commands of the 2D viewer the shortcut pane lists, in their own group.
    @objc public static func viewerCommands() -> [[String: Any]] {
        viewerActions.map { ["id": $0.id, "title": $0.title, "group": "viewer"] }
    }

    private static var toggleMasksTitle: String {
        NSLocalizedString("Show/Hide Masks", comment: "Hides or shows every mask layer of the 2D viewer at once")
    }

    /// The filters of the application, as the panel lists them: with the
    /// plugins, whose menus hold them, under the name each menu item shows.
    @objc public static func nativeFilterCommands() -> [[String: Any]] {
        nativeFilters.map { ["id": $0.id, "title": shownTitle(ofNativeFilter: $0.title), "group": "plugin"] }
    }

    /// The name the menu shows for the filter registered as `title`: ROI
    /// Enhancement as its chart window is titled; the others have no other.
    private static func shownTitle(ofNativeFilter title: String) -> String {
        title == "ROI Enhancement"
            ? NSLocalizedString("ROI Enhancement", comment: "Title of the chart of ROI values over the phases of a 4D series, and of its alerts")
            : title
    }

    /// The English titles of the reconstruction commands, as a nib that is
    /// not translated carries them: the keys of their localized titles.
    static let reconstructionTitleKeys: [String: String] = [
        orthogonalMPRID: "2D Orthogonal MPR", threeDMPRID: "3D MPR", curvedMPRID: "3D Curved-MPR",
        vesselAnalysisID: "Vessel Analysis", mipID: "3D MIP", volumeRenderingID: "3D Volume Rendering",
        surfaceRenderingID: "3D Surface Rendering", endoscopyID: "3D Endoscopy",
    ]

    /// Gives the reconstruction items of `menu` that still carry their
    /// English title the title of the running language. The 2D/3D pull-down
    /// of the 2D viewer comes from the viewer's nib: a language without a nib
    /// of its own opens the English one, and a nib may leave these items
    /// untranslated, so the pull-down read in English beside a translated
    /// menu bar. An item a nib translated keeps the nib's title.
    @objc(localizeReconstructionTitlesInMenu:)
    public static func localizeReconstructionTitles(in menu: NSMenu) {
        let titles = Dictionary(uniqueKeysWithValues: reconstructionCommands().compactMap { command -> (String, String)? in
            guard let id = string(command["id"]), let title = string(command["title"]) else { return nil }
            return (id, title)
        })
        for item in menu.items {
            guard let id = commandID(for: item), item.title == reconstructionTitleKeys[id], let title = titles[id] else { continue }
            item.title = title
        }
    }

    @objc(pluginCommandIDWithPlugin:menuTitle:)
    public static func pluginCommandID(plugin: String, menuTitle: String) -> String {
        "plugin.\(plugin).\(menuTitle)"
    }

    /// The identifier of the command `command` of the plugin of the current
    /// API whose bundle identifier is `plugin`: by the two identifiers, which
    /// stay when the title of the command is translated or reworded.
    static func kitCommandID(plugin: String, command: String) -> String {
        "\(kitCommandPrefix)\(plugin).\(command)"
    }

    /// A command of a plugin of the current API, as the panel lists it.
    static func kitCommand(plugin: String, pluginName: String, command: String, title: String) -> [String: Any] {
        ["id": kitCommandID(plugin: plugin, command: command), "title": title, "group": "plugin", "plugin": pluginName]
    }

    /// Offers the command `commandID` the shortcut it suggests for itself,
    /// once: free keys become its assignment in `defaults`, as if the user
    /// had typed them in the panel, and keys something else has are refused
    /// as the panel refuses them. From then on the shortcut is the user's, to
    /// change or remove in the panel; removed, it does not come back.
    /// `existingCommands` are the commands of every loaded plugin and of the
    /// application (`existingCommandIDs`): the keys of a command that is not
    /// there any more are free, and its assignment goes when they are given.
    /// Answers the conflict that refused it, nil otherwise.
    @discardableResult
    static func offerSuggested(keyEquivalent: String, modifierFlags: UInt, toCommand commandID: String, defaults: UserDefaults,
                               existingCommands: Set<String>, occupiedMenuShortcuts: [[String: Any]],
                               viewerHotKeys: [String: Any]) -> [String: Any]? {
        let suggested = MenuShortcut(keyEquivalent: keyEquivalent, modifierFlags: modifierFlags)
        let record = MenuShortcutRules.offerRecord(of: suggested)
        var offered = (defaults.dictionary(forKey: offersDefaultsKey) ?? [:]).compactMapValues { $0 as? String }
        let current = assignments(from: defaults)
        let decision = MenuShortcutRules.decision(suggesting: suggested, forCommand: commandID, offered: offered,
                                                  assignments: current.mapValues(shortcut), existing: existingCommands,
                                                  occupied: occupied(occupiedMenuShortcuts), viewerHotKeys: Array(viewerHotKeys.keys))
        // Recorded whatever came of it: an offer the user's own shortcut made
        // unnecessary is not made later, when the user removes that shortcut.
        if offered[commandID] != record {
            offered[commandID] = record
            defaults.set(offered, forKey: offersDefaultsKey)
        }
        switch decision {
        case .leave:
            return nil
        case .assign:
            let assigned = suggested.withMenuModifier
            save(giving(binding(keyEquivalent: assigned.keyEquivalent, modifierFlags: assigned.modifierFlags),
                        to: commandID, in: current, existingCommands: existingCommands), to: defaults)
            return nil
        case .refuse(let conflict):
            return dictionary(conflict)
        }
    }

    @objc public static func pluginCommands(fromDescriptors descriptors: [[String: Any]]) -> [[String: Any]] {
        var result: [[String: Any]] = []
        for descriptor in descriptors {
            guard let name = string(descriptor["name"]), !name.isEmpty else { continue }
            let titles = descriptor["menuTitles"] as? [String] ?? []
            for title in titles where isAssignablePluginTitle(title) {
                result.append([
                    "id": pluginCommandID(plugin: name, menuTitle: title),
                    "title": title,
                    "group": "plugin",
                    "plugin": name,
                ])
            }
        }
        return result
    }

    /// The commands a shortcut can be given to. A filter of the application
    /// whose title a loaded plugin declares is left out: the item of that
    /// title is the plugin's, listed as such.
    @objc public static func assignableCommands(pluginDescriptors: [[String: Any]]) -> [[String: Any]] {
        let declared = Set(pluginDescriptors.flatMap { $0["menuTitles"] as? [String] ?? [] })
        let natives = zip(nativeFilters, nativeFilterCommands()).filter { !declared.contains($0.0.title) }.map(\.1)
        return reconstructionCommands() + natives + pluginCommands(fromDescriptors: pluginDescriptors)
    }

    /// The commands that exist, by identifier: the `listed` ones, which the
    /// panel shows, and those of the items of `menu`. Of two former plugins
    /// with the same menu title the panel lists one, and the menu has both.
    static func existingCommandIDs(listed: [[String: Any]], in menu: NSMenu?) -> Set<String> {
        var result = Set(listed.compactMap { string($0["id"]) })
        func collect(from menu: NSMenu) {
            for item in menu.items {
                if let id = commandID(for: item) { result.insert(id) }
                if let submenu = item.submenu { collect(from: submenu) }
            }
        }
        if let menu { collect(from: menu) }
        return result
    }

    @objc(bindingWithKeyEquivalent:modifierFlags:)
    public static func binding(keyEquivalent: String, modifierFlags: UInt) -> [String: Any] {
        [
            "keyEquivalent": keyEquivalent,
            "modifierFlags": modifierFlags,
        ]
    }

    /// A letter typed without a menu modifier becomes Command+letter.
    @objc(menuBindingWithKeyEquivalent:modifierFlags:)
    public static func menuBinding(keyEquivalent: String, modifierFlags: UInt) -> [String: Any] {
        var flags = modifierFlags & modifierMask
        if !hasMenuModifier(flags) {
            flags |= commandFlag
        }
        return binding(keyEquivalent: keyEquivalent, modifierFlags: flags)
    }

    @objc public static func assignments(from defaults: UserDefaults) -> [String: [String: Any]] {
        guard let stored = defaults.dictionary(forKey: defaultsKey) else { return [:] }
        var result: [String: [String: Any]] = [:]
        for (key, value) in stored {
            if let binding = value as? [String: Any], string(binding["keyEquivalent"])?.isEmpty == false {
                result[key] = [
                    "keyEquivalent": string(binding["keyEquivalent"]) ?? "",
                    "modifierFlags": uint(binding["modifierFlags"]),
                ]
            }
        }
        return result
    }

    @objc public static func save(_ assignments: [String: [String: Any]], to defaults: UserDefaults) {
        var stored: [String: [String: Any]] = [:]
        for (key, binding) in assignments {
            guard let equivalent = string(binding["keyEquivalent"]), !equivalent.isEmpty else { continue }
            stored[key] = [
                "keyEquivalent": equivalent,
                "modifierFlags": uint(binding["modifierFlags"]),
            ]
        }
        defaults.set(stored, forKey: defaultsKey)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    @objc public static func proposing(
        assignment: [String: Any]?,
        forCommand commandID: String,
        currentAssignments: [String: [String: Any]],
        occupiedMenuShortcuts: [[String: Any]],
        viewerHotKeys: [String: Any]
    ) -> [String: Any] {
        // Whoever does not say which commands exist finds every assigned one in the way.
        proposing(assignment: assignment, forCommand: commandID, currentAssignments: currentAssignments,
                  existingCommands: Set(currentAssignments.keys), occupiedMenuShortcuts: occupiedMenuShortcuts, viewerHotKeys: viewerHotKeys)
    }

    /// What becomes of the assignments when the user gives `assignment` to the
    /// command, or removes its shortcut with nil: accepted, with the new ones,
    /// or refused with the conflict. The keys of a command that is not among
    /// `existingCommands` are free, and its assignment goes with them.
    static func proposing(assignment: [String: Any]?, forCommand commandID: String, currentAssignments: [String: [String: Any]],
                          existingCommands: Set<String>, occupiedMenuShortcuts: [[String: Any]],
                          viewerHotKeys: [String: Any]) -> [String: Any] {
        let equivalent = string(assignment?["keyEquivalent"]) ?? ""
        if assignment == nil || equivalent.isEmpty {
            var next = currentAssignments
            next.removeValue(forKey: commandID)
            return ["accepted": true, "assignments": next]
        }
        let proposed = [
            "keyEquivalent": equivalent,
            "modifierFlags": uint(assignment?["modifierFlags"]),
        ] as [String: Any]
        if let clash = conflict(assigning: proposed, toCommand: commandID, currentAssignments: currentAssignments,
                                existingCommands: existingCommands, occupiedMenuShortcuts: occupiedMenuShortcuts,
                                viewerHotKeys: viewerHotKeys) {
            return ["accepted": false, "assignments": currentAssignments, "conflict": clash]
        }
        return ["accepted": true, "assignments": giving(proposed, to: commandID, in: currentAssignments, existingCommands: existingCommands)]
    }

    /// `assignments` with `binding` given to the command, and without those of
    /// commands that do not exist any more and had its keys.
    private static func giving(_ binding: [String: Any], to commandID: String, in assignments: [String: [String: Any]],
                               existingCommands: Set<String>) -> [String: [String: Any]] {
        var next = assignments
        for id in MenuShortcutRules.leftBehind(withKeysOf: shortcut(binding), givenTo: commandID,
                                               assignments: assignments.mapValues(shortcut), existing: existingCommands) {
            next.removeValue(forKey: id)
        }
        next[commandID] = binding
        return next
    }

    @objc public static func conflict(
        assigning: [String: Any],
        toCommand commandID: String,
        currentAssignments: [String: [String: Any]],
        occupiedMenuShortcuts: [[String: Any]],
        viewerHotKeys: [String: Any]
    ) -> [String: Any]? {
        conflict(assigning: assigning, toCommand: commandID, currentAssignments: currentAssignments,
                 existingCommands: Set(currentAssignments.keys), occupiedMenuShortcuts: occupiedMenuShortcuts, viewerHotKeys: viewerHotKeys)
    }

    private static func conflict(assigning: [String: Any], toCommand commandID: String, currentAssignments: [String: [String: Any]],
                                 existingCommands: Set<String>, occupiedMenuShortcuts: [[String: Any]],
                                 viewerHotKeys: [String: Any]) -> [String: Any]? {
        MenuShortcutRules.conflict(assigning: shortcut(assigning), toCommand: commandID,
                                   assignments: currentAssignments.mapValues(shortcut), existing: existingCommands,
                                   occupied: occupied(occupiedMenuShortcuts), viewerHotKeys: Array(viewerHotKeys.keys)).map(dictionary)
    }

    /// A binding of the stored assignments as the rules read it.
    private static func shortcut(_ binding: [String: Any]) -> MenuShortcut {
        MenuShortcut(keyEquivalent: string(binding["keyEquivalent"]) ?? "", modifierFlags: uint(binding["modifierFlags"]))
    }

    /// The menu items that have a shortcut, as the rules read them.
    private static func occupied(_ items: [[String: Any]]) -> [OccupiedMenuShortcut] {
        items.map { OccupiedMenuShortcut(title: string($0["title"]) ?? "", shortcut: shortcut($0), commandID: string($0["commandID"])) }
    }

    /// A conflict as the panel and Objective-C read it.
    private static func dictionary(_ conflict: MenuShortcutConflict) -> [String: Any] {
        switch conflict {
        case .assignment(let commandID):
            return ["kind": "assignment", "commandID": commandID, "title": title(forCommand: commandID)]
        case .menu(let title, let commandID):
            return ["kind": "menu", "title": title, "commandID": commandID ?? ""]
        case .hotKey(let key):
            return ["kind": "hotkey", "key": key, "title": key]
        }
    }

    @objc public static func commandID(for item: NSMenuItem) -> String? {
        if item.isSeparatorItem { return nil }
        let action = item.action.map(NSStringFromSelector) ?? ""
        switch action {
        case "orthogonalMPRViewer:":
            return orthogonalMPRID
        case "mprViewer:":
            return threeDMPRID
        case "cprViewer:":
            return item.tag == 11 ? vesselAnalysisID : curvedMPRID
        case "VRViewer:":
            return item.tag == 3 ? mipID : volumeRenderingID
        case "SRViewer:":
            return surfaceRenderingID
        case "endoscopyViewer:":
            return endoscopyID
        case "executeFilter:", "executeFilterDB:", "endBlendingType:":
            if let plugin = pluginName(from: item.representedObject) {
                return pluginCommandID(plugin: plugin, menuTitle: item.title)
            }
            // An item that names no plugin and has the title of a filter of
            // the application is that filter's: the viewer finds it by the
            // title, which no language changes.
            guard action == "executeFilter:", item.representedObject == nil else { return nil }
            return nativeFilters.first { $0.title == item.title }?.id
        case "runCommand:":
            // An item of a plugin of the current API: its plugin and its command.
            guard let pair = item.representedObject as? [String], pair.count == 2 else { return nil }
            return kitCommandID(plugin: pair[0], command: pair[1])
        default:
            return viewerActions.first(where: { $0.action == action })?.id
        }
    }

    @objc public static func occupiedShortcuts(in menu: NSMenu) -> [[String: Any]] {
        var result: [[String: Any]] = []
        collectOccupiedShortcuts(from: menu, into: &result)
        return result
    }

    @objc public static func apply(_ assignments: [String: [String: Any]], to menu: NSMenu) {
        for item in menu.items {
            if let identifier = commandID(for: item), isManaged(identifier) {
                if let binding = assignments[identifier],
                   let equivalent = string(binding["keyEquivalent"]), !equivalent.isEmpty {
                    item.keyEquivalent = equivalent
                    item.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: uint(binding["modifierFlags"]))
                } else {
                    item.keyEquivalent = ""
                    item.keyEquivalentModifierMask = .command
                }
            }
            if let submenu = item.submenu {
                apply(assignments, to: submenu)
            }
        }
    }

    @objc(applyStoredAssignmentsToMenus:)
    public static func applyStoredAssignments(to menus: [NSMenu]) {
        applyStoredAssignments(from: .standard, to: menus)
    }

    @objc(applyStoredAssignmentsFromDefaults:toMenus:)
    public static func applyStoredAssignments(from defaults: UserDefaults, to menus: [NSMenu]) {
        let stored = assignments(from: defaults)
        for menu in menus {
            apply(stored, to: menu)
        }
    }

    @objc public static func displayString(forBinding binding: [String: Any]?) -> String {
        guard let binding,
              let equivalent = string(binding["keyEquivalent"]), !equivalent.isEmpty else {
            return ""
        }
        return displayString(keyEquivalent: equivalent, modifierFlags: uint(binding["modifierFlags"]))
    }

    @objc public static func displayString(keyEquivalent: String, modifierFlags: UInt) -> String {
        let flags = NSEvent.ModifierFlags(rawValue: modifierFlags)
        var parts = ""
        if flags.contains(.control) { parts += "⌃" }
        if flags.contains(.option) { parts += "⌥" }
        if flags.contains(.shift) { parts += "⇧" }
        if flags.contains(.command) { parts += "⌘" }
        parts += keyEquivalent.uppercased()
        return parts
    }

    @objc public static func pluginDescriptors(fromPluginDictionary dictionary: [AnyHashable: Any]?) -> [[String: Any]] {
        var seen = Set<String>()
        var result: [[String: Any]] = []
        guard let values = dictionary?.values else { return result }
        for value in values {
            guard let bundle = value as? Bundle else { continue }
            let executable = bundle.infoDictionary?["CFBundleExecutable"] as? String
            let name = (executable?.isEmpty == false)
                ? executable!
                : bundle.bundleURL.deletingPathExtension().lastPathComponent
            if name.isEmpty || seen.contains(name) { continue }
            seen.insert(name)
            let titles = (bundle.infoDictionary?["MenuTitles"] as? [String]) ?? []
            result.append(["name": name, "menuTitles": titles])
        }
        return result.sorted { string($0["name"]) ?? "" < string($1["name"]) ?? "" }
    }

    private static func command(id: String, title: String, selector: String, tag: Int) -> [String: Any] {
        [
            "id": id,
            "title": title,
            "group": "reconstruction",
            "selector": selector,
            "tag": tag,
        ]
    }

    private static func isAssignablePluginTitle(_ title: String) -> Bool {
        !title.isEmpty && title != "(-"
    }

    private static func isManaged(_ commandID: String) -> Bool {
        commandID.hasPrefix("reconstruction.") || commandID.hasPrefix("native.") || commandID.hasPrefix("plugin.")
            || commandID.hasPrefix(kitCommandPrefix) || commandID.hasPrefix("viewer.")
    }

    private static func hasMenuModifier(_ flags: UInt) -> Bool {
        (flags & (commandFlag | optionFlag | controlFlag)) != 0
    }

    private static func pluginName(from represented: Any?) -> String? {
        if let name = represented as? String, !name.isEmpty { return name }
        if let bundle = represented as? Bundle {
            return bundle.infoDictionary?["CFBundleExecutable"] as? String
        }
        if let dictionary = represented as? [String: Any] {
            return string(dictionary["pluginName"]) ?? string(dictionary["name"])
        }
        return nil
    }

    private static func collectOccupiedShortcuts(from menu: NSMenu, into result: inout [[String: Any]]) {
        for item in menu.items {
            if !item.isSeparatorItem, !item.keyEquivalent.isEmpty {
                var entry: [String: Any] = [
                    "title": item.title,
                    "keyEquivalent": item.keyEquivalent,
                    "modifierFlags": item.keyEquivalentModifierMask.rawValue,
                ]
                if let identifier = commandID(for: item) {
                    entry["commandID"] = identifier
                }
                result.append(entry)
            }
            if let submenu = item.submenu {
                collectOccupiedShortcuts(from: submenu, into: &result)
            }
        }
    }

    private static func title(forCommand commandID: String) -> String {
        if let match = reconstructionCommands().first(where: { string($0["id"]) == commandID }) {
            return string(match["title"]) ?? commandID
        }
        if let native = nativeFilters.first(where: { $0.id == commandID }) {
            return shownTitle(ofNativeFilter: native.title)
        }
        if let viewer = viewerActions.first(where: { $0.id == commandID }) {
            return viewer.title
        }
        if commandID.hasPrefix("plugin.") {
            return String(commandID.dropFirst("plugin.".count))
        }
        if commandID.hasPrefix(kitCommandPrefix) {
            return String(commandID.dropFirst(kitCommandPrefix.count))
        }
        return commandID
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func uint(_ value: Any?) -> UInt {
        if let number = value as? UInt { return number }
        if let number = value as? Int { return UInt(number) }
        if let number = value as? NSNumber { return number.uintValue }
        return 0
    }
}
