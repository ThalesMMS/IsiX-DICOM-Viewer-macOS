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
import IsiXPreferences

/// The choice of how a password protects a ZIP archive, with what it means:
/// AES-256, for whose archives the recipient needs a program that has it, or
/// the old cipher of the format, which every unzip opens and which public
/// tools open too. The sheets that take the password of an archive show it,
/// and all remember the same choice.
@MainActor final class ZIPEncryptionChoice: NSView {
    private let strong = NSButton(checkboxWithTitle: NSLocalizedString("Strong encryption (AES-256)", comment: "Password of a ZIP file"), target: nil, action: nil)
    private let note = NSTextField(wrappingLabelWithString: "")
    private let preferences: any PreferenceStore

    private static var strongNote: String {
        NSLocalizedString("To open the ZIP file, the recipient needs IsiX or an unzip application that supports AES-256.", comment: "Password of a ZIP file: strong encryption is on")
    }
    private static var casualNote: String {
        NSLocalizedString("Without it, the password protects only against casual reading: there are tools that open this type of ZIP file without the password.", comment: "Password of a ZIP file: strong encryption is off")
    }

    private static var plainNote: String {
        NSLocalizedString("Without a password, the ZIP file will not be encrypted. Anyone with the file can read the studies.", comment: "DICOM export with an empty ZIP password")
    }

    /// The export panel can also produce folders or a ZIP without a password.
    /// The other sheets always ask for protection.
    func updateForExport(zip: Bool, hasPassword: Bool) {
        strong.isEnabled = zip && hasPassword
        if strong.isEnabled {
            refresh()
        } else {
            strong.state = .off
            note.stringValue = zip ? Self.plainNote : ""
            strong.setAccessibilityHelp(note.stringValue)
        }
    }

    /// As high as the longest explanation needs in `width`.
    init(width: CGFloat, preferences: any PreferenceStore = PreferencesSource.process.preferences) {
        self.preferences = preferences
        super.init(frame: .zero)
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        let inner = width - 40
        let height = [Self.strongNote, Self.casualNote, Self.plainNote].map { text in
            note.stringValue = text
            return ceil(note.sizeThatFits(NSSize(width: inner - 20, height: .greatestFiniteMagnitude)).height)
        }.max() ?? 0
        setFrameSize(NSSize(width: width, height: height + 38))
        strong.frame = NSRect(x: 20, y: height + 12, width: inner, height: 20)
        strong.target = self
        strong.action = #selector(choose)
        note.frame = NSRect(x: 40, y: 8, width: inner - 20, height: height)
        addSubview(strong)
        addSubview(note)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    /// Shows the choice as it was last made, in this sheet or in another.
    func refresh() {
        strong.state = preferences[ApplicationPreferences.strongZIPEncryption] ? .on : .off
        note.stringValue = strong.state == .on ? Self.strongNote : Self.casualNote
        strong.setAccessibilityHelp(note.stringValue)
    }

    @objc private func choose() {
        preferences.set(strong.state == .on, for: ApplicationPreferences.strongZIPEncryption)
        refresh()
    }

    /// Puts the choice above what `sheet`, a window of fixed layout that asks
    /// for a password, has from its nib; once, and up to date each time.
    static func show(in sheet: NSWindow) {
        guard let contents = sheet.contentView else { return }
        if let choice = contents.subviews.lazy.compactMap({ $0 as? ZIPEncryptionChoice }).first {
            choice.refresh()
            return
        }
        let size = contents.frame.size
        let choice = ZIPEncryptionChoice(width: size.width)
        let whole = NSView()
        sheet.contentView = whole
        sheet.setContentSize(NSSize(width: size.width, height: size.height + choice.frame.height))
        contents.translatesAutoresizingMaskIntoConstraints = true
        contents.frame = NSRect(origin: .zero, size: size)
        choice.setFrameOrigin(NSPoint(x: 0, y: size.height))
        whole.addSubview(contents)
        whole.addSubview(choice)
        // The password is what the sheet is for.
        sheet.initialFirstResponder = contents.subviews.first { ($0 as? NSTextField)?.isEditable == true }
    }
}
