import AppKit
import IsiXPluginKit

/// The plugin's entry point: the class that adopts `IsiXPlugin`.
///
/// `Config/Info.plist` names it under `NSPrincipalClass` as
/// `$(PRODUCT_MODULE_NAME).$(ISIX_PLUGIN_ENTRY_CLASS)`, which builds to
/// `IsiXBackup.IsiXBackupPlugin`. IsiX creates one instance with `init()`,
/// calls `activate(with:)` once and `deactivate()` once before it quits, all on
/// the main actor.
///
/// The commands go in the plugins menu of the database window: open the backup
/// window, back up every study of the local database, or back up the studies
/// selected in the database window.
public final class IsiXBackupPlugin: IsiXPlugin {
    /// Command identifiers: IsiX tells commands apart by them, never by their titles.
    enum Command {
        static let window = "backup-window"
        static let backUpAll = "backup-all"
        static let backUpSelection = "backup-selection"
    }

    private var controller: BackupController?

    public init() {}

    public func activate(with context: IsiXPluginContext) throws {
        L10n.configure(bundle: context.bundle)
        let controller = BackupController(context: context)
        self.controller = controller

        try context.register(IsiXCommand(id: Command.window, title: L10n.string("command.window"),
                                         placement: .database)) { [weak self] _ in
            self?.controller?.showWindow()
        }
        try context.register(IsiXCommand(id: Command.backUpAll, title: L10n.string("command.backUpAll"),
                                         placement: .database)) { [weak self] _ in
            try self?.controller?.startFromMenu(scope: .allStudies)
        }
        try context.register(IsiXCommand(id: Command.backUpSelection, title: L10n.string("command.backUpSelection"),
                                         placement: .database)) { [weak self] _ in
            try self?.controller?.startFromMenu(scope: .selectedStudies)
        }
    }

    public func deactivate() {
        controller?.shutdown()
        controller = nil
    }
}
