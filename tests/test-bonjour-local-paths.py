#!/usr/bin/env python3
"""Refresh the real BonjourBrowser with a private preference domain and synthetic paths.

The browser and the location resolver compile without DicomDatabase. Neither
initializing the list nor observing a service change may open a database.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import platform
import subprocess
import tempfile

import isix_modules

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'

DRIVER = r'''
import Cocoa
import IsiXDICOMNetwork
import IsiXPreferences
import IsiXStorage

public final class BrowserController: NSObject {}
final class BonjourPublisher { weak var interfaceOsiriX: BrowserController? }
final class WaitRendering: NSObject {}
struct IsiXBonjourBrowserMessage {}

final class ProcessGraph: Sendable {
    static let process = ProcessGraph()
    let domain = "test.bonjour.sources." + UUID().uuidString
    var preferences: UserDefaults { UserDefaults(suiteName: domain)! }
    var bonjourPublisher: BonjourPublisher? { nil }
}

extension NSUserDefaultsController {
    func addObserver(_ observer: NSObject, forValuesKey key: String, options: NSKeyValueObservingOptions,
                     context: UnsafeMutableRawPointer?) {
        addObserver(observer, forKeyPath: "values." + key, options: options, context: context)
    }
    func removeObserver(_ observer: NSObject, forValuesKey key: String) {
        removeObserver(observer, forKeyPath: "values." + key)
    }
}

@MainActor enum DICOMNodeService {
    static var destination = ""
    static func dicomNodes(sendOnly: Bool, queryRetrieveOnly: Bool) -> [DICOMNode] {
        precondition(sendOnly && !queryRetrieveOnly)
        return [DICOMNode(entry: ["AETitle": .string(destination)])]
    }
}

@main @MainActor struct Check {
    static func main() throws {
        let graph = ProcessGraph.process
        let defaults = graph.preferences
        defer { defaults.removePersistentDomain(forName: graph.domain) }
        let files = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let other = root.appendingPathComponent("other").path
        let active = root.appendingPathComponent("active").path
        defaults.set(.folder(active), for: DatabasePreferences.location)
        let change = Notification.Name("DCMNetServicesDidChange")

        func check(_ folder: String, expected: [String]) {
            let data = (folder as NSString).appendingPathComponent(DatabaseLocation.dataDirectoryName)
            defaults.set(.folder(folder), for: DatabasePreferences.defaultLocation)
            defaults.set(LocalDatabaseSources([folder, other, data].map { LocalDatabaseSource(path: $0, name: nil) }),
                         for: DatabasePreferences.localDatabaseSources)
            let before = defaults.persistentDomain(forName: graph.domain)! as NSDictionary
            DICOMNodeService.destination = "BEFORE"
            let browser = BonjourBrowser(browserController: nil, processGraph: graph)
            func verify(_ title: String, paths: [String]) {
                let entries = browser.services() as! [[String: Any]]
                precondition(entries.compactMap { $0["Path"] as? String } == paths, "Unexpected local paths for \(folder)")
                precondition(entries.compactMap { $0["AETitle"] as? String } == [title], "Stale destinations")
                precondition(entries.count == paths.count + 1)
            }
            verify("BEFORE", paths: expected)
            DICOMNodeService.destination = "AFTER"
            NotificationCenter.default.post(name: change, object: nil)
            verify("AFTER", paths: expected)
            precondition(before.isEqual(defaults.persistentDomain(forName: graph.domain)!))

            defaults.set(LocalDatabaseSources([]), for: DatabasePreferences.localDatabaseSources)
            DICOMNodeService.destination = "EMPTY"
            NotificationCenter.default.post(name: change, object: nil)
            verify("EMPTY", paths: [])
        }

        let file = root.appendingPathComponent("occupied")
        let original = Data("preserve this file".utf8)
        try original.write(to: file)
        check(file.appendingPathComponent("child").path, expected: [other])
        let preserved = try Data(contentsOf: file)
        precondition(preserved == original)

        let locked = root.appendingPathComponent("read-only")
        try files.createDirectory(at: locked, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o500])
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        precondition(!files.isWritableFile(atPath: locked.path))
        let denied = locked.appendingPathComponent("child").path
        check(denied, expected: [other])
        precondition(!files.fileExists(atPath: denied))

        let offline = "/Volumes/absent-" + UUID().uuidString
        precondition(!files.fileExists(atPath: offline))
        check(offline, expected: [offline, other, offline + "/" + DatabaseLocation.dataDirectoryName])
        precondition(!files.fileExists(atPath: offline))

        let missing = root.appendingPathComponent("writable").path
        check(missing, expected: [other])
        precondition(!files.fileExists(atPath: missing), "Listing sources created a database folder")

        let existing = root.appendingPathComponent("existing")
        let data = existing.appendingPathComponent(DatabaseLocation.dataDirectoryName)
        try files.createDirectory(at: data, withIntermediateDirectories: true)
        let index = data.appendingPathComponent(DatabaseLocation.indexFileName)
        try original.write(to: index)
        check(existing.path, expected: [other])
        let unchanged = try Data(contentsOf: index)
        precondition(unchanged == original)
        print("PASS: initialization and service changes preserve paths, files and preferences and update destinations")
    }
}
'''

with tempfile.TemporaryDirectory(prefix='bonjour-local-') as directory:
    folder = Path(directory)
    driver = folder / 'Check.swift'
    driver.write_text(DRIVER)
    target = ['-target', f'{platform.machine()}-apple-macos15.0']
    modules = folder / 'modules'
    flags = isix_modules.module_flags('IsiXDICOMNetwork', modules, target)
    flags += isix_modules.module_flags('IsiXStorage', modules, target)
    sources = ['BonjourBrowser.swift', 'DatabaseLocation.swift', 'DatabaseLocation+Default.swift', 'MainActorCallbacks.swift',
               'StorageLocations+Channel.swift', 'UnifiedLogNSLog.swift']
    binary = folder / 'check'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', *target, *flags,
                    *(SOURCES / name for name in sources), driver, '-o', binary], check=True)
    subprocess.run([binary, folder], check=True)
