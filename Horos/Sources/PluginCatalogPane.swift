//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

#if !MACAPPSTORE
import AppKit
import IsiXPluginCatalog
import IsiXPluginLoading
import IsiXPreferences

@MainActor final class PluginCatalogPane: NSObject {
    private let list = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var entries = [PluginCatalog.Entry]()
    private var unavailable = Set<String>()
    private var busy = false
    private weak var owner: PluginManagerController?

    private static func locations() -> [(entry: URL, bundle: URL)] {
        (PluginManager.pluginsList() ?? []).compactMap { row in
            guard let plugin = row as? [String: Any], let path = plugin["path"] as? String,
                  let entry = plugin["entryPath"] as? String else { return nil }
            return (URL(fileURLWithPath: entry), URL(fileURLWithPath: path))
        }
    }

    static func installed() -> [String: String] {
        PluginCatalog.installedVersions(in: locations().map(\.bundle))
    }

    static func state(_ entry: PluginCatalog.Entry, installed: [String: String]) -> PluginCatalog.Entry.Status {
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return entry.status(appVersion: version, architecture: architecture, installed: installed)
    }

    static func checkUpdates() {
        Task {
            do {
                let catalog = try await CatalogTransport().load()
                let versions = installed()
                let updates = catalog.entries.filter { state($0, installed: versions) == .update }
                guard !updates.isEmpty else { return }
                onMainRunLoop {
                    let alert = NSAlert()
                    alert.messageText = NSLocalizedString("Plugin Updates Available", comment: "")
                    alert.informativeText = updates.map { $0.name + " " + $0.version }.joined(separator: "\n")
                    alert.addButton(withTitle: NSLocalizedString("Available Plugins", comment: ""))
                    alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
                    if alert.runModal() == .alertFirstButtonReturn,
                       let controller = BrowserDatabaseSource.process.processGraph.currentBrowser?.pluginManagerController {
                        controller.showWindow(nil)
                        controller.tabView?.selectTabViewItem(withIdentifier: "catalog")
                    }
                }
            } catch { NSLog("Plugin catalog unavailable: %@", error.localizedDescription) }
        }
    }

    func attach(to controller: PluginManagerController, item: NSTabViewItem) {
        guard let view = item.view else { return }
        owner = controller
        item.label = NSLocalizedString("Available Plugins", comment: "")
        let refresh = NSButton(title: NSLocalizedString("Refresh", comment: ""), target: self, action: #selector(reload))
        let toggle = NSButton(checkboxWithTitle: NSLocalizedString("Check for installed plugin updates", comment: ""),
                              target: self, action: #selector(changeUpdates(_:)))
        toggle.state = PreferencesSource.process.preferences[ApplicationPreferences.checkForUpdatesPlugins] ? .on : .off
        let controls = NSStackView(views: [refresh, toggle])
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 14
        list.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = list
        for child in [controls as NSView, scroll, status] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            controls.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            status.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 6),
            status.leadingAnchor.constraint(equalTo: controls.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            scroll.leadingAnchor.constraint(equalTo: status.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: status.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            list.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            list.topAnchor.constraint(equalTo: clip.topAnchor),
            list.widthAnchor.constraint(equalTo: clip.widthAnchor)
        ])
    }

    @objc private func changeUpdates(_ sender: NSButton) {
        PreferencesSource.process.preferences.set(sender.state == .on, for: ApplicationPreferences.checkForUpdatesPlugins)
    }

    @objc func reload() {
        guard !busy else { return }
        busy = true
        status.stringValue = NSLocalizedString("Loading…", comment: "")
        Task {
            defer { busy = false; populate() }
            entries = []
            do {
                let catalog = try await CatalogTransport().load()
                entries = catalog.entries
                unavailable.removeAll()
                status.stringValue = entries.isEmpty ? NSLocalizedString("No plugins available", comment: "") : ""
            } catch { status.stringValue = NSLocalizedString("Plugin catalog unavailable", comment: "") }
        }
    }

    private func populate() {
        for row in list.arrangedSubviews { list.removeArrangedSubview(row); row.removeFromSuperview() }
        let current = Self.installed()
        for (index, entry) in entries.enumerated() {
            let state = Self.state(entry, installed: current)
            let text: String
            switch state {
            case .available: text = NSLocalizedString("Install", comment: "")
            case .installed: text = NSLocalizedString("Installed", comment: "")
            case .update: text = NSLocalizedString("Update", comment: "")
            case .requiresVersion: text = "IsiX ≥ " + entry.minimumIsiXVersion
            case .requiresArchitecture: text = entry.architectures.joined(separator: ", ")
            }
            let failed = unavailable.contains(entry.identifier)
            let button = NSButton(title: failed ? NSLocalizedString("Unavailable", comment: "") : text,
                                  target: self, action: #selector(install(_:)))
            button.tag = index
            button.isEnabled = !busy && !failed && (state == .update || state == .available)
            let name = NSTextField(labelWithString: entry.name + " " + entry.version + " · " + entry.author + " · " + entry.license)
            name.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            name.lineBreakMode = .byTruncatingTail
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let header = NSStackView(views: [name, NSView(), button])
            let summary = NSTextField(wrappingLabelWithString: entry.description(for: Bundle.main.preferredLocalizations.first ?? "en"))
            let link = NSTextField(labelWithString: "")
            link.isSelectable = true
            link.allowsEditingTextAttributes = true
            link.attributedStringValue = NSAttributedString(string: entry.source.url.absoluteString + " @ " + entry.source.revision,
                                                           attributes: [.link: entry.source.url, .foregroundColor: NSColor.linkColor])
            link.lineBreakMode = .byTruncatingMiddle
            let row = NSStackView(views: [header, summary, link])
            row.orientation = .vertical
            row.alignment = .leading
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -24).isActive = true
            for view in row.arrangedSubviews { view.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true }
        }
    }

    /// What became of a plugin just installed: "Installed" when it loaded, or
    /// the state and the reason the plugins list has for it.
    private static func outcome(ofLoadingPluginAt path: String) -> String {
        let outcome = PluginManagerCAPILoadOutcome((path as NSString).resolvingAlias(), true)
        let state = outcome["loadState"] as? String ?? ""
        guard state != NSLocalizedString("Loaded", comment: "") else { return NSLocalizedString("Installed", comment: "") }
        return [state, outcome["loadReason"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @objc private func install(_ button: NSButton) {
        guard !busy, entries.indices.contains(button.tag) else { return }
        let entry = entries[button.tag]
        let state = Self.state(entry, installed: Self.installed())
        guard state == .available || state == .update else { populate(); return }
        busy = true
        populate()
        status.stringValue = NSLocalizedString("Installing...", comment: "")
        Task {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer {
                try? FileManager.default.removeItem(at: directory)
                busy = false
                populate()
            }
            do {
                let existing = try entry.installedEntry(in: Self.locations())
                let bundle = try await CatalogTransport().stage(entry, in: directory)
                // Recheck after the download. Another operation may have moved or removed the entry.
                guard try entry.installedEntry(in: Self.locations()) == existing,
                      Self.state(entry, installed: Self.installed()) == state else { throw CocoaError(.fileWriteFileExists) }
                let target: URL
                if let existing {
                    target = existing
                } else {
                    guard state == .available,
                          let folder = PluginManager.userActivePluginsDirectoryPath() else { throw CocoaError(.fileNoSuchFile) }
                    let root = URL(fileURLWithPath: folder, isDirectory: true)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    target = root.appendingPathComponent(entry.bundle)
                    guard !FileManager.default.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
                }
                try PluginManager.replaceInstalledPlugin(at: target, with: bundle)
                if existing == nil { PluginManager.loadPlugin(atPath: target.path) }
                owner?.refreshPluginList()
                status.stringValue = existing != nil
                    ? NSLocalizedString("Restart IsiX DICOM Viewer to apply the changes to the plugins.", comment: "")
                    : Self.outcome(ofLoadingPluginAt: target.path)
            } catch PluginCatalog.Failure.duplicates {
                status.stringValue = NSLocalizedString("Multiple installations of this plugin exist. Resolve the duplicates in Plugins Manager before updating. No installation was changed.", comment: "")
            } catch let failure as PluginFolderChange.Failure {
                // The password was not given, or a move failed: the package is
                // good, and the update can be asked for again.
                status.stringValue = failure.localizedDescription
            } catch {
                unavailable.insert(entry.identifier)
                status.stringValue = (error as? PluginCatalog.Failure) == .hash
                    ? NSLocalizedString("Downloaded file does not match the catalog.", comment: "")
                    : NSLocalizedString("Unavailable", comment: "") + " · " + error.localizedDescription
            }
        }
    }
}
#endif
