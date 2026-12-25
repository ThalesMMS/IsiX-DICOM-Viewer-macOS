#!/usr/bin/env python3
"""Resolve notification globals as a plugin would and observe the host's events.

Compile the actual viewport setter, save observer and ROI delivery with doubles
for the windows. Use an in-memory Core Data store and a second writer context.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

from isix_modules import module_flags

if not shutil.which('xcrun'):
    sys.exit(2)

sources = Path(__file__).resolve().parents[1] / 'Horos/Sources'
view = (sources / 'DCMView.swift').read_text()
opener = (sources / 'DatabaseOpener.swift').read_text()
roi = (sources / 'ROI.swift').read_text()
mouse_up = (sources / 'ROI+Interaction.swift').read_text().split('func mouseRoiUp(')[1].split('\n    }')[0]
changes = re.findall(r'postChange\(\[.*?\]\)', mouse_up)
assert changes, 'Completing an ROI edit must report the action'


def declaration(source, start, closing='\n    }'):
    first = source.index(start)
    return source[first:source.index(closing, first) + len(closing)]


harness = r'''//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Cocoa
import IsiXImaging

@MainActor final class DCMView: NSObject {
    var window: NSObject?
    var horos_curImage = 0
    var curDCM: NSObject?
    nonisolated func setNeedsDisplay(_ dirty: Bool) {}
    let publishedPresentation = ViewPresentationSnapshot()
''' + view[view.index('    final var horos_scaleValue:'):view.index('    /// The viewport and the window')] + '''
}
''' + declaration(view, 'private extension ViewportState {', '\n}') + '''

enum HorosObjCException {
    static func caught(_ body: () -> Void) -> NSException? { body(); return nil }
}
let ROI_sleep = 0, ROI_drawing = 1, ROI_selectedModify = 3
final class ROI: NSObject {
    private var mode = ROI_sleep
    private var _hidden = false
    var view: DCMView?
''' + declaration(roi, '    private static func marking(') + '''
''' + roi[roi.index('    private static let quietChangesKey'):roi.index('    private static let announcedReleaseKey')] + '''
''' + declaration(roi, '    @objc public dynamic var hidden: Bool') + '''
''' + declaration(roi, '    final func setROIModeValue(') + '''
''' + declaration(roi, '    final func postChange(') + '''
''' + declaration(roi, '    final func postOnMainThreadOnly(') + '''
    func finishEdit() {
        ''' + '\n        '.join(changes) + '''
    }
}

final class Database: NSObject {
    let managedObjectContext: NSManagedObjectContext? = .init(concurrencyType: .mainQueueConcurrencyType)
}
@MainActor final class BrowserController {
    var horos_databaseIvar: Database?
}
protocol PreferenceStore {}
struct Preferences: PreferenceStore {}
struct DeferredCalls {}
''' + opener[opener.index('@MainActor\nfinal class DatabaseOpener'):opener.index('    // MARK: Switching')] + '''
}
''' + r'''

// Read the NSString pointers in the host's exported data symbols.
func resolve(_ name: String) -> String {
    guard let symbol = dlsym(dlopen(nil, RTLD_NOW), name) else { fatalError("Missing \(name)") }
    return symbol.load(as: NSString.self) as String
}

@MainActor final class Consumer: NSObject {
    let pan = Notification.Name(resolve("OsirixViewOriginChanged"))
    let zoom = Notification.Name(resolve("OsirixViewScaleChanged"))
    let edit = Notification.Name(resolve("OsirixROIChangeNotification"))
    let change = resolve("OsirixROIChangeUserInfoChangeKey")
    let hidden = resolve("OsirixROIChangeUserInfoHiddenValue")
    let modified = resolve("OsirixROIChangeUserInfoModifiedKey")
    let added = resolve("OsirixROIChangeUserInfoModifiedAddedValue")
    let mode = resolve("OsirixROIChangeUserInfoROIModeValue")
    let commit = Notification.Name(resolve("OsirixDBHasBeenModifiedNotification"))
    let view = DCMView(), roi = ROI(), database = Database()
    var received: [Notification.Name] = []
    var actions: [String] = []
    var kinds: [String] = []
    var revertVisibility = false
    var additions = 0
    var drained = false

    func drainDeliveries() {
        drained = false
        DispatchQueue.main.async { self.drained = true }
        let limit = Date().addingTimeInterval(3)
        while !drained && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(drained)
    }

    @objc func receive(_ note: Notification) {
        precondition(Thread.isMainThread)
        received.append(note.name)
        switch note.name {
        case pan, zoom:
            precondition(note.object as? DCMView === view)
            precondition(view.publishedPresentation.presentation.viewport == view.viewport)
        case edit:
            precondition(note.object as? ROI === roi)
            guard let kind = note.userInfo?[change] as? String else { fatalError("Missing change kind") }
            kinds.append(kind)
            if revertVisibility && kind == hidden {
                precondition(kinds.count == 1, "Recursive notification of a visibility write")
                roi.hidden.toggle()
            }
            if let detail = note.userInfo?[modified] as? String {
                precondition(detail == added)
                additions += 1
            }
            if let action = note.userInfo?["action"] as? String { actions.append(action) }
        case commit:
            precondition(note.object as? Database === database)
        default: fatalError()
        }
    }

    func run() throws {
        let names = [pan, zoom, edit, commit]
        precondition(Set(names).count == names.count)
        for name in names {
            NotificationCenter.default.addObserver(self, selector: #selector(receive(_:)), name: name, object: nil)
        }
        view.viewport.scale = 1
        view.window = NSObject()
        view.viewport.scale = 2
        view.curDCM = NSObject()
        view.viewport.scale = 2
        view.viewport.rotation = 90
        precondition(received.isEmpty)
        view.viewport.origin = CGPoint(x: 12, y: 5)
        view.viewport.scale = 3
        view.viewport.scale = 3
        precondition(received == [pan, zoom])
        received.removeAll()
        view.viewport = ViewportState(scale: 1, origin: .zero)
        precondition(received == [pan, zoom])
        received.removeAll()
        precondition(change != modified && hidden != added)
        roi.postOnMainThreadOnly(.OsirixROIChange)
        precondition(kinds == ["modified"] && additions == 1)
        kinds.removeAll()
        try ROI.changingQuietly {
            for _ in 0..<5_000 { roi.hidden.toggle() }
        }
        precondition(kinds.isEmpty && !roi.hidden)
        revertVisibility = true
        roi.hidden = true
        precondition(kinds == [hidden] && !roi.hidden)
        revertVisibility = false
        kinds.removeAll()
        roi.hidden = true
        roi.hidden = true
        roi.hidden = false
        roi.setROIModeValue(ROI_drawing)
        roi.setROIModeValue(ROI_drawing)
        precondition(kinds == [hidden, hidden, mode] && actions.isEmpty)
        kinds.removeAll()
        roi.finishEdit()
        precondition(actions == Array(repeating: "mouseUp", count: EDIT_COUNT) && additions == 1)
        precondition(kinds == Array(repeating: "modified", count: EDIT_COUNT))
        received.removeAll()

        let entity = NSEntityDescription()
        entity.name = "Item"
        let field = NSAttributeDescription()
        field.name = "value"
        field.attributeType = .stringAttributeType
        entity.properties = [field]
        let model = NSManagedObjectModel()
        model.entities = [entity]
        let store = NSPersistentStoreCoordinator(managedObjectModel: model)
        _ = try store.addPersistentStore(type: .inMemory, at: URL(fileURLWithPath: "/dev/null"))
        database.managedObjectContext?.persistentStoreCoordinator = store
        let browser = BrowserController()
        browser.horos_databaseIvar = database
        let opener = DatabaseOpener(browser: browser, preferences: Preferences())
        defer { withExtendedLifetime((opener, browser)) {} }
        let writer = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        try writer.performAndWait {
            writer.persistentStoreCoordinator = store
            let item = NSEntityDescription.insertNewObject(forEntityName: "Item", into: writer)
            item.setValue("a", forKey: "value")
            try writer.save()
            item.setValue("b", forKey: "value")
            try writer.save()
            writer.delete(item)
            try writer.save()
            try writer.save()
        }
        let unrelated = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        unrelated.persistentStoreCoordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        NotificationCenter.default.post(name: .NSManagedObjectContextDidSave, object: unrelated,
                                        userInfo: [NSInsertedObjectsKey: NSSet(object: NSObject())])
        drainDeliveries()
        precondition(received == [commit, commit, commit])
        received.removeAll()
        let context = database.managedObjectContext!
        _ = NSEntityDescription.insertNewObject(forEntityName: "Item", into: context)
        try context.save()
        browser.horos_databaseIvar = nil
        drainDeliveries()
        precondition(received.isEmpty, "Do not deliver an update from a database the browser left")
    }
}
try Consumer().run()
'''.replace('EDIT_COUNT', str(len(changes)))

with tempfile.TemporaryDirectory() as name:
    folder = Path(name)
    swift = folder / 'main.swift'
    swift.write_text(harness)
    subprocess.run(['xcrun', 'clang', '-fobjc-arc', '-c', sources / 'Notifications.m', '-o', 'Notifications.o'],
                   cwd=folder, check=True)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-import-objc-header', sources / 'Notifications.h',
                    *module_flags('IsiXImaging', folder), '-Xlinker', '-export_dynamic', '-Xlinker', '-dead_strip',
                    swift, 'Notifications.o', '-o', 'probe'], cwd=folder, check=True)
    subprocess.run([folder / 'probe'], cwd=folder, check=True)
print('PASS: exported globals, ROI visibility and edit details, published pan and zoom, current database commits')
