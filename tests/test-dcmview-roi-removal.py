#!/usr/bin/env python3
"""Exercise the view's ROI observers with synchronous deinit during a batch removal.

Compile the production methods against the two properties they use. The mutable
array owns its elements outright, as a plugin's slice list can. An optional git
revision selects the old methods for a negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

import private_tmpdir  # noqa: F401

root = Path(__file__).resolve().parents[1]


def read(name):
    path = f'Horos/Sources/{name}.swift'
    if len(sys.argv) > 1:
        return subprocess.check_output(['git', 'show', f'{sys.argv[1]}:{path}'], cwd=root, text=True)
    return (root / path).read_text()


source = read('DCMView+WindowLevel')
observers = source[source.index('    @objc(roiRemoved:)'):source.index('    @objc(updateView:)')]
identity = source[source.index('private func objcID('):]
identity = identity[:identity.index('\n}') + 2]
invalidation = ''
if 'ViewROIEditing.invalidateAfterRemoval' in observers:
    editing = read('ViewROIEditing')
    start = editing.index('    nonisolated static func invalidateAfterRemoval(')
    invalidation = editing[start:editing.index('\n    }', start) + 6]

program = r'''
import Foundation

@MainActor enum ViewROIEditing {
    static var drawingDepth = 0
''' + invalidation + r'''
}

private let removal = Notification.Name("removeROI")
final class Item: NSObject {
    deinit {
        autoreleasepool { NotificationCenter.default.post(name: removal, object: self) }
    }
}

// Catch a reentrant read even if the array happens to contain only live
// objects on this version of Foundation.
final class Slice: Sequence {
    let items = NSMutableArray()
    private var removing = false
    func remove(_ indices: IndexSet) {
        removing = true
        defer { removing = false }
        items.removeObjects(at: indices)
    }
    func makeIterator() -> NSFastEnumerationIterator {
        if removing {
            print("FAIL: enumerated the slice during removal")
            exit(1)
        }
        return items.makeIterator()
    }
}

@MainActor final class DCMView: NSObject {
    var horos_curRoiList: Slice?
    var requests = 0
    var needsDisplay = false {
        didSet {
            precondition(Thread.isMainThread)
            if needsDisplay { requests += 1 }
        }
    }
''' + observers + r'''
}
''' + identity + r'''

let view = DCMView()
let center = NotificationCenter.default
center.addObserver(view, selector: #selector(DCMView.roiRemoved(_:)), name: removal, object: nil)
let slice = Slice()
let list = slice.items
view.horos_curRoiList = slice
for indices in [IndexSet(1...4), IndexSet([0, 2, 4, 5])] {
    autoreleasepool {
        for _ in 0..<6 { list.add(Item()) }
    }
    view.needsDisplay = false
    let before = view.requests
    autoreleasepool { slice.remove(indices) }
    precondition(list.count == 2 && view.needsDisplay && view.requests == before + 1, "batch redraw")
    autoreleasepool {
        view.needsDisplay = false
        view.roiChange(Notification(name: .init("roiChange"), object: NSObject()))
        precondition(!view.needsDisplay, "unrelated edit")
        view.roiChange(Notification(name: .init("roiChange"), object: list[0]))
        precondition(view.needsDisplay, "visible edit")
    }
    view.needsDisplay = false
    autoreleasepool { slice.remove(IndexSet(0..<list.count)) }
    precondition(list.count == 0 && view.needsDisplay, "clear the last overlay")
}

view.needsDisplay = false
ViewROIEditing.drawingDepth = 1
autoreleasepool { _ = Item() }
ViewROIEditing.drawingDepth = 0
if view.needsDisplay {
    print("FAIL: releasing a temporary ROI during a frame requested another frame")
    exit(1)
}
DispatchQueue.global().async {
    NotificationCenter.default.post(name: removal, object: NSObject())
    DispatchQueue.main.async {
        precondition(view.needsDisplay, "background removal")
        view.horos_curRoiList = nil
        view.needsDisplay = false
        NotificationCenter.default.post(name: removal, object: NSObject())
        precondition(!view.needsDisplay, "detached view")
        print("PASS: batch and final removal, edit filtering, main-thread delivery and detached view")
        exit(0)
    }
}
RunLoop.main.run()
'''

with tempfile.TemporaryDirectory() as tmp:
    main = Path(tmp) / 'main.swift'
    binary = Path(tmp) / 'observers'
    main.write_text(program)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(main), '-o', str(binary)], check=True)
    sys.exit(subprocess.run([str(binary)], timeout=15).returncode)
