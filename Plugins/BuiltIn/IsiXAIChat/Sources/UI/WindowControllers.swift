import AppKit
import SwiftUI

/// The chat window. One per plugin instance; closing it keeps the conversation.
@MainActor
final class ChatWindowController: NSWindowController, NSWindowDelegate {
    let model: ChatViewModel
    private var settingsController: SettingsWindowController?

    init(model: ChatViewModel) {
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_040, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = ProductName.current
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 640, height: 420)
        let hosting = NSHostingController(rootView: ChatView(model: model))
        // Otherwise the hosting controller shrinks the window to the view's minimum size.
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(NSSize(width: 1_040, height: 680))
        window.center()
        window.setFrameAutosaveName("IsiXAIChatWindow")
        super.init(window: window)
        window.delegate = self
        model.openSettings = { [weak self] in self?.showSettings() }
        model.requestConsent = { [weak self] request, reply in self?.askConsent(request, reply: reply) }
    }

    /// The consent question before the first message to an endpoint, as a sheet on the chat window.
    private func askConsent(_ request: EndpointConsent.Request, reply: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = request.title
        alert.informativeText = request.message
        alert.addButton(withTitle: L10n.string("Allow and Send"))
        alert.addButton(withTitle: L10n.string("Don’t Send"))
        if let window, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window) { response in reply(response == .alertFirstButtonReturn) }
        } else {
            reply(alert.runModal() == .alertFirstButtonReturn)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showSettings() {
        let controller = SettingsWindowController(parent: window) { [weak self] in
            self?.settingsController = nil
        }
        settingsController = controller
        controller.present()
    }
}

/// Endpoint settings, as a sheet on the chat window or as a window of its own.
@MainActor
final class SettingsWindowController: NSWindowController {
    private weak var parentWindow: NSWindow?
    private let onClose: () -> Void

    init(parent: NSWindow?, onClose: @escaping () -> Void = {}) {
        self.parentWindow = parent
        self.onClose = onClose
        let model = SettingsModel()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 460),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = L10n.format("%@ Settings", ProductName.current)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingController(rootView: SettingsView(model: model))
        hosting.sizingOptions = [.preferredContentSize]
        window.contentViewController = hosting
        super.init(window: window)
        model.onClose = { [weak self] in self?.close() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func present() {
        guard let window else { return }
        if let parentWindow, parentWindow.isVisible {
            parentWindow.beginSheet(window) { [weak self] _ in self?.onClose() }
        } else {
            window.center()
            showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    override func close() {
        if let window, let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            super.close()
            onClose()
        }
    }
}
