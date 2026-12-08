import AppKit
import IsiXPluginKit

/// Entry point of the `.isixplugin` (plugin API version 1), named in Info.plist as
/// `IsiXTransferSyntaxFinder.TSFIsiXPlugin`. One command in the database window's plugin menu
/// opens the finder. Nothing is read at activation: the database is read only when a search starts.
public final class TSFIsiXPlugin: IsiXPlugin {
    private var context: IsiXPluginContext?
    private var finder: FinderWindowController?

    public init() {}

    public func activate(with context: IsiXPluginContext) throws {
        self.context = context
        try context.register(IsiXCommand(id: "finder", title: "Transfer Syntax Finder", placement: .database)) { [weak self] _ in
            try self?.showFinder()
        }
        #if DEBUG
        TSFSelfTest.scheduleIfRequested(plugin: self)
        #endif
    }

    public func deactivate() {
        finder?.close()
        finder = nil
        context = nil
    }

    func contextDatabase() throws -> IsiXDatabase {
        guard let context else { throw FinderError.message(L10n.string("error.notActive")) }
        return try context.database()
    }

    func host() throws -> FinderHost {
        .isix(database: try contextDatabase())
    }

    @discardableResult
    func showFinder() throws -> FinderWindowController {
        if finder == nil { finder = FinderWindowController(host: try host()) }
        finder?.showWindow(nil)
        finder?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return finder!
    }
}
