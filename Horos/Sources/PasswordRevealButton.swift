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

/// The eye beside a password field of a nib, for a password typed once that
/// opens a file later, or that is told to others: a click shows the text, to
/// check it, and another hides it again. It is hidden also whenever the field
/// leaves the screen or comes to it, as the views and sheets of the nibs are
/// used again.
///
/// A secure field cannot show its text. While it is shown, a plain field with
/// the same bindings takes its place; the nib keeps the secure one alone.
@objc(IsiXPasswordRevealButton)
final class PasswordRevealButton: NSButton {
    @IBOutlet weak var field: NSSecureTextField?
    private var plain: NSTextField?
    private var visibility: NSKeyValueObservation?

    /// Whether the text of the password can be read.
    var isRevealing: Bool { plain?.isHidden == false }

    private static let enabledBindings: [NSBindingName] = [.enabled, NSBindingName("enabled2"), NSBindingName("enabled3")]
    private static let allBindings: [NSBindingName] = [.value] + enabledBindings

    nonisolated override func awakeFromNib() {
        super.awakeFromNib()
        // AppKit loads nibs on the main thread.
        MainActor.assumeIsolated {
            target = self
            action = #selector(toggle(_:))
            if let field { Self.copyBindings(Self.enabledBindings, from: field, to: self) }
            showState()
        }
    }

    @objc private func toggle(_ sender: Any?) {
        if isRevealing { conceal() } else { reveal() }
    }

    private func reveal() {
        guard let field, let parent = field.superview else { return }
        let plain = self.plain ?? Self.plainField(like: field)
        self.plain = plain
        if plain.superview !== parent { parent.addSubview(plain, positioned: .above, relativeTo: field) }
        swap(field, for: plain) {
            // Only while it is shown: a binding made here retains the model, which may own the window.
            Self.copyBindings(Self.allBindings, from: field, to: plain)
        }
    }

    func conceal() {
        guard isRevealing, let field, let plain else { return }
        swap(plain, for: field) {
            for name in Self.allBindings.reversed() where plain.infoForBinding(name) != nil { plain.unbind(name) }
        }
        plain.stringValue = ""
    }

    /// Shows `other` with the text of `shown`, which goes on being edited there.
    private func swap(_ shown: NSTextField, for other: NSTextField, _ rebind: () -> Void) {
        let isEdited = shown.currentEditor() != nil
        // Ends the editing, by which what was typed reaches the model.
        if isEdited { window?.makeFirstResponder(nil) }
        let text = shown.stringValue
        rebind()
        other.frame = shown.frame
        other.stringValue = text
        other.isHidden = false
        shown.isHidden = true
        if isEdited, window?.makeFirstResponder(other) == true {
            other.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        }
        showState()
    }

    private func showState() {
        let action = isRevealing ? NSLocalizedString("Hide Password", comment: "Button beside a password field")
            : NSLocalizedString("Show Password", comment: "Button beside a password field")
        image = NSImage(systemSymbolName: isRevealing ? "eye" : "eye.slash", accessibilityDescription: action)
        toolTip = action
        setAccessibilityLabel(action)
    }

    // MARK: - Leaving the screen

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        conceal()
        // Closed, ordered out or presented, not covered by another window. Told
        // within the call that does it: a sheet that comes back at once, for a
        // password that is too short, is not seen as gone by what the system
        // tells later, and tells nothing of a window it did not draw.
        visibility = newWindow?.observe(\.isVisible) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.conceal() }
        }
    }

    // MARK: - The plain field

    private static func plainField(like field: NSSecureTextField) -> NSTextField {
        let plain = NSTextField(frame: field.frame)
        plain.isHidden = true
        plain.controlSize = field.controlSize
        plain.font = field.font
        plain.alignment = field.alignment
        plain.autoresizingMask = field.autoresizingMask
        plain.isContinuous = field.isContinuous
        plain.isAutomaticTextCompletionEnabled = false
        plain.cell?.isScrollable = true
        plain.cell?.lineBreakMode = .byClipping
        plain.nextKeyView = field.nextKeyView
        return plain
    }

    private static func copyBindings(_ names: [NSBindingName], from field: NSView, to view: NSView) {
        for name in names {
            guard let binding = field.infoForBinding(name), let object = binding[.observedObject],
                  let keyPath = binding[.observedKeyPath] as? String else { continue }
            let options = (binding[.options] as? [NSBindingOption: Any])?.filter { !($0.value is NSNull) }
            view.bind(name, to: object, withKeyPath: keyPath, options: options)
        }
    }
}
