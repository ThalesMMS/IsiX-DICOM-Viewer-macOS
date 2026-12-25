#!/usr/bin/env python3
"""Run the catalog pane and its modal against disposable plugin folders.

Use the shipped view, catalog and scheduling code. The host substitutes its
plugin directories, download transport and final swap, without loading code.
"""
from pathlib import Path
import subprocess
import tempfile

from isix_modules import build_module, module_flags

ROOT = Path(__file__).resolve().parents[1]
DRIVER = r'''
import AppKit
import IsiXPluginCatalog
import IsiXPluginLoading
import IsiXPreferences

@MainActor final class PluginManagerController: NSWindowController {
    var tabView: NSTabView? { nil }
    func refreshPluginList() {}
}

@MainActor struct BrowserDatabaseSource {
    static let process = BrowserDatabaseSource()
    var processGraph: Self { self }
    var currentBrowser: Self? { nil }
    var pluginManagerController: PluginManagerController? { nil }
}

@MainActor enum PreferencesSource {
    static let process = PreferencesSourceFixture()
    struct PreferencesSourceFixture { var preferences: UserDefaults { .standard } }
}

@MainActor func writeBundle(_ url: URL, _ version: String) throws {
    let contents = url.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let info = ["CFBundleIdentifier": "org.example.fixture", "CFBundleShortVersionString": version]
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
}

@MainActor enum PluginManager {
    static let folders = ["User/Active", "User/Inactive", "System/Active", "System/Inactive"]
    static let root = URL(fileURLWithPath: CommandLine.arguments[1])
    static var swaps: [String] = []
    static var loads: [String] = []
    static var refusal: Error?
    static var outcome = ["loadState": "Loaded", "loadReason": "The bundle and its principal class loaded and registration completed in this session."]
    static func pluginsList() -> [Any]? {
        folders.flatMap { folder -> [[String: String]] in
            let url = root.appendingPathComponent(folder)
            return ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
                .map { ["path": $0.path, "entryPath": $0.path] }
        }
    }
    static func userActivePluginsDirectoryPath() -> String? { root.appendingPathComponent(folders[0]).path }
    static func replaceInstalledPlugin(at target: URL, with source: URL) throws {
        if let refusal { throw refusal }
        swaps.append(target.path)
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.copyItem(at: source, to: target)
    }
    static func loadPlugin(atPath path: String) { loads.append(path) }
}

// What the plugins list has for the plugin just installed.
extension NSString {
    @objc(stringByResolvingAlias) func resolvingAlias() -> String! { resolvingSymlinksInPath }
}
@MainActor func PluginManagerCAPILoadOutcome(_ path: String?, _ active: Bool) -> [AnyHashable: Any] {
    precondition(PluginManager.loads.last == path && active, "the state of another plugin is read")
    return PluginManager.outcome
}

@MainActor struct CatalogTransport {
    static var whileDownloading: (() throws -> Void)?
    func load() async throws -> PluginCatalog {
        try PluginCatalog(data: Data("""
        {"format":1,"plugins":[{"identifier":"org.example.fixture","name":"Test","author":"Fixture",
        "license":"MIT","summary":{"en":"Example"},"version":"2","minimumIsiXVersion":"0",
        "bundle":"Fixture.isixplugin","architectures":["arm64","x86_64"],
        "source":{"url":"https://example.org","revision":"0123456789012345678901234567890123456789"},
        "download":{"url":"https://example.org/releases/download/v1/plugin.zip","size":4,
        "sha256":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}}]}
        """.utf8))
    }
    func stage(_ entry: PluginCatalog.Entry, in directory: URL) async throws -> URL {
        let url = directory.appendingPathComponent(entry.bundle)
        try writeBundle(url, entry.version)
        try Self.whileDownloading?()
        return url
    }
}

@MainActor func waitUntil(_ check: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: 5)
    while !check(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    precondition(check(), "catalog action did not finish")
}

@MainActor func views(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { views($0) }
}

@MainActor func install(_ expected: String, thenOffers title: String? = nil) {
    let pane = PluginCatalogPane()
    let item = NSTabViewItem(identifier: "catalog")
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
    item.view = view
    let controller = PluginManagerController(window: nil)
    pane.attach(to: controller, item: item)
    func action() -> NSButton? {
        views(view).compactMap { $0 as? NSButton }.first { $0.action == NSSelectorFromString("install:") }
    }
    pane.reload()
    waitUntil { action()?.isEnabled == true }
    let button = action()!
    precondition(NSApp.sendAction(button.action!, to: button.target, from: button))
    waitUntil {
        views(view).compactMap { $0 as? NSTextField }.contains { $0.stringValue.hasPrefix(expected) }
    }
    if let title { waitUntil { action()?.title == title && action()?.isEnabled == true } }
}

_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)
let root = PluginManager.root
let copies = PluginManager.folders.map { root.appendingPathComponent($0 + "/Renamed.isixplugin") }
try writeBundle(copies[0], "1")
var served = false
let timer = Timer(timeInterval: 0.02, repeats: true) { timer in
    guard MainActor.assumeIsolated({ NSApp.modalWindow != nil }) else { return }
    timer.invalidate()
    DispatchQueue.main.async {
        served = NSApp.modalWindow != nil
        NSApp.abortModal()
    }
}
RunLoop.main.add(timer, forMode: .modalPanel)
PluginCatalogPane.checkUpdates()
waitUntil { served && NSApp.modalWindow == nil }
print("PASS: main queue served with the startup alert open")
for copy in copies {
    try writeBundle(copy, "1")
    PluginManager.swaps = []
    install("Restart IsiX")
    precondition(PluginManager.swaps == [copy.path] && PluginManager.loads.isEmpty,
                 "expected \(copy.path), swapped \(PluginManager.swaps), loaded \(PluginManager.loads)")
    precondition(PluginCatalog.identity(at: copy)?.version == "2")
    try FileManager.default.removeItem(at: copy)
}
// The password for the folder of all users was not given: nothing is wrong with the package, and the update stays on offer.
PluginManager.swaps = []
try writeBundle(copies[2], "1")
PluginManager.refusal = PluginFolderChange.Failure.authorizationRefused
install("The plugin is installed for all users", thenOffers: "Update")
PluginManager.refusal = nil
precondition(PluginManager.swaps.isEmpty && PluginCatalog.identity(at: copies[2])?.version == "1")
try FileManager.default.removeItem(at: copies[2])
try writeBundle(copies[1], "1")
try writeBundle(copies[2], "2")
precondition(PluginCatalogPane.installed()["org.example.fixture"] == "1")
precondition(PluginCatalog.installedVersions(in: [copies[2], copies[1]])["org.example.fixture"] == "1")
install("Multiple installations")
precondition(PluginCatalog.identity(at: copies[2])?.version == "2")
try FileManager.default.removeItem(at: copies[2])
CatalogTransport.whileDownloading = { try writeBundle(copies[3], "1") }
install("Multiple installations")
CatalogTransport.whileDownloading = nil
precondition(PluginManager.swaps.isEmpty && PluginManager.loads.isEmpty)
for copy in [copies[1], copies[3]] {
    precondition(PluginCatalog.identity(at: copy)?.version == "1")
    try FileManager.default.removeItem(at: copy)
}
install("Installed")
let destination = root.appendingPathComponent("User/Active/Fixture.isixplugin").path
precondition(PluginManager.swaps == [destination] && PluginManager.loads == [destination])
// Installed and not loaded: the state and the reason, and not "Installed".
for (state, reason) in [("Blocked", "Loading is disabled by protected mode"), ("Load failed", "Plugin initialization failed"),
                        ("Not loaded", "This version was installed while IsiX was open. Restart")] {
    try FileManager.default.removeItem(atPath: destination)
    PluginManager.outcome = ["loadState": state, "loadReason": reason]
    install(state + " · " + reason)
}
print("PASS: new install, one that does not load with its reason, four update locations, a refused password and duplicate refusal before and after staging")
'''

with tempfile.TemporaryDirectory(prefix="isix-catalog-pane-") as temporary:
    folder = Path(temporary).resolve()
    flags = [*module_flags("IsiXPluginCatalog", folder), build_module("IsiXPreferences", folder)]
    (folder / "main.swift").write_text(DRIVER)
    sources = ROOT / "Horos/Sources"
    binary = folder / "probe"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", *flags, sources / "MainActorCallbacks.swift",
                    sources / "PluginCatalogPane.swift", folder / "main.swift", "-o", binary], check=True)
    subprocess.run([binary, folder], check=True, timeout=20)
