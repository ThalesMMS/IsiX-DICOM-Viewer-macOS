"""Compiles the application's QuicktimeExport.swift, whole, into a small probe.

What it uses of the rest of the application (the preferences, the progress
window, the alerts, the publication of the file) is replaced by the stand-ins
below; AppKit, AVFoundation and the nib are the real ones. writeMovie and
what it asks the frames of, private in the class, are opened to the probe. Used by the tests of the movies' files
and of the save panel's accessory view."""
from pathlib import Path
import plistlib
import subprocess

root = Path(__file__).resolve().parents[1]

STANDINS = r'''
import AppKit
import AVFoundation

struct PreferenceKey<Value> { let name: String; let registered: Value }
protocol PreferenceStore: AnyObject {
    subscript<Value>(_ key: PreferenceKey<Value>) -> Value { get }
    func set<Value>(_ value: Value, for key: PreferenceKey<Value>)
}
final class Preferences: PreferenceStore {
    var values: [String: Any] = [:]
    subscript<Value>(_ key: PreferenceKey<Value>) -> Value { values[key.name].map { $0 as! Value } ?? key.registered }
    func set<Value>(_ value: Value, for key: PreferenceKey<Value>) { values[key.name] = value }
}
enum ApplicationPreferences {
    static let quicktimeExportRateValue = PreferenceKey<Int>(name: "rate", registered: 10)
    static let selectedMenuAVFoundationExport = PreferenceKey<String?>(name: "codec", registered: "jpeg")
}
final class PreferencesSource {
    static let process = PreferencesSource()
    let preferences: any PreferenceStore = Preferences()
}

@MainActor final class Wait {
    let indicator = NSProgressIndicator()
    init(string: String) {}
    func showWindow(_ sender: Any?) {}
    func setCancel(_ cancels: Bool) {}
    func progress() -> NSProgressIndicator { indicator }
    func increment(by step: Double) {}
    func aborted() -> Bool { false }
    func close() {}
}
@MainActor enum HorosAlertPanel {
    static func run(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) { print("alert: " + message) }
}
enum MovieExportPhase { case encoder, write, finalization, openingResult }
enum MovieExportDiagnostics {
    static func logLine(phase: MovieExportPhase, errorDescription: String?, stackSymbols: [String]?) -> String { "\(phase): \(errorDescription ?? "")" }
}
enum HorosObjCException {
    static func throwing<Value>(_ wrap: (NSException) -> Error, _ body: () throws -> Value) throws -> Value { try body() }
}
func _N2LogExceptionImpl(_ e: NSException, _ stack: Bool, _ from: String) {}
func N2LogStackTraceMessage(_ message: String) {}
enum ExportPublication {
    static func writeFile(at url: URL, write: (URL) throws -> Bool) throws -> Bool {
        try? FileManager.default.removeItem(at: url)
        return try write(url)
    }
}
final class Database { func tempDirPath() -> String? { ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory() } }
final class BrowserGraph { let database: Database? = Database() }
enum OSIWindowController { static func browserWindowGraph(serving object: Any?) -> BrowserGraph? { BrowserGraph() } }
@MainActor enum WindowNibCatalog { static func read(_ objects: [Any], ofNibNamed name: String, owner: AnyObject) {} }
'''


def source(path, revision=None):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode('utf-8', 'replace')
    return (root / path).read_bytes().decode('utf-8', 'replace')


def declaration(text, name):
    """The type `name` of a module, from its first line to its closing brace."""
    start = text.index(name)
    return text[start:text.index('\n}\n', start) + 3]


def build(folder, main, revision=None, language=None):
    """The probe's executable, in an application of its own that has the nib of
    `language`. `main` declares its @main type."""
    export = source('Horos/Sources/QuicktimeExport.swift', revision)
    export = '\n'.join(line for line in export.split('\n') if not line.startswith('import IsiX'))
    for name in ('func writeMovie(', 'var object: Any?', 'var selector: Selector?', 'var numberOfFrames: Int'):
        export = export.replace('private ' + name, name)
    rules = source('Modules/IsiXDatabase/Sources/ExportRules.swift', revision)
    types = [declaration(rules, name) for name in ('public struct MovieTiming', 'public enum MovieContainer') if name in rules]
    contents = Path(folder) / 'Probe.app/Contents'
    for name in ('MacOS', 'Resources'):
        (contents / name).mkdir(parents=True)
    (contents / 'Info.plist').write_bytes(plistlib.dumps({
        'CFBundleIdentifier': 'local.isix.movie-probe', 'CFBundleExecutable': 'Probe', 'CFBundlePackageType': 'APPL'}))
    files = {'QuicktimeExport.swift': export, 'Standins.swift': STANDINS + '\n'.join(types), 'Main.swift': main}
    for name, text in files.items():
        (Path(folder) / name).write_text(text, encoding='utf-8')
    if language:
        xib = Path(folder) / 'QuicktimeExport.xib'
        xib.write_text(source(f'Horos/Resources/{language}.lproj/QuicktimeExport.xib', revision), encoding='utf-8')
        subprocess.run(['xcrun', 'ibtool', '--compile', str(contents / 'Resources/QuicktimeExport.nib'), str(xib)],
                       check=True, stdout=subprocess.DEVNULL)
    probe = contents / 'MacOS/Probe'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-parse-as-library',
                    *[str(Path(folder) / name) for name in files], '-o', str(probe)], check=True, timeout=600)
    return probe
