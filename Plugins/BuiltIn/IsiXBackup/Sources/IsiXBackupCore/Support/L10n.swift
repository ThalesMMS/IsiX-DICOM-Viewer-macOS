import Foundation
import Synchronization

/// The plugin's user-facing strings.
///
/// The strings live in `Localizable.strings` of the plugin's own bundle
/// (`Sources/IsiXBackupPlugin/Resources/<language>.lproj`). The plugin calls
/// `configure(bundle:)` with `IsiXPluginContext.bundle` when it activates; until
/// then, and in unit tests, the bundle that holds this code is used. A key with
/// no translation is returned as it is.
public enum L10n {
    private static let configuredBundle = Mutex<Bundle?>(nil)

    /// Uses `bundle` for every string from now on.
    public static func configure(bundle: Bundle) {
        configuredBundle.withLock { $0 = bundle }
    }

    /// The bundle the strings are read from.
    public static var bundle: Bundle {
        configuredBundle.withLock { $0 } ?? Bundle(for: BundleToken.self)
    }

    /// The string for `key`.
    public static func string(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: nil)
    }

    /// The string for `key`, a format whose `%@`/`%d` placeholders take `arguments`.
    public static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), locale: Locale.current, arguments: arguments)
    }
}

private final class BundleToken {}
