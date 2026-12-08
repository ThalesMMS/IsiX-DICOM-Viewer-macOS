import AppKit
import IsiXPluginKit

/// Entry point of the `.isixplugin` (plugin API version 1). Info.plist names it, qualified by its
/// module, as `IsiXAIChat.IsiXAIChatPlugin`. IsiX creates it once, calls `activate(with:)` once on
/// the main actor and `deactivate()` before it quits.
///
/// Two commands go in the database window's plugin menu: the chat and its settings. The chat
/// works on a mirror of the local database (`MirrorStudyDatabase`) that `IsiXDatabaseSource`
/// fills through IsiXPluginKit before each message, and that sends album changes back.
public final class IsiXAIChatPlugin: IsiXPlugin {
    enum Command {
        static let chat = "chat"
        static let settings = "settings"
    }

    /// The product name, which is not translated.
    static let chatTitle = "IsiX AI Chat"
    static var settingsTitle: String { L10n.format("%@ Settings…", chatTitle) }

    private var context: IsiXPluginContext?
    private var database: MirrorStudyDatabase?
    private var viewerActions: IsiXViewerActions?
    private var chatController: ChatWindowController?
    private var settingsController: SettingsWindowController?

    public init() {}

    public func activate(with context: IsiXPluginContext) throws {
        self.context = context
        ProductName.current = Self.chatTitle
        // Settings in a defaults file of the plugin's own, apart from the application's preferences.
        if let store = UserDefaults(suiteName: context.info.identifier) {
            AIChatSettings.store = store
        }
        try context.register(IsiXCommand(id: Command.chat, title: Self.chatTitle, placement: .database)) { [weak self] _ in
            try self?.showChat()
        }
        try context.register(IsiXCommand(id: Command.settings, title: Self.settingsTitle, placement: .database)) { [weak self] _ in
            self?.showSettings()
        }
        NSLog("IsiXAIChat %@: loaded", context.info.version)
        #if DEBUG
        IsiXSelfTest.scheduleIfRequested(plugin: self)
        #endif
    }

    public func deactivate() {
        chatController?.model.stop()
        chatController?.close()
        settingsController?.close()
        chatController = nil
        settingsController = nil
        database = nil
        context = nil
    }

    /// IsiX's local database, through the kit.
    func hostDatabase() throws -> IsiXDatabase {
        guard let context else { throw ToolError(localized: "The plugin is not active.") }
        return try context.database()
    }

    /// The mirror of the local database, made on first use: reading the database needs `database.read`.
    func mirror() throws -> (MirrorStudyDatabase, IsiXViewerActions) {
        if let database, let viewerActions { return (database, viewerActions) }
        let host = try hostDatabase()
        let mirror = try MirrorStudyDatabase(source: IsiXDatabaseSource(database: host))
        mirror.exceptionTrap = { block in
            IXACExceptionTrap.catchException(block).map { ($0.name.rawValue, $0.reason ?? "no reason given") }
        }
        let actions = IsiXViewerActions(database: host)
        database = mirror
        viewerActions = actions
        return (mirror, actions)
    }

    @discardableResult
    func showChat() throws -> ChatWindowController {
        if let chatController {
            chatController.present()
            return chatController
        }
        _ = try mirror()
        let model = ChatViewModel(
            databaseProvider: { [weak self] in
                guard let self else { throw ToolError(localized: "The plugin is not active.") }
                let (database, _) = try self.mirror()
                return (database, database.name)
            },
            browserProvider: { [weak self] _ in self?.viewerActions })
        let controller = ChatWindowController(model: model)
        chatController = controller
        controller.present()
        return controller
    }

    private func showSettings() {
        if let chatController, chatController.window?.isVisible == true {
            chatController.showSettings()
            return
        }
        let controller = SettingsWindowController(parent: nil) { [weak self] in self?.settingsController = nil }
        settingsController = controller
        controller.present()
    }
}
