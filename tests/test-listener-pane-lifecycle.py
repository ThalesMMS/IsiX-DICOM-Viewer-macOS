#!/usr/bin/env python3
"""Searching preferences must not start a credential or host address lookup."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Preference Panes/OSIListenerPreferencePane/OSIListenerPreferencePanePref.swift").read_text()


def piece(start, end):
    offset = source.index(start)
    return source[offset:source.index(end, offset)]


loading = piece("private func mainViewDidLoadOnMainActor()", "public override func willSelect()")
assert "xmlrpcDefaultsChanged" not in loading and "refreshXMLRPCAccess()" not in loading
assert "IPv4Address()" not in loading and "hostAddresses()" not in loading and "displayHostAddresses()" not in loading
probe = r"""
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.
import Foundation
struct DefaultPreferences {
    static let started = DispatchSemaphore(value: 0)
    static let finish = DispatchSemaphore(value: 0)
    static func currentHost() -> Self {
        precondition(!Thread.isMainThread)
        started.signal()
        precondition(finish.wait(timeout: .now() + 3) == .success)
        return Self()
    }
    let addresses = ["127.0.0.1", "::1", "192.0.2.7", "192.0.2.8"]
}
enum NetworkPreferences {
    struct Key { let name: String }
    static let xmlrpcServer = Key(name: "testServer")
    static let linkSchemeSupport = Key(name: "testLinks")
}
enum XMLRPCServerCredential {
    static let started = DispatchSemaphore(value: 0)
    static let finish = DispatchSemaphore(value: 0)
    static var isConfigured: Bool {
        precondition(!Thread.isMainThread)
        started.signal()
        precondition(finish.wait(timeout: .now() + 3) == .success)
        return true
    }
}
struct XMLRPCAccessPolicy {
    enum Scope { case thisMac, remote }
    enum Severity { case normal, caution, danger }
    let scope: Scope
    let requirePassword = true
    let answersOtherComputersWithoutPassword = false
    @MainActor static var local = true
    @MainActor static func policy(from: UserDefaults) -> Self { Self(scope: local ? .thisMac : .remote) }
    func summary(hasCredential: Bool) -> (text: String, severity: Severity) {
        (scope == .thisMac ? "local" : hasCredential ? "configured" : "absent", .normal)
    }
}
final class Field {
    enum Color { case disabledControlTextColor, secondaryLabelColor, systemOrange, systemRed }
    var textColor: Color?
    var isEnabled = false
    var stringValue = ""
}
@MainActor final class Pane: NSObject {
    var xmlrpcStatusField: Field? = Field()
    var ipField: Field? = Field()
    var xmlrpcPasswordButton: Field?
    var xmlrpcPasswordCheckbox: Field?
    struct Window { let contentView = 0 }
    var mainWindow: Window?
    func setRequestOptions(enabled: Bool, in view: Int) {}
    var queryScopeShown = 0
    func refreshListenerQueryScope() { queryScopeShown += 1 }
""" + piece("private var xmlrpcWasOpen", "/// The nib's top-level objects") + piece(
    "nonisolated private static func hostAddresses()", "/// The nib sends -awakeFromNib") + piece(
    "private func willSelectOnMainActor()", "public override func willUnselect()") + piece(
    "private func willUnselectOnMainActor()", "mainView.window?.makeFirstResponder") + "\n    }\n" + piece(
    "@objc nonisolated func xmlrpcDefaultsChanged", "/// The options a link") + piece(
    "private func invalidateXMLRPCStatus()", "/// The scope menu") + r"""
    func select() { willSelectOnMainActor() }
    func leave() { willUnselectOnMainActor() }
}
@main struct Main {
    static func waitForStart(_ semaphore: DispatchSemaphore) -> Bool {
        semaphore.wait(timeout: .now() + 1) == .success
    }

    @MainActor static func main() async throws {
        let pane = Pane()
        let field = pane.xmlrpcStatusField!
        pane.refreshXMLRPCAccess()
        precondition(field.stringValue == "")
        pane.select()
        precondition(field.stringValue == "local")
        let addressStarted = await Task.detached {
            waitForStart(DefaultPreferences.started)
        }.value
        precondition(addressStarted && pane.ipField?.stringValue == "")
        XMLRPCAccessPolicy.local = false
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        for _ in 0..<100 where field.stringValue == "local" { try await Task.sleep(for: .milliseconds(5)) }
        precondition(field.stringValue == "")
        // The line of the DICOM queries is shown with the pane, and again when a preference changes.
        for _ in 0..<100 where pane.queryScopeShown < 2 { try await Task.sleep(for: .milliseconds(5)) }
        precondition(pane.queryScopeShown == 2)
        let started = await Task.detached {
            waitForStart(XMLRPCServerCredential.started)
        }.value
        precondition(started)
        for _ in 0..<5 { pane.refreshXMLRPCAccess() }
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        pane.leave()
        field.stringValue = "closed"
        XMLRPCServerCredential.finish.signal()
        DefaultPreferences.finish.signal()
        try await Task.sleep(for: .milliseconds(50))
        precondition(field.stringValue == "closed")
        precondition(pane.ipField?.stringValue == "")
        precondition(XMLRPCServerCredential.started.wait(timeout: .now()) == .timedOut)

        pane.select()
        XMLRPCServerCredential.finish.signal()
        DefaultPreferences.finish.signal()
        for _ in 0..<100 where field.stringValue.isEmpty || pane.ipField?.stringValue == "" {
            try await Task.sleep(for: .milliseconds(5))
        }
        precondition(field.stringValue == "configured")
        precondition(pane.ipField?.stringValue == "192.0.2.7, 192.0.2.8")
        pane.leave()
    }
}
"""
with tempfile.TemporaryDirectory() as temp:
    swift = Path(temp) / "Lifecycle.swift"
    swift.write_text(probe)
    executable = Path(temp) / "lifecycle"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", str(swift), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=10)
print("PASS: listener status and address lookups are off the main thread and ignored when the pane closes.")
