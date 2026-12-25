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
import PreferencePanes

/// Preference pane that assigns persistent shortcuts to plugins and reconstructions.
// Main actor: a preferences pane, which the preferences window creates, shows
// and hides on the main thread. Its NSPreferencePane overrides, nonisolated in
// the SDK, run their bodies on the main actor through assumeMainActor.
@MainActor
@objc(HorosMenuShortcutPref)
public final class MenuShortcutPref: NSPreferencePane, NSTableViewDataSource, NSTableViewDelegate {
    private var commands: [[String: Any]] = []
    private var assignments: [String: [String: Any]] = [:]
    private var captureTable: ShortcutCaptureTable!
    private var status: NSTextField!

    public override init(bundle: Bundle) {
        super.init(bundle: bundle)
        assumeMainActor(self) { $0.finishInitOnMainActor() }
    }

    private func finishInitOnMainActor() {
        let view = buildView()
        perform(NSSelectorFromString("setMainView:"), with: view)
        reloadCommands()
    }

    public override func mainViewDidLoad() {
        assumeMainActor(self) { $0.mainViewDidLoadOnMainActor() }
    }

    private func mainViewDidLoadOnMainActor() {
        reloadCommands()
        captureTable.reloadData()
    }

    public override func willUnselect() {
        assumeMainActor(self) { $0.willUnselectOnMainActor() }
    }

    private func willUnselectOnMainActor() {
        persistAndApply()
        mainView.window?.makeFirstResponder(nil)
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        commands.count
    }

    public func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row >= 0, row < commands.count else { return nil }
        let command = commands[row]
        switch tableColumn?.identifier.rawValue {
        case "group":
            return groupLabel(command["group"] as? String)
        case "command":
            return commandTitle(command)
        case "shortcut":
            return MenuShortcutCatalog.displayString(forBinding: assignments[commandID(command)])
        default:
            return nil
        }
    }

    private func captureKey(_ event: NSEvent) {
        guard captureTable.selectedRow >= 0, captureTable.selectedRow < commands.count else { return }
        let identifier = commandID(commands[captureTable.selectedRow])
        if event.keyCode == 53 { return }
        if event.keyCode == 51 || event.keyCode == 117 {
            propose(nil, forCommand: identifier)
            return
        }
        guard let key = MenuShortcutRules.typedKey(event.charactersIgnoringModifiers) else { return }
        let binding = MenuShortcutCatalog.menuBinding(
            keyEquivalent: key,
            modifierFlags: event.modifierFlags.rawValue
        )
        propose(binding, forCommand: identifier)
    }

    @objc private func clearSelected(_ sender: Any?) {
        guard captureTable.selectedRow >= 0, captureTable.selectedRow < commands.count else { return }
        propose(nil, forCommand: commandID(commands[captureTable.selectedRow]))
    }

    private func propose(_ assignment: [String: Any]?, forCommand identifier: String) {
        let result = MenuShortcutCatalog.proposing(
            assignment: assignment,
            forCommand: identifier,
            currentAssignments: assignments,
            // Asked now: a plugin may have added a command since the list was made.
            existingCommands: MenuShortcutCatalog.existingCommandIDs(listed: IsiXPluginHost.shared.assignableCommands(), in: NSApp.mainMenu),
            occupiedMenuShortcuts: occupiedMenuShortcuts(),
            viewerHotKeys: PreferencesSource.process.preferences[ViewerPreferences.hotKeys]?.mapValues(\.object) ?? [:]
        )
        if result["accepted"] as? Bool == true {
            assignments = result["assignments"] as? [String: [String: Any]] ?? assignments
            persistAndApply()
            status.stringValue = ""
            captureTable.reloadData()
            return
        }
        let clash = result["conflict"] as? [String: Any] ?? [:]
        status.stringValue = conflictMessage(clash)
    }

    private func persistAndApply() {
        MenuShortcutCatalog.save(assignments, to: PreferencesSource.process.preferences)
        if let menu = NSApp.mainMenu {
            MenuShortcutCatalog.apply(assignments, to: menu)
        }
    }

    private func reloadCommands() {
        assignments = MenuShortcutCatalog.assignments(from: PreferencesSource.process.preferences)
        commands = IsiXPluginHost.shared.assignableCommands()
    }

    private func occupiedMenuShortcuts() -> [[String: Any]] {
        guard let menu = NSApp.mainMenu else { return [] }
        return MenuShortcutCatalog.occupiedShortcuts(in: menu)
    }

    private func commandID(_ command: [String: Any]) -> String {
        command["id"] as? String ?? ""
    }

    private func commandTitle(_ command: [String: Any]) -> String {
        let title = command["title"] as? String ?? ""
        if let plugin = command["plugin"] as? String, !plugin.isEmpty, plugin != title {
            return "\(plugin) — \(title)"
        }
        return title
    }

    private func groupLabel(_ group: String?) -> String {
        switch group {
        case "plugin": return NSLocalizedString("Plugin", comment: "Shortcut command group")
        case "viewer": return NSLocalizedString("2D Viewer", comment: "")
        default: return NSLocalizedString("Reconstruction", comment: "Shortcut command group")
        }
    }

    private func conflictMessage(_ clash: [String: Any]) -> String {
        // A command of the list is named as its row names it; anything else as the conflict does.
        let listed = (clash["commandID"] as? String).flatMap { id in commands.first { commandID($0) == id } }.map { commandTitle($0) }
        let title = listed ?? clash["title"] as? String ?? clash["key"] as? String ?? ""
        switch clash["kind"] as? String {
        case "menu":
            return String(format: NSLocalizedString("Conflicts with existing command: %@", comment: "Shortcut conflict"), title)
        case "assignment":
            return String(format: NSLocalizedString("Conflicts with assigned command: %@", comment: "Shortcut conflict"), title)
        case "hotkey":
            return String(format: NSLocalizedString("Conflicts with viewer hot key: %@", comment: "Shortcut conflict"), title)
        default:
            return NSLocalizedString("Conflicts with an existing command.", comment: "Shortcut conflict")
        }
    }

    private func buildView() -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 420))

        let intro = NSTextField(labelWithString: NSLocalizedString("Assign shortcuts to reconstructions and plugins. Select a row and press a key; Command is added for a letter. Delete clears. A key already used by another command is refused.", comment: "Menu shortcut instructions"))
        intro.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        intro.lineBreakMode = .byWordWrapping
        intro.usesSingleLineMode = false
        intro.maximumNumberOfLines = 3
        intro.translatesAutoresizingMaskIntoConstraints = false

        captureTable = ShortcutCaptureTable(frame: .zero)
        captureTable.onKey = { [weak self] event in self?.captureKey(event) }
        captureTable.headerView = NSTableHeaderView()
        captureTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        captureTable.allowsEmptySelection = false
        captureTable.usesAlternatingRowBackgroundColors = true
        captureTable.dataSource = self
        captureTable.delegate = self
        // The table is made before it has a width, and spread what it then got over its columns alike: the names
        // of the commands, the longest texts ("3D-Oberflächendarstellung"), were cut in a third of the table. The
        // two other columns keep their widths, and the commands take the rest.
        addColumn(id: "group", heading: NSLocalizedString("Group", comment: "Shortcut table column"), width: 120, takesTheRest: false)
        addColumn(id: "command", heading: NSLocalizedString("Command", comment: "Shortcut table column"), width: 260, takesTheRest: true)
        addColumn(id: "shortcut", heading: NSLocalizedString("Shortcut", comment: "Shortcut table column"), width: 120, takesTheRest: false)

        let scroll = NSScrollView(frame: .zero)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.documentView = captureTable

        status = NSTextField(labelWithString: "")
        status.textColor = .systemRed
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.translatesAutoresizingMaskIntoConstraints = false

        let clear = NSButton(title: NSLocalizedString("Clear Shortcut", comment: "Shortcut removal button"), target: self, action: #selector(clearSelected(_:)))
        clear.bezelStyle = .rounded
        clear.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(intro)
        view.addSubview(scroll)
        view.addSubview(status)
        view.addSubview(clear)
        // The preferences window makes no loop of key views for the pane it shows: without one, nothing
        // comes after the table and Tab stays in it. The window adds its search field to this one.
        captureTable.nextKeyView = clear
        clear.nextKeyView = captureTable

        NSLayoutConstraint.activate([
            intro.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            intro.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            intro.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: intro.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: intro.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: intro.bottomAnchor, constant: 8),
            scroll.heightAnchor.constraint(equalToConstant: 300),
            status.leadingAnchor.constraint(equalTo: intro.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: clear.leadingAnchor, constant: -8),
            status.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            clear.trailingAnchor.constraint(equalTo: intro.trailingAnchor),
            clear.centerYAnchor.constraint(equalTo: status.centerYAnchor),
        ])
        return view
    }

    private func addColumn(id: String, heading: String, width: CGFloat, takesTheRest: Bool) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = heading
        column.width = width
        column.minWidth = width
        if !takesTheRest { column.maxWidth = width }
        column.resizingMask = takesTheRest ? .autoresizingMask : []
        captureTable.addTableColumn(column)
    }
}

private final class ShortcutCaptureTable: NSTableView {
    var onKey: ((NSEvent) -> Void)?

    /// The keys that move through the table and out of it stay the table's.
    /// Every other one is the panel's, letters too, which the table would
    /// take to select the row they begin.
    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .upArrow, .downArrow, .leftArrow, .rightArrow, .pageUp, .pageDown, .home, .end:
            super.keyDown(with: event)
        // The table itself would edit a cell with Tab, and does nothing with Shift-Tab.
        case .tab:
            window?.selectNextKeyView(nil)
        case .backTab:
            window?.selectPreviousKeyView(nil)
        default:
            onKey?(event)
        }
    }
}
