import Foundation

/// The plugin's user-facing strings.
///
/// They live in `Localizable.strings` of the plugin's own bundle
/// (`Sources/Finder/Resources/<language>.lproj`): English by default, and every
/// language the plugin is translated to. The bundle is the one that holds this
/// code, so the strings are found in each build, whatever loads the plugin, and
/// the system picks the language the application runs in when the plugin has it.
/// A key with no string is returned as it is.
public enum L10n {
    /// The bundle the strings are read from.
    public static let bundle = Bundle(for: BundleToken.self)

    /// The string for `key`.
    public static func string(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: nil)
    }

    /// The string for `key`, a format whose `%@`, `%ld` and `%d` placeholders take `arguments`.
    public static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), locale: Locale.current, arguments: arguments)
    }
}

private final class BundleToken {}
