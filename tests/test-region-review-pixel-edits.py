#!/usr/bin/env python3
"""Exercise the CT review observers and save callbacks without opening a window.

The host keeps two equal but distinct lists of images. A save sheet can finish
after the same SOP and slice were analyzed again, so checking the reference
alone cannot protect either the report or the L3 JSON.
"""
import subprocess
import tempfile
from pathlib import Path

import private_tmpdir  # noqa: F401

sources = Path(__file__).resolve().parents[1] / "Horos/Sources"
regions = (sources / "ViewerMaskRegions.swift").read_text()
muscle = (sources / "ViewerMuscleComposition.swift").read_text()


def method(source, name):
    start = source.rindex("\n", 0, source.index("func " + name + "("))
    return source[start:source.index("\n    }", start) + 6]


start = regions.index("        if study != .liver, let pixels")
observe = regions[start:regions.index("\n        }", start) + 10]
swift = r'''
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

extension Notification.Name {
    static let OsirixUpdateVolumeData = Self("volume changed")
}

enum UTType { case json, pdf, png }
@MainActor final class NSSavePanel {
    enum Answer { case OK }
    static var complete: ((Answer) -> Void)?
    static let destination = URL(fileURLWithPath: CommandLine.arguments[1])
    let url: URL? = destination
    var allowedContentTypes: [UTType] = [], nameFieldStringValue = ""
    func beginSheetModal(for: Int, completion: @escaping (Answer) -> Void) { Self.complete = completion }
    static func accept() {
        let completion = complete!
        complete = nil
        completion(.OK)
    }
}
struct Document {
    let bounds = 0
    func dataWithPDF(inside: Int) -> Data { Data([1]) }
    func bitmapImageRepForCachingDisplay(in: Int) -> Document? { self }
    func cacheDisplay(in: Int, to: Document) {}
    func representation(using: UTType, properties: [String: Int]) -> Data { Data([2]) }
}
enum NSApp { static func presentError(_ error: Error) { fatalError("\(error)") } }
final class Control {
    var isEnabled = true, string = "", window: Int? = 1
    var reloads = 0
    func reloadData() { reloads += 1 }
}
struct Layer {
    struct Key { let phase = 1 }
    let key = Key()
}
struct Viewer {
    let lists = [NSMutableArray(array: [42]), NSMutableArray(array: [42])]
    func pixList(_ phase: Int) -> NSMutableArray? { lists[phase] }
    func navigationImages(layer: Layer) -> [Int]? { [42] }
}
struct Panel { let viewer: Viewer? }

@MainActor final class Muscle: NSObject {
    struct Composition: Codable { var reference = 42; let hu: Int }
    enum Profile { case abdomen }
    let profile = Profile.abdomen, picture = Control(), save = Control(), base = Layer(), slice = 0
    var request: Task<Void, Never>? = Task {}
    var status = "confirmed", generation = 0, pending = false, paints = 0
    var result: Composition? = Composition(hu: 40)
    var refresh: (() -> Void)?
    var validatedStore: (() -> Viewer?)? = { Viewer() }
    var reference: Int? { 42 }
    func paint() { paints += 1 }
    func beginSave() { saveContour() }
''' + "".join(method(muscle, name) for name in ("invalidate", "pixelsChanged", "saveContour")) + r'''
}

@MainActor final class Review: NSObject {
    enum Study { case lung, muscles, liver }
    static var current: Review?
    weak var sourcePixels: AnyObject?
    let muscle: Muscle?
    var job: Task<Void, Never>? = Task {}
    let message = Control(), table = Control(), title = "regions"
    let window: Int? = 1, masks: Int? = 1
    var review: Int? = 100, rows = [100], pixelRevision = 0, starts = 0
    var exportEnabled = true
    init(_ study: Study, panel: Panel) {
        let layers = [Layer()]
        muscle = study == .muscles ? Muscle() : nil
        super.init()
        Self.current = self
''' + observe + r'''
    }
    func close() { Self.current = nil }
    func updateSelection() { exportEnabled = review != nil }
    func start() { starts += 1 }
    func document() throws -> Document { Document() }
    func presentError(_ error: Error) { fatalError("\(error)") }
    func beginSave() { export(.pdf) }
''' + "".join(method(regions, name) for name in ("volumeChanged", "pixelsChanged", "export")) + r'''
}

let viewer = Viewer(), panel = Panel(viewer: viewer)
let destination = NSSavePanel.destination
func exists() -> Bool { FileManager.default.fileExists(atPath: destination.path) }
@MainActor func edit(_ phase: Int) {
    NotificationCenter.default.post(name: .OsirixUpdateVolumeData, object: viewer.pixList(phase))
}
let lung = Review(.lung, panel: panel)
lung.beginSave()
edit(0)
NotificationCenter.default.post(name: Notification.Name("window changed"), object: viewer.pixList(1))
precondition(lung.review == 100 && lung.starts == 0 && !lung.job!.isCancelled)
edit(1)
precondition(lung.job!.isCancelled && lung.starts == 1 && lung.review == nil)
precondition(lung.rows.isEmpty && lung.table.reloads == 1 && !lung.exportEnabled)
lung.review = 0
NSSavePanel.accept()
precondition(!exists(), "The old report sheet wrote after an edit")
lung.beginSave()
NSSavePanel.accept()
precondition(exists())
try FileManager.default.removeItem(at: destination)

let abdomen = Review(.muscles, panel: panel)
let l3 = abdomen.muscle!
l3.beginSave()
edit(0)
NotificationCenter.default.post(name: Notification.Name("window changed"), object: viewer.pixList(1))
precondition(l3.result?.hu == 40 && l3.save.isEnabled && !l3.request!.isCancelled)
edit(1)
precondition(l3.request!.isCancelled && l3.generation == 1 && l3.result == nil && !l3.save.isEnabled)
precondition(l3.paints == 1 && !abdomen.job!.isCancelled && abdomen.starts == 0)
l3.result = .init(hu: 80)
NSSavePanel.accept()
precondition(!exists(), "The old JSON sheet accepted a new confirmation on the same SOP")
l3.beginSave()
NSSavePanel.accept()
let saved = try JSONDecoder().decode(Muscle.Composition.self, from: Data(contentsOf: destination))
precondition(saved.hu == 80)
l3.invalidate()
l3.pending = true
l3.status = "brush edit"
edit(1)
precondition(l3.pending && l3.status == "brush edit" && l3.paints == 2)

let liver = Review(.liver, panel: panel)
edit(1)
precondition(liver.review != nil && liver.starts == 0)
print("PASS: source-specific CT cancellation, preview, pending edits and report/JSON save callbacks")
'''

with tempfile.TemporaryDirectory() as directory:
    folder = Path(directory)
    harness = folder / "main.swift"
    harness.write_text(swift.lstrip())
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", str(harness), "-o", str(folder / "test")], check=True)
    subprocess.run([folder / "test", folder / "saved"], check=True)
