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

/// Which of the plugin bundles found the application loads, by the channel the
/// application was distributed through.
///
/// The package of the store channel is sealed and sandboxed: it loads the
/// version 1 plugins that came inside it, signed with it, and nothing else.
/// A bundle in a plugins folder of the user or of the computer, one named on
/// the command line and a plugin of the former API are refused there, wherever
/// they are, and nothing is installed, removed or updated. Each plugin inside
/// the package has a switch, on until the user turns it off (`PluginSwitches`).
///
/// The direct channel is not narrowed by this rule: it loads the three formats
/// from its plugins folders, the application and the command line, as its
/// discovery finds them, and has no switches; a plugin is turned off there by
/// moving it to the disabled folder.
public struct PluginChannelRule: Sendable, Equatable {
    public enum Channel: Sendable, Equatable {
        /// The package the user installs by hand.
        case direct
        /// The package of the store, sandboxed.
        case appStore
    }

    /// Where a bundle offered for loading was found.
    public enum Location: Sendable, Equatable {
        /// An entry of the PlugIns folder of the application's own package,
        /// itself in that folder: not a link that leads out of it.
        case insidePackage
        /// A plugins folder of the user or of the computer, or anywhere else
        /// on the disk.
        case pluginsFolder
        /// Named on the command line.
        case commandLine
    }

    /// A bundle offered for loading.
    public struct Candidate: Sendable, Equatable {
        public var url: URL
        public var location: Location
        /// The bundle identifier its Info.plist declares, which its switch is
        /// kept by; nil when none could be read.
        public var identifier: String?

        public init(url: URL, location: Location, identifier: String?) {
            self.url = url
            self.location = location
            self.identifier = identifier
        }
    }

    public enum Verdict: Sendable, Equatable {
        /// Handed to the loader of its format, which still inspects it.
        case load
        /// Not a plugin bundle, by its extension.
        case notAPlugin
        /// The store channel: not inside the application's package.
        case outsidePackage
        /// The store channel: a plugin of the former API.
        case formerAPI
        /// The store channel: the user turned it off.
        case switchedOff
    }

    public var channel: Channel
    public var switches: PluginSwitches

    public init(channel: Channel, switches: PluginSwitches = PluginSwitches()) {
        self.channel = channel
        self.switches = switches
    }

    public func verdict(for candidate: Candidate) -> Verdict {
        let kind = PluginAdmission.kind(of: candidate.url.path)
        guard kind != .other else { return .notAPlugin }
        switch channel {
        case .direct:
            return .load
        case .appStore:
            guard candidate.location == .insidePackage else { return .outsidePackage }
            guard kind == .version1 else { return .formerAPI }
            if let identifier = candidate.identifier, !switches.isOn(identifier) { return .switchedOff }
            return .load
        }
    }

    /// The candidates loaded, in the order given.
    public func loaded(among candidates: [Candidate]) -> [Candidate] {
        candidates.filter { verdict(for: $0) == .load }
    }

    /// Whether the plugin manager of the channel lists the bundle with a
    /// switch: in the store channel, a version 1 plugin inside the package
    /// that declares the identifier its switch is kept by, on or off. The
    /// direct channel lists its folders and has no switches.
    public func hasSwitch(_ candidate: Candidate) -> Bool {
        guard channel == .appStore, candidate.identifier != nil else { return false }
        switch verdict(for: candidate) {
        case .load, .switchedOff: return true
        case .notAPlugin, .outsidePackage, .formerAPI: return false
        }
    }
}

/// The switches of the plugins inside the application's package, by bundle
/// identifier. What is kept is the plugins turned off, so that a plugin is on
/// until the user says otherwise, one a later version brings included. The
/// loader reads them as the application opens: a change is for the next launch.
public struct PluginSwitches: Sendable, Equatable {
    public private(set) var switchedOff: Set<String>

    public init(switchedOff: Set<String> = []) {
        self.switchedOff = switchedOff
    }

    /// From the stored list; a missing one has every plugin on.
    public init(stored: [String]?) {
        switchedOff = Set(stored ?? [])
    }

    /// The list to store, in a stable order.
    public var stored: [String] { switchedOff.sorted() }

    public func isOn(_ identifier: String) -> Bool {
        !switchedOff.contains(identifier)
    }

    public mutating func set(_ on: Bool, for identifier: String) {
        if on {
            switchedOff.remove(identifier)
        } else {
            switchedOff.insert(identifier)
        }
    }
}

/// A plugin bundle of the PlugIns folder of the application's package, as its
/// Info.plist and the InfoPlist.strings of its localization describe it.
/// Nothing of the bundle is loaded or run to read it.
public struct EmbeddedPlugin: Sendable, Equatable {
    public var candidate: PluginChannelRule.Candidate
    /// CFBundleName as the plugin's localization gives it, else as its
    /// Info.plist does, or the bundle's file name without its extension.
    public var name: String
    /// CFBundleShortVersionString, or CFBundleVersion, or nothing.
    public var version: String
    /// CFBundleGetInfoString, the line the system shows for a bundle, as the
    /// plugin's localization gives it, else as its Info.plist does, when the
    /// plugin declares one.
    public var summary: String?

    public var url: URL { candidate.url }
    public var identifier: String? { candidate.identifier }
}

public enum EmbeddedPlugins {
    /// Where the bundle at `url` is, for the rule: inside the package only
    /// when it is itself an entry of `plugInsFolder`, with every link resolved.
    /// A link in that folder to a bundle elsewhere is elsewhere.
    public static func location(of url: URL, plugInsFolder: URL?) -> PluginChannelRule.Location {
        guard let plugInsFolder else { return .pluginsFolder }
        let parent = url.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path
        let folder = plugInsFolder.resolvingSymlinksInPath().standardizedFileURL.path
        return parent == folder ? .insidePackage : .pluginsFolder
    }

    /// The bundle at `url` as the rule takes it: where it is, and the
    /// identifier its Info.plist declares.
    public static func candidate(forBundleAt url: URL, plugInsFolder: URL?) -> PluginChannelRule.Candidate {
        PluginChannelRule.Candidate(url: url, location: location(of: url, plugInsFolder: plugInsFolder),
                                    identifier: text("CFBundleIdentifier", in: info(ofBundleAt: url)))
    }

    /// The plugin bundles that are entries of `plugInsFolder`, of any of the
    /// three formats, by name: the folder itself is read, and no folder inside
    /// it. No folder, or one that cannot be read, has none.
    ///
    /// Each name and summary is read in the plugin's localization that
    /// `languages` choose (`localizedInfo(ofBundleAt:info:languages:fileManager:)`),
    /// a key that localization does not translate as the Info.plist gives it.
    /// By default `languages` are the localizations the application's own
    /// strings are shown in, so a plugin speaks the application's language
    /// when it has it, and its Info.plist's otherwise.
    public static func list(inPlugInsFolder plugInsFolder: URL?, languages: [String] = Bundle.main.preferredLocalizations,
                            fileManager: FileManager = .default) -> [EmbeddedPlugin] {
        guard let plugInsFolder, let names = try? fileManager.contentsOfDirectory(atPath: plugInsFolder.path) else { return [] }
        return names.filter(PluginAdmission.isPluginBundle).map { name in
            let url = plugInsFolder.appendingPathComponent(name, isDirectory: true)
            let info = info(ofBundleAt: url)
            let localized = localizedInfo(ofBundleAt: url, info: info, languages: languages, fileManager: fileManager)
            return EmbeddedPlugin(candidate: PluginChannelRule.Candidate(url: url, location: location(of: url, plugInsFolder: plugInsFolder),
                                                                         identifier: text("CFBundleIdentifier", in: info)),
                                  name: text("CFBundleName", in: localized) ?? text("CFBundleName", in: info)
                                      ?? (name as NSString).deletingPathExtension,
                                  version: text("CFBundleShortVersionString", in: info) ?? text("CFBundleVersion", in: info) ?? "",
                                  summary: text("CFBundleGetInfoString", in: localized) ?? text("CFBundleGetInfoString", in: info))
        }.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.url.lastPathComponent < $1.url.lastPathComponent : order == .orderedAscending
        }
    }

    private static func info(ofBundleAt url: URL) -> [String: Any] {
        propertyList(at: url.appendingPathComponent("Contents/Info.plist"))
    }

    /// The InfoPlist.strings of the bundle's localization that `languages`
    /// choose, as Foundation chooses among the bundle's `<language>.lproj`
    /// folders and the development region its Info.plist (`info`) declares,
    /// English when it declares none. Empty when the localization chosen has
    /// no InfoPlist.strings: the development region's text is the Info.plist's
    /// own, and a plugin translated to one language alone is not shown in it
    /// to an application in another. Only the files are read; nothing of the
    /// bundle is loaded.
    static func localizedInfo(ofBundleAt url: URL, info: [String: Any], languages: [String],
                              fileManager: FileManager = .default) -> [String: Any] {
        let resources = url.appendingPathComponent("Contents/Resources", isDirectory: true)
        let localizations = ((try? fileManager.contentsOfDirectory(atPath: resources.path)) ?? [])
            .filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(".lproj".count)) }.filter { $0 != "Base" }
        guard !localizations.isEmpty else { return [:] }
        let development = text("CFBundleDevelopmentRegion", in: info) ?? "en"
        let candidates = localizations.contains(development) ? localizations : localizations + [development]
        guard let chosen = Bundle.preferredLocalizations(from: candidates, forPreferences: languages).first,
              localizations.contains(chosen) else { return [:] }
        return propertyList(at: resources.appendingPathComponent("\(chosen).lproj/InfoPlist.strings"))
    }

    /// The dictionary of the property list or strings file at `url`, in any of
    /// their formats; empty for none, or for one that cannot be read.
    private static func propertyList(at url: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return ((try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]) ?? [:]
    }

    /// The text under `key`, trimmed; nil for none, an empty one, or a value
    /// that is not text.
    private static func text(_ key: String, in info: [String: Any]) -> String? {
        guard let value = (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

/// What a launch of the store package does with the note the previous run left
/// behind (`PluginCrashMarker`): the note means that run ended, without being
/// asked to, while the code of the plugin it names was on the stack.
///
/// A plugin inside the package that was being loaded may stop every launch at
/// the same point, and the package is sealed: nothing can be moved out of it,
/// and there is no session without plugins to offer. So the launch that finds
/// the note switches that plugin off, with the switch the user keeps, and says
/// which one it was; the user switches it on again in the plugin manager. The
/// application removes the note as it reads it, so this is done and said once.
///
/// A plugin that had loaded and was running a command did not stop the launch,
/// and stays on, as in the direct channel. A note that names anything else
/// than a plugin the rule would load now (a bundle outside the package, one
/// already switched off, one without the identifier its switch is kept by)
/// changes nothing. The direct channel has its own recovery, which moves the
/// plugin to the disabled folder: this one does nothing there.
public struct EmbeddedPluginRecovery: Sendable, Equatable {
    /// The plugin this launch switches off and names to the user, or nil.
    public let stopped: EmbeddedPlugin?
    /// The switches to load with and to store: those given, with the plugin
    /// that stopped the previous launch off.
    public let switches: PluginSwitches

    /// `note` is what the previous run left, nil for none; `embedded` the
    /// plugins of the package's PlugIns folder; `rule` the rule of the
    /// channel with the switches as they are stored.
    public init(note: PluginCrashMarker?, embedded: [EmbeddedPlugin], rule: PluginChannelRule) {
        var switches = rule.switches
        var stopped: EmbeddedPlugin?
        if let note, note.phase == .loading, !note.pluginPath.isEmpty {
            let noted = Self.resolved(URL(fileURLWithPath: note.pluginPath))
            stopped = embedded.first {
                rule.hasSwitch($0.candidate) && rule.verdict(for: $0.candidate) == .load && Self.resolved($0.url) == noted
            }
        }
        if let identifier = stopped?.identifier { switches.set(false, for: identifier) }
        self.stopped = stopped
        self.switches = switches
    }

    /// The path a bundle is compared by: the loader notes the path with its
    /// links resolved, and the package may be reached through one.
    private static func resolved(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
