#!/usr/bin/env python3
"""Read the browser's documentsDirectory through Objective-C while the main thread waits."""
import private_tmpdir  # noqa: F401
from pathlib import Path
import subprocess
import tempfile

from isix_modules import module_flags
from sources import source_text


def declaration(source, start, closing='\n    }'):
    first = source.index(start)
    return source[first:source.index(closing, first) + len(closing)]


plugins = source_text('BrowserController+Plugins')
browser = source_text('BrowserController')
database = source_text('DicomDatabase')
harness = r'''//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Synchronization
import IsiXStorage

final class DicomDatabase: NSObject {
    let baseDirPath: String
    let dataBaseDirPath = "/separate-data"
    init(_ path: String) { baseDirPath = path }
}

''' + declaration(database, 'final class DatabaseSlot:', '\n}') + '''

@MainActor final class BrowserController: NSObject {
    private nonisolated let shownDatabase = DatabaseSlot()
    func horos_switchToDatabase(_ database: DicomDatabase?) { shownDatabase.replace(with: database) }
''' + declaration(browser, '    @objc public nonisolated dynamic var database:') + '''
''' + declaration(plugins, '    nonisolated private var documentsLocation:') + '''
''' + declaration(plugins, '    @objc(documentsDirectory)') + '''
}

func read(_ browser: BrowserController) -> String? {
    browser.perform(NSSelectorFromString("documentsDirectory"))?.takeUnretainedValue() as? String
}

let browser = BrowserController()
for expected in [nil, "/first", "/second", nil] as [String?] {
    browser.database = expected.map(DicomDatabase.init)
    precondition(read(browser) == expected)
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        precondition(!Thread.isMainThread)
        precondition(read(browser) == expected)
        done.signal()
    }
    precondition(done.wait(timeout: .now() + 5) == .success, "Worker blocked on the main thread")
}
'''

with tempfile.TemporaryDirectory() as folder:
    path = Path(folder)
    (path / 'main.swift').write_text(harness)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-enable-actor-data-race-checks',
                    *module_flags('IsiXStorage', path), 'main.swift', '-o', 'probe'], cwd=path, check=True)
    subprocess.run([path / 'probe'], cwd=path, check=True, timeout=15)
print('PASS: documentsDirectory follows the current database on the main and worker threads')
