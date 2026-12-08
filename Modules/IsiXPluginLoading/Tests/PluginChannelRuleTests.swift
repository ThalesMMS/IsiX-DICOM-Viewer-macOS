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
import Testing
@testable import IsiXPluginLoading

@Suite struct PluginChannelRuleTests {
    typealias Candidate = PluginChannelRule.Candidate

    private func candidate(_ name: String, _ location: PluginChannelRule.Location, identifier: String? = "org.example.plugin") -> Candidate {
        Candidate(url: URL(fileURLWithPath: "/Applications/Viewer.app/Contents/PlugIns/" + name), location: location, identifier: identifier)
    }

    // MARK: what the store package loads

    @Test func storeLoadsVersion1PluginsInsideThePackage() {
        let rule = PluginChannelRule(channel: .appStore)
        #expect(rule.verdict(for: candidate("Finder.isixplugin", .insidePackage)) == .load)
        // The Finder ignores the case of an extension, and so does the rule.
        #expect(rule.verdict(for: candidate("Finder.IsiXPlugin", .insidePackage)) == .load)
        // Without an identifier there is no switch to read: the loader's
        // inspection is what refuses such a bundle.
        #expect(rule.verdict(for: candidate("Finder.isixplugin", .insidePackage, identifier: nil)) == .load)
    }

    @Test func storeRefusesWhatIsOutsideThePackage() {
        let rule = PluginChannelRule(channel: .appStore)
        #expect(rule.verdict(for: candidate("Finder.isixplugin", .pluginsFolder)) == .outsidePackage)
        #expect(rule.verdict(for: candidate("Finder.isixplugin", .commandLine)) == .outsidePackage)
    }

    @Test func storeRefusesFormerPluginsWhereverTheyAre() {
        let rule = PluginChannelRule(channel: .appStore)
        for pathExtension in PluginAdmission.formerExtensions {
            #expect(rule.verdict(for: candidate("Old." + pathExtension, .insidePackage)) == .formerAPI)
            #expect(rule.verdict(for: candidate("Old." + pathExtension, .pluginsFolder)) == .outsidePackage)
            #expect(rule.verdict(for: candidate("Old." + pathExtension, .commandLine)) == .outsidePackage)
        }
    }

    @Test func storeLeavesOutAPluginSwitchedOff() {
        var switches = PluginSwitches()
        switches.set(false, for: "org.example.backup")
        let rule = PluginChannelRule(channel: .appStore, switches: switches)
        #expect(rule.verdict(for: candidate("Backup.isixplugin", .insidePackage, identifier: "org.example.backup")) == .switchedOff)
        #expect(rule.verdict(for: candidate("Finder.isixplugin", .insidePackage, identifier: "org.example.finder")) == .load)
        // A switch lets nothing in from outside.
        #expect(rule.verdict(for: candidate("Finder.isixplugin", .pluginsFolder, identifier: "org.example.finder")) == .outsidePackage)
    }

    @Test func whatIsNotAPluginIsNeverLoaded() {
        for channel in [PluginChannelRule.Channel.direct, .appStore] {
            let rule = PluginChannelRule(channel: channel)
            #expect(rule.verdict(for: candidate("Notes.txt", .insidePackage)) == .notAPlugin)
            #expect(rule.verdict(for: candidate("Helper.plugin", .insidePackage)) == .notAPlugin)
            #expect(rule.verdict(for: candidate("isixplugin", .commandLine)) == .notAPlugin)
        }
    }

    @Test func storeLoadsInTheOrderGiven() {
        var switches = PluginSwitches()
        switches.set(false, for: "b")
        let rule = PluginChannelRule(channel: .appStore, switches: switches)
        let offered = [candidate("C.isixplugin", .insidePackage, identifier: "c"), candidate("B.isixplugin", .insidePackage, identifier: "b"),
                       candidate("Old.horosplugin", .insidePackage, identifier: "old"), candidate("U.isixplugin", .pluginsFolder, identifier: "u"),
                       candidate("L.isixplugin", .commandLine, identifier: "l"), candidate("A.isixplugin", .insidePackage, identifier: "a")]
        #expect(rule.loaded(among: offered).map(\.identifier) == ["c", "a"])
    }

    // MARK: the direct package

    @Test func directLoadsTheThreeFormatsFromEveryPlace() {
        // Switches are the store channel's: here they turn nothing off.
        var switches = PluginSwitches()
        switches.set(false, for: "org.example.plugin")
        let rule = PluginChannelRule(channel: .direct, switches: switches)
        for name in ["Finder.isixplugin"] + PluginAdmission.formerExtensions.map({ "Old." + $0 }) {
            for location in [PluginChannelRule.Location.insidePackage, .pluginsFolder, .commandLine] {
                #expect(rule.verdict(for: candidate(name, location)) == .load)
            }
        }
    }

    // MARK: the plugin manager's list

    @Test func storeListsWithASwitchWhatItCouldLoad() {
        var switches = PluginSwitches()
        switches.set(false, for: "off")
        let rule = PluginChannelRule(channel: .appStore, switches: switches)
        #expect(rule.hasSwitch(candidate("On.isixplugin", .insidePackage, identifier: "on")))
        #expect(rule.hasSwitch(candidate("Off.isixplugin", .insidePackage, identifier: "off")))
        #expect(!rule.hasSwitch(candidate("Nameless.isixplugin", .insidePackage, identifier: nil)))
        #expect(!rule.hasSwitch(candidate("Old.horosplugin", .insidePackage)))
        #expect(!rule.hasSwitch(candidate("User.isixplugin", .pluginsFolder)))
        #expect(!rule.hasSwitch(candidate("Notes.txt", .insidePackage)))
        #expect(!PluginChannelRule(channel: .direct).hasSwitch(candidate("On.isixplugin", .insidePackage, identifier: "on")))
    }

    // MARK: switches

    @Test func everyPluginIsOnUntilTurnedOff() {
        var switches = PluginSwitches(stored: nil)
        #expect(switches.isOn("org.example.finder"))
        #expect(switches.stored.isEmpty)

        switches.set(false, for: "org.example.finder")
        switches.set(false, for: "org.example.backup")
        #expect(!switches.isOn("org.example.finder"))
        #expect(switches.isOn("org.example.chat"))
        #expect(switches.stored == ["org.example.backup", "org.example.finder"])

        // What is stored reads back, and a plugin turned on again leaves it.
        var read = PluginSwitches(stored: switches.stored)
        #expect(read == switches)
        read.set(true, for: "org.example.finder")
        read.set(true, for: "org.example.never-off")
        #expect(read.stored == ["org.example.backup"])
        // Identifiers are compared as they are written.
        #expect(read.isOn("ORG.EXAMPLE.BACKUP"))
    }

    // MARK: the PlugIns folder

    @Test func theFolderIsReadFromItsFilesAndNoDeeper() throws {
        let folder = try PlugInsFolder()
        defer { folder.remove() }
        try folder.add("Finder.isixplugin", info: ["CFBundleIdentifier": " org.example.finder ", "CFBundleName": "Syntax Finder",
                                                   "CFBundleShortVersionString": "1.2", "CFBundleVersion": "34",
                                                   "CFBundleGetInfoString": "Finds studies by transfer syntax."])
        try folder.add("backup.isixplugin", info: ["CFBundleIdentifier": "org.example.backup", "CFBundleVersion": "7", "CFBundleGetInfoString": "  "])
        try folder.add("Old.horosplugin", info: ["CFBundleIdentifier": "org.example.old"])
        try folder.add("Bare.isixplugin", info: nil)
        try folder.add("Nested/Deep.isixplugin", info: ["CFBundleIdentifier": "org.example.deep"])
        try folder.add("Helper.xpc", info: ["CFBundleIdentifier": "org.example.helper"])

        let listed = EmbeddedPlugins.list(inPlugInsFolder: folder.url)
        #expect(listed.map(\.url.lastPathComponent) == ["backup.isixplugin", "Bare.isixplugin", "Old.horosplugin", "Finder.isixplugin"])
        #expect(listed.map(\.name) == ["backup", "Bare", "Old", "Syntax Finder"])
        #expect(listed.map(\.identifier) == ["org.example.backup", nil, "org.example.old", "org.example.finder"])
        #expect(listed.map(\.version) == ["7", "", "", "1.2"])
        #expect(listed.map(\.summary) == [nil, nil, nil, "Finds studies by transfer syntax."])
        #expect(listed.allSatisfy { $0.candidate.location == .insidePackage })

        // What the store package loads of that folder, and what it lists.
        let rule = PluginChannelRule(channel: .appStore, switches: PluginSwitches(stored: ["org.example.backup"]))
        #expect(rule.loaded(among: listed.map(\.candidate)).map(\.url.lastPathComponent) == ["Bare.isixplugin", "Finder.isixplugin"])
        #expect(listed.filter { rule.hasSwitch($0.candidate) }.map(\.name) == ["backup", "Syntax Finder"])
    }

    /// The name and the line the plugin manager shows are read in the plugin's
    /// localization that the application's languages choose, from its
    /// InfoPlist.strings; a key the translation lacks, a language the plugin
    /// does not have and a plugin with no localization read the Info.plist.
    @Test func nameAndSummaryAreReadInThePluginsLocalizationForTheApplicationsLanguages() throws {
        let folder = try PlugInsFolder()
        defer { folder.remove() }
        try folder.add("Backup.isixplugin", info: ["CFBundleIdentifier": "org.example.backup", "CFBundleName": "Backup",
                                                   "CFBundleDevelopmentRegion": "en", "CFBundleGetInfoString": "Sends studies.",
                                                   "CFBundleExecutable": "Backup", "NSPrincipalClass": "Backup.Plugin"])
        // Strings files as Xcode copies them (UTF-16 text) and as they are written by hand (UTF-8 text).
        try folder.localize("Backup.isixplugin", "en", ["CFBundleGetInfoString": "Sends the studies to a node."], as: .utf16)
        try folder.localize("Backup.isixplugin", "pt-BR", ["CFBundleName": "Cópia", "CFBundleGetInfoString": "Envia os \"estudos\" a um nó."])
        // An executable that is not one: listing must not load it.
        let executable = folder.url.appendingPathComponent("Backup.isixplugin/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: executable, withIntermediateDirectories: true)
        try Data("not a binary".utf8).write(to: executable.appendingPathComponent("Backup"))
        try folder.add("Plain.isixplugin", info: ["CFBundleIdentifier": "org.example.plain", "CFBundleName": "Plain",
                                                  "CFBundleGetInfoString": "Not translated."])
        // The translation lacks the summary, in the binary format.
        try folder.add("Partial.isixplugin", info: ["CFBundleIdentifier": "org.example.partial", "CFBundleName": "Partial",
                                                    "CFBundleGetInfoString": "Partly translated."])
        try folder.localize("Partial.isixplugin", "pt-BR", ["CFBundleName": "Parcial"], as: nil)
        // Translated to Portuguese alone, with no development region declared: English is the Info.plist's.
        try folder.add("Lone.isixplugin", info: ["CFBundleIdentifier": "org.example.lone", "CFBundleName": "Lone",
                                                 "CFBundleGetInfoString": "Only in Portuguese."])
        try folder.localize("Lone.isixplugin", "pt-BR", ["CFBundleGetInfoString": "Só em português."])

        func shown(_ languages: [String]) -> [String: [String?]] {
            Dictionary(uniqueKeysWithValues: EmbeddedPlugins.list(inPlugInsFolder: folder.url, languages: languages).map {
                ($0.url.deletingPathExtension().lastPathComponent, [$0.name, $0.summary])
            })
        }
        let portuguese: [String: [String?]] = ["Backup": ["Cópia", "Envia os \"estudos\" a um nó."], "Plain": ["Plain", "Not translated."],
                                               "Partial": ["Parcial", "Partly translated."], "Lone": ["Lone", "Só em português."]]
        let english: [String: [String?]] = ["Backup": ["Backup", "Sends the studies to a node."], "Plain": ["Plain", "Not translated."],
                                            "Partial": ["Partial", "Partly translated."], "Lone": ["Lone", "Only in Portuguese."]]
        #expect(shown(["pt-BR"]) == portuguese)
        // Foundation's matching: Portuguese of another region, and a second preference.
        #expect(shown(["pt"]) == portuguese)
        #expect(shown(["ja", "pt-BR"]) == portuguese)
        #expect(shown(["en"]) == english)
        #expect(shown(["en-GB"]) == english)
        // A language no plugin has: the development region, which is the Info.plist's.
        #expect(shown(["fr"]) == english)
        #expect(shown([]) == english)
        // The listing reads files: the bundle's code is not loaded.
        #expect(Bundle(url: folder.url.appendingPathComponent("Backup.isixplugin"))?.isLoaded == false)
        // Identifiers and versions do not depend on the language; the order follows the names shown.
        let listed = EmbeddedPlugins.list(inPlugInsFolder: folder.url, languages: ["pt-BR"])
        #expect(listed.map(\.name) == ["Cópia", "Lone", "Parcial", "Plain"])
        #expect(listed.map(\.identifier) == ["org.example.backup", "org.example.lone", "org.example.partial", "org.example.plain"])
        // By default, the localizations the application's own strings are shown in.
        #expect(EmbeddedPlugins.list(inPlugInsFolder: folder.url)
                == EmbeddedPlugins.list(inPlugInsFolder: folder.url, languages: Bundle.main.preferredLocalizations))
    }

    @Test func noFolderHasNoPlugins() throws {
        #expect(EmbeddedPlugins.list(inPlugInsFolder: nil).isEmpty)
        let folder = try PlugInsFolder()
        defer { folder.remove() }
        #expect(EmbeddedPlugins.list(inPlugInsFolder: folder.url).isEmpty)
        #expect(EmbeddedPlugins.list(inPlugInsFolder: folder.url.appendingPathComponent("Missing")).isEmpty)
    }

    @Test func aBundleIsInsideThePackageOnlyAsAnEntryOfItsFolder() throws {
        let folder = try PlugInsFolder()
        defer { folder.remove() }
        try folder.add("Finder.isixplugin", info: ["CFBundleIdentifier": "org.example.finder"])
        try folder.add("Nested/Deep.isixplugin", info: ["CFBundleIdentifier": "org.example.deep"])
        let outside = try PlugInsFolder()
        defer { outside.remove() }
        try outside.add("User.isixplugin", info: ["CFBundleIdentifier": "org.example.user"])

        let inside = folder.url.appendingPathComponent("Finder.isixplugin")
        #expect(EmbeddedPlugins.location(of: inside, plugInsFolder: folder.url) == .insidePackage)
        #expect(EmbeddedPlugins.location(of: folder.url.appendingPathComponent("Nested/Deep.isixplugin"), plugInsFolder: folder.url) == .pluginsFolder)
        #expect(EmbeddedPlugins.location(of: outside.url.appendingPathComponent("User.isixplugin"), plugInsFolder: folder.url) == .pluginsFolder)
        #expect(EmbeddedPlugins.location(of: folder.url.appendingPathComponent("Nested/../Finder.isixplugin"), plugInsFolder: folder.url) == .insidePackage)
        #expect(EmbeddedPlugins.location(of: folder.url.appendingPathComponent("../" + outside.url.lastPathComponent + "/User.isixplugin"),
                                         plugInsFolder: folder.url) == .pluginsFolder)
        // An application without a PlugIns folder has nothing inside.
        #expect(EmbeddedPlugins.location(of: inside, plugInsFolder: nil) == .pluginsFolder)

        // A link in the folder to a bundle elsewhere is elsewhere, and the
        // store package does not load it.
        let link = folder.url.appendingPathComponent("Linked.isixplugin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside.url.appendingPathComponent("User.isixplugin"))
        #expect(EmbeddedPlugins.location(of: link, plugInsFolder: folder.url) == .pluginsFolder)
        let linked = try #require(EmbeddedPlugins.list(inPlugInsFolder: folder.url).first { $0.url.lastPathComponent == "Linked.isixplugin" })
        #expect(linked.identifier == "org.example.user")
        #expect(PluginChannelRule(channel: .appStore).verdict(for: linked.candidate) == .outsidePackage)

        // The folder reached through a link is the same folder.
        let alias = folder.url.deletingLastPathComponent().appendingPathComponent("Alias-" + UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder.url)
        defer { try? FileManager.default.removeItem(at: alias) }
        #expect(EmbeddedPlugins.location(of: alias.appendingPathComponent("Finder.isixplugin"), plugInsFolder: folder.url) == .insidePackage)

        let candidate = EmbeddedPlugins.candidate(forBundleAt: inside, plugInsFolder: folder.url)
        #expect(candidate == PluginChannelRule.Candidate(url: inside, location: .insidePackage, identifier: "org.example.finder"))
        #expect(EmbeddedPlugins.candidate(forBundleAt: folder.url.appendingPathComponent("Missing.isixplugin"), plugInsFolder: folder.url).identifier == nil)
    }
}

/// What the store package does with the note of a plugin the previous run
/// ended in.
@Suite struct EmbeddedPluginRecoveryTests {
    /// A package with two plugins that declare their identifiers, one that
    /// declares none, and a plugin of the former API.
    private func package() throws -> (folder: PlugInsFolder, embedded: [EmbeddedPlugin]) {
        let folder = try PlugInsFolder()
        try folder.add("Finder.isixplugin", info: ["CFBundleIdentifier": "org.example.finder", "CFBundleName": "Syntax Finder"])
        try folder.add("Backup.isixplugin", info: ["CFBundleIdentifier": "org.example.backup", "CFBundleName": "Backup"])
        try folder.add("Bare.isixplugin", info: nil)
        try folder.add("Old.horosplugin", info: ["CFBundleIdentifier": "org.example.old"])
        return (folder, EmbeddedPlugins.list(inPlugInsFolder: folder.url))
    }

    private func note(_ folder: PlugInsFolder, _ name: String, _ phase: PluginCrashMarker.Phase = .loading) -> PluginCrashMarker {
        PluginCrashMarker(pluginPath: folder.url.appendingPathComponent(name).path, phase: phase)
    }

    @Test func thePluginThatStoppedTheLaunchIsSwitchedOffAndNamed() throws {
        let (folder, embedded) = try package()
        defer { folder.remove() }
        let rule = PluginChannelRule(channel: .appStore)
        let recovery = EmbeddedPluginRecovery(note: note(folder, "Finder.isixplugin"), embedded: embedded, rule: rule)
        #expect(recovery.stopped?.name == "Syntax Finder")
        #expect(recovery.switches.stored == ["org.example.finder"])
        // The launch loads with those switches: the plugin is not opened, the other is.
        let next = PluginChannelRule(channel: .appStore, switches: recovery.switches)
        #expect(next.loaded(among: embedded.map(\.candidate)).map(\.url.lastPathComponent) == ["Backup.isixplugin", "Bare.isixplugin"])
        // It keeps its switch in the plugin manager, where the user turns it on again.
        #expect(recovery.stopped.map { next.hasSwitch($0.candidate) } == true)
        var again = recovery.switches
        again.set(true, for: "org.example.finder")
        #expect(again.stored.isEmpty)
    }

    @Test func theNoteAsItIsWrittenAndReadSwitchesThePluginOff() throws {
        let (folder, embedded) = try package()
        defer { folder.remove() }
        // The loader writes the path alone for a plugin that is loading.
        let written = note(folder, "Backup.isixplugin").contents
        let recovery = EmbeddedPluginRecovery(note: PluginCrashMarker(contents: written), embedded: embedded,
                                              rule: PluginChannelRule(channel: .appStore))
        #expect(recovery.stopped?.identifier == "org.example.backup")
    }

    @Test func theSwitchesAlreadyOffStayOff() throws {
        let (folder, embedded) = try package()
        defer { folder.remove() }
        let rule = PluginChannelRule(channel: .appStore, switches: PluginSwitches(stored: ["org.example.backup"]))
        let recovery = EmbeddedPluginRecovery(note: note(folder, "Finder.isixplugin"), embedded: embedded, rule: rule)
        #expect(recovery.stopped?.identifier == "org.example.finder")
        #expect(recovery.switches.stored == ["org.example.backup", "org.example.finder"])
    }

    @Test func noNoteChangesNothing() throws {
        let (folder, embedded) = try package()
        defer { folder.remove() }
        let rule = PluginChannelRule(channel: .appStore, switches: PluginSwitches(stored: ["org.example.backup"]))
        let recovery = EmbeddedPluginRecovery(note: nil, embedded: embedded, rule: rule)
        #expect(recovery.stopped == nil)
        #expect(recovery.switches == rule.switches)
    }

    @Test func aPluginThatWasRunningACommandStaysOn() throws {
        let (folder, embedded) = try package()
        defer { folder.remove() }
        let rule = PluginChannelRule(channel: .appStore)
        let recovery = EmbeddedPluginRecovery(note: note(folder, "Finder.isixplugin", .running), embedded: embedded, rule: rule)
        #expect(recovery.stopped == nil)
        #expect(recovery.switches.stored.isEmpty)
    }

    @Test func aNoteThatNamesNoPluginTheRuleLoadsChangesNothing() throws {
        let (folder, embedded) = try package()
        defer { folder.remove() }
        let outside = try PlugInsFolder()
        defer { outside.remove() }
        try outside.add("Finder.isixplugin", info: ["CFBundleIdentifier": "org.example.finder"])
        let rule = PluginChannelRule(channel: .appStore, switches: PluginSwitches(stored: ["org.example.backup"]))
        let notes = [
            // An unreadable note reads as an empty path.
            PluginCrashMarker(contents: ""),
            // A bundle of the same name in a folder of the user.
            note(outside, "Finder.isixplugin"),
            // One that is not there any more.
            note(folder, "Gone.isixplugin"),
            // One already switched off: it was not this launch that loaded it.
            note(folder, "Backup.isixplugin"),
            // One without the identifier a switch is kept by, and one of the former API.
            note(folder, "Bare.isixplugin"),
            note(folder, "Old.horosplugin"),
        ]
        for note in notes {
            let recovery = EmbeddedPluginRecovery(note: note, embedded: embedded, rule: rule)
            #expect(recovery.stopped == nil, "\(note.pluginPath)")
            #expect(recovery.switches == rule.switches, "\(note.pluginPath)")
        }
    }

    @Test func thePackageReachedThroughALinkIsTheSamePackage() throws {
        let (folder, embedded) = try package()
        defer { folder.remove() }
        let alias = folder.url.deletingLastPathComponent().appendingPathComponent("Alias-" + UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder.url)
        defer { try? FileManager.default.removeItem(at: alias) }
        let noted = PluginCrashMarker(pluginPath: alias.appendingPathComponent("Finder.isixplugin").path, phase: .loading)
        let recovery = EmbeddedPluginRecovery(note: noted, embedded: embedded, rule: PluginChannelRule(channel: .appStore))
        #expect(recovery.stopped?.identifier == "org.example.finder")
    }

    @Test func theDirectChannelSwitchesNothingOff() throws {
        let (folder, embedded) = try package()
        defer { folder.remove() }
        let recovery = EmbeddedPluginRecovery(note: note(folder, "Finder.isixplugin"), embedded: embedded,
                                              rule: PluginChannelRule(channel: .direct))
        #expect(recovery.stopped == nil)
        #expect(recovery.switches.stored.isEmpty)
    }
}

/// A PlugIns folder with bundles that hold an Info.plist and nothing else.
private struct PlugInsFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("IsiXPluginChannelRuleTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    func add(_ path: String, info: [String: Any]?) throws {
        let contents = url.appendingPathComponent(path).appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        guard let info else { return }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
    }

    /// Writes `strings` as the bundle's `<language>.lproj/InfoPlist.strings`:
    /// strings-file text in `encoding`, or a binary property list for nil.
    func localize(_ path: String, _ language: String, _ strings: [String: String], as encoding: String.Encoding? = .utf8) throws {
        let folder = url.appendingPathComponent(path).appendingPathComponent("Contents/Resources/\(language).lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("InfoPlist.strings")
        guard let encoding else {
            try PropertyListSerialization.data(fromPropertyList: strings, format: .binary, options: 0).write(to: file)
            return
        }
        func quoted(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let text = "/* Written by the test. */\n" + strings.sorted { $0.key < $1.key }.map { "\(quoted($0.key)) = \(quoted($0.value));\n" }.joined()
        guard let data = text.data(using: encoding) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        try data.write(to: file)
    }
}
