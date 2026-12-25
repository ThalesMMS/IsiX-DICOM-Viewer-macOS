#!/usr/bin/env python3
"""What a plugin shows at the end of its task leaves the main queue served.

dcmtag2table and the JPEG to DICOM and T2 Fit Map pilots end their task in a block of the main
actor and show there the result or the failure. With a window to attach to it is
a sheet; without one it is a modal alert, and work queued on the main actor must
run while that alert waits for an answer.

The function of each plugin that shows it, and the helper it uses, are taken from
the sources and run in a small application, which answers the alerts itself.
"""
from pathlib import Path
import importlib.util
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('swift_idiom_indicator', root / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def member(source, signature):
    at = source.index(signature)
    code = indicator.swift_code(source)
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index]


def shown(path, function, before):
    source = (root / path).read_text(encoding='utf-8')
    helper = 'private func onMainRunLoop('
    return ('import AppKit\n%s\n%s\n}\n%s\n' % (before, member(source, 'private func ' + function).replace('private ', '', 1),
                                              member(source, helper) if helper in source else ''))


DRIVER = r'''
import AppKit

/// The key window of an application that is not in front is none: the test names it.
final class ProbeApplication: NSApplication {
    var named: NSWindow?
    override var keyWindow: NSWindow? { named }
}

/// Whether work queued on the main actor runs with the alert open; answers the alert.
func servedWithAlert(_ show: @escaping @MainActor @Sendable () -> Void) async -> Bool {
    await MainActor.run(body: show)
    return await until {
        guard NSApp.modalWindow != nil else { return false }
        NSApp.stopModal()
        NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: false)
        return true
    }
}

func until(_ done: @escaping @MainActor @Sendable () -> Bool) async -> Bool {
    for _ in 0..<500 {
        if await MainActor.run(body: done) { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@main struct Probe {
    @MainActor static func main() {
        let application = ProbeApplication.shared as! ProbeApplication
        application.setActivationPolicy(.accessory)
        let table = Table(), images = Images(), map = Map()
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let shows: [(String, @MainActor @Sendable () -> Void, @MainActor @Sendable () -> Void)] = [
            ("dcmtag2table", { table.presentResult("done") }, { table.resultWindow = window }),
            ("JPEG to DICOM", { images.report(CocoaError(.fileNoSuchFile)) }, { application.named = window }),
            ("T2 Fit Map", { map.report("no map") }, { application.named = window }),
        ]
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 40)
            print("FAIL: an alert held the main actor until the time ran out")
            exit(1)
        }
        Task.detached {
            var failed = false
            for (name, show, attach) in shows {
                if await !servedWithAlert(show) { print("FAIL: \(name): no alert without a window"); failed = true }
                _ = await until { NSApp.modalWindow == nil }
                await MainActor.run { attach(); window.orderFrontRegardless(); show() }
                let sheet = await until {
                    guard let sheet = window.attachedSheet, NSApp.modalWindow == nil else { return false }
                    window.endSheet(sheet)
                    return true
                }
                if !sheet { print("FAIL: \(name): the result is no sheet of its window"); failed = true }
                _ = await until { window.attachedSheet == nil }
                await MainActor.run { application.named = nil }
            }
            print(failed ? "failed" : "ok")
            exit(failed ? 1 : 0)
        }
        application.run()
    }
}
'''
with tempfile.TemporaryDirectory(prefix='horos-plugin-alerts-') as directory:
    folder = Path(directory)
    (folder / 'table.swift').write_text(shown(
        'Plugins/BuiltIn/Dcmtag2table/Sources/Dcmtag2tablePlugin.swift', 'presentResult(',
        '@MainActor final class Table {\n    static let title = "dcmtag2table"\n    weak var resultWindow: NSWindow?\n'), encoding='utf-8')
    (folder / 'images.swift').write_text(shown(
        'Plugins/Pilots/JPEGToDICOM/Sources/JPEGToDICOMPlugin.swift', 'report(',
        '@MainActor final class Images {\n    func note(_ line: String) {}\n'), encoding='utf-8')
    (folder / 'map.swift').write_text(shown(
        'Plugins/Pilots/T2FitMap/Sources/T2FitMapPlugin.swift', 'report(', '@MainActor final class Map {\n'), encoding='utf-8')
    (folder / 'driver.swift').write_text(DRIVER, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Probe', '-parse-as-library', '-suppress-warnings', '-swift-version', '6',
                            '-module-cache-path', str(folder / 'cache'), *map(str, sorted(folder.glob('*.swift'))),
                            '-o', str(folder / 'tool')], capture_output=True, text=True)
    if built.returncode != 0:
        print('FAIL: the functions do not compile in the probe\n' + built.stderr[-3500:])
        sys.exit(1)
    ran = subprocess.run([str(folder / 'tool')], capture_output=True, text=True, timeout=60)
    if ran.stdout.strip() != 'ok':
        print((ran.stdout + ran.stderr)[-4000:])
        sys.exit(1)
print('PASS: the result of a plugin is a sheet of its window, or an alert that leaves the main actor served')
