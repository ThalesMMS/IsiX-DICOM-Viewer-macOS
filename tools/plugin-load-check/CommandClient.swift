//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXPluginKit

/// A disposable version 1 client driving only the synthetic database commands.
@MainActor
public final class Client: IsiXPlugin {
    private var timer: Timer?
    private var commands = ["QADeferredOptional", "QADeferredConsumer", "QAMatrix", "QACommands"]
    private var directory: URL?

    public init() {}

    public func activate(with context: IsiXPluginContext) throws {
        guard let path = ProcessInfo.processInfo.environment["HOROS_PLUGIN_MARKER_DIR"],
              path == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              path == FileManager.default.currentDirectoryPath,
              path.contains("/local-validation/"), path.contains("/launch-") else { return }
        directory = URL(fileURLWithPath: path)
        try context.register(IsiXCommand(id: "check", title: "QACommands", placement: .database)) { [weak self] _ in
            self?.record("QACommands.executed")
        }
        let driver = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        timer = driver
        RunLoop.main.add(driver, forMode: .common)
        RunLoop.main.add(driver, forMode: .modalPanel)
        record("QACommands.active")
    }

    public func deactivate() {
        timer?.invalidate()
    }

    private func record(_ name: String, _ value: String = "ok") {
        guard let directory else { return }
        try? value.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func fields(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(fields)
    }

    private func items(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) }
    }

    private func advance() {
        if let alert = NSApp.modalWindow, let view = alert.contentView {
            let controls = fields(view)
            let text = [alert.title] + controls.compactMap { ($0 as? NSTextField)?.stringValue }
                + controls.compactMap { ($0 as? NSTextView)?.string }
            guard text.contains("Plugins Not Loaded"),
                  text.contains(where: { $0.contains("QADeferredRequired") }),
                  let ok = controls.compactMap({ $0 as? NSButton }).first(where: { $0.title == "OK" }) else {
                record("unexpected-alert", text.joined(separator: "\n"))
                return
            }
            record("refusal", text.joined(separator: "\n"))
            ok.performClick(nil)
            return
        }
        guard let menu = NSApp.mainMenu else { return }
        let all = items(menu)
        if all.contains(where: { $0.title == "QADeferredRequired" }) {
            record("unexpected-menu")
            deactivate()
            return
        }
        guard let next = commands.first else {
            record("complete")
            if let directory, FileManager.default.fileExists(atPath: directory.appendingPathComponent("refusal").path) {
                deactivate()
            }
            return
        }
        guard let item = all.first(where: { $0.title == next && $0.action != nil }),
              let parent = item.menu, item.isEnabled else {
            record("waiting", next + "\n" + all.filter { $0.title.hasPrefix("QA") }.map(\.title).joined(separator: "\n"))
            return
        }
        commands.removeFirst()
        parent.performActionForItem(at: parent.index(of: item))
    }
}
