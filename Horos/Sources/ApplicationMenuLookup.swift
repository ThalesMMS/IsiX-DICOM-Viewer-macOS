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

/// Resolves application menus independently of translated titles, item order
/// and grouping: a submenu is found at any depth, so it can move into a group
/// without its callers changing.
@objc(HorosApplicationMenuLookup)
public final class ApplicationMenuLookup: NSObject {
    @objc(submenuInMenu:identifier:)
    public static func submenu(in menu: NSMenu?, identifier: String) -> NSMenu? {
        guard let menu else { return nil }
        if let found = menu.items.first(where: { $0.identifier?.rawValue == identifier })?.submenu {
            return found
        }
        for case let submenu? in menu.items.map(\.submenu) {
            if let found = self.submenu(in: submenu, identifier: identifier) { return found }
        }
        return nil
    }

    /// Interface Builder cannot store a section header, so a menu marks one as
    /// a disabled item under this identifier prefix: it carries the translated
    /// title, and becomes a real header once the menu is loaded.
    static let sectionHeaderIdentifierPrefix = "org.horos.menu.section-header."

    @objc(installSectionHeadersInMenu:)
    public static func installSectionHeaders(in menu: NSMenu?) {
        guard let menu else { return }
        for (index, item) in menu.items.enumerated() {
            if let identifier = item.identifier, identifier.rawValue.hasPrefix(sectionHeaderIdentifierPrefix) {
                guard !item.isSectionHeader else { continue }
                let header = NSMenuItem.sectionHeader(title: item.title)
                header.identifier = identifier
                menu.removeItem(at: index)
                menu.insertItem(header, at: index)
            } else if let submenu = item.submenu {
                installSectionHeaders(in: submenu)
            }
        }
    }
}

/// The menu survives closing the database, so its actions have a target
/// independent of the current browser and of the current study.
@MainActor
final class TaskHelpMenu: NSObject {
    static let shared = TaskHelpMenu()
    static let identifier = NSUserInterfaceItemIdentifier("org.isix.menu.help")

    enum Article: String, CaseIterable {
        case startup = "if-the-application-closes-while-it-opens"
        case plugins = "plugins"
        case package = "download-and-requirements"

        var title: String {
            switch self {
            case .startup: return NSLocalizedString("Start in protected mode", comment: "Help topic")
            case .plugins: return NSLocalizedString("Check a plugin that did not load", comment: "Help topic")
            case .package: return NSLocalizedString("Choose a download for this Mac", comment: "Help topic")
            }
        }

        var instructions: String {
            switch self {
            case .startup:
                return NSLocalizedString("Hold Shift and Option while opening IsiX until the window appears. Plugins and network services stay off. Quit and reopen normally to leave protected mode.", comment: "Offline help")
            case .plugins:
                return NSLocalizedString("Open Plugins > Plugins Manager and select the plugin to see why it could not load. Check that its architecture matches the running app.", comment: "Offline help")
            case .package:
                return NSLocalizedString("Open About This Mac in the Apple menu. For an Apple chip, choose Apple Silicon. For an Intel processor, choose Intel Macs. Both require macOS 15 or later.", comment: "Offline help")
            }
        }

        var url: URL {
            URL(string: "https://github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS#" + rawValue)!
        }
    }

    func install(in mainMenu: NSMenu) -> NSMenu {
        if let menu = mainMenu.items.first(where: { $0.identifier == Self.identifier })?.submenu {
            return menu
        }
        let title = NSLocalizedString("Help", comment: "")
        let item = mainMenu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        item.identifier = Self.identifier
        let menu = NSMenu(title: title)
        item.submenu = menu
        for article in Article.allCases {
            let topic = menu.addItem(withTitle: article.title, action: #selector(showArticle(_:)), keyEquivalent: "")
            topic.target = self
            topic.representedObject = article.rawValue
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Professional support", comment: ""), action: NSSelectorFromString("openHorosSupport:"), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Community support", comment: ""), action: NSSelectorFromString("openCommunityPage:"), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Report a bug", comment: ""), action: NSSelectorFromString("openBugReportPage:"), keyEquivalent: "")
        return menu
    }

    @objc private func showArticle(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let article = Article(rawValue: key) else { return }
        let alert = NSAlert()
        alert.messageText = article.title
        alert.informativeText = article.instructions
        alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Read online in English", comment: "Public help article"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        if !NSWorkspace.shared.open(article.url) {
            let fallback = NSAlert()
            fallback.messageText = NSLocalizedString("Could not open the online article.", comment: "Help")
            fallback.informativeText = article.instructions + "\n\n" + article.url.absoluteString
            fallback.runModal()
        }
    }
}
