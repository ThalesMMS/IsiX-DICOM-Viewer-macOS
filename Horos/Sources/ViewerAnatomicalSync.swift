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
import IsiXImaging
import ObjectiveC

/// An identity is required even for comparisons allowed explicitly in the
/// fusion dialog. A cross-patient comparison never enables automatic pairing.
@MainActor
struct CTViewerIdentity: Equatable {
    let patient: String
    let birth: Date?
    let name: String
    let study: String
    let series: String
    let phase: Int
    let date: Date?

    init?(_ viewer: ViewerController) {
        guard viewer.window != nil, !viewer.windowWillClose(), viewer.isEverythingLoaded(),
              let study = viewer.currentStudy(), let series = viewer.currentSeries(),
              series.modality == "CT",
              let uid = series.seriesDICOMUID ?? series.seriesInstanceUID, !uid.isEmpty,
              let exam = study.studyInstanceUID, !exam.isEmpty,
              let id = study.patientID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty, !["0","anonymous","anon","unknown"].contains(id.lowercased()) else { return nil }
        patient = id
        name = study.name ?? ""
        birth = study.dateOfBirth
        date = study.date
        self.study = exam
        self.series = uid
        phase = Int(viewer.curMovieIndex())
    }

    func comparable(to other: Self) -> Bool {
        patient == other.patient && birth == other.birth && name == other.name &&
        (birth != nil || !name.isEmpty) && study != other.study && series != other.series
    }
}

@MainActor
final class ViewerAnatomicalSync {
    private static var key: UInt8 = 0

    static func session(_ viewer: ViewerController) -> ViewerAnatomicalSync? {
        objc_getAssociatedObject(viewer, &key) as? ViewerAnatomicalSync
    }

    @MainActor private struct Endpoint {
        weak var viewer: ViewerController?
        let identity: CTViewerIdentity
        let pixels: [ObjectIdentifier]

        init?(_ viewer: ViewerController) {
            guard let identity = CTViewerIdentity(viewer),
                  let list = viewer.pixList(identity.phase) as? [DCMPix],
                  (12...4096).contains(list.count) else { return nil }
            self.viewer = viewer
            self.identity = identity
            pixels = list.map(ObjectIdentifier.init)
        }

        func current() -> Bool {
            guard let viewer, CTViewerIdentity(viewer) == identity,
                  let list = viewer.pixList(identity.phase), list.count == pixels.count else { return false }
            return list.firstObject.map { ObjectIdentifier($0 as AnyObject) } == pixels.first &&
                list.lastObject.map { ObjectIdentifier($0 as AnyObject) } == pixels.last
        }

        func snapshot() async -> [CTLevelAlignment.Slice]? {
            guard let viewer, let list = viewer.pixList(identity.phase) as? [DCMPix],
                  list.map(ObjectIdentifier.init) == pixels else { return nil }
            var output = [CTLevelAlignment.Slice]()
            for (i, pix) in list.enumerated() {
                // Copy a fixed, sparse grid on the owner thread. No DCMPix or
                // unowned pointers cross the asynchronous computation boundary.
                if i.isMultiple(of: 16) {
                    await Task.yield()
                    guard current(), !Task.isCancelled else { return nil }
                }
                let w = Int(pix.pwidth), h = Int(pix.pheight)
                guard !pix.isRGB, let buffer = pix.fImage, pix.modalityString == "CT",
                      w >= 32, h >= 32, pix.pixelSpacingX > 0, pix.pixelSpacingY > 0 else { return nil }
                var orientation = [Float](repeating: 0, count: 9)
                pix.orientation(&orientation)
                var center = [Float](repeating: 0, count: 3)
                pix.convertX(Float(w-1)/2, pixY: Float(h-1)/2, toDICOMCoords: &center, pixelCenter: true)
                let normal = SIMD3(orientation[6], orientation[7], orientation[8])
                var data = [Float]()
                data.reserveCapacity(1024)
                for y in 0..<32 {
                    let row = (2*y+1)*h/64*w
                    for x in 0..<32 { data.append(buffer[row+(2*x+1)*w/64]) }
                }
                output.append(.init(center: SIMD3(center[0],center[1],center[2]), normal: normal, hu: data))
            }
            return output
        }
    }

    private let source: Endpoint
    private let target: Endpoint
    private var task: Task<Void,Never>?
    private(set) var alignment: CTLevelAlignment?
    private var moving = false

    private init?(_ viewer: ViewerController, _ other: ViewerController) {
        guard let a = Endpoint(viewer), let b = Endpoint(other), a.identity.comparable(to: b.identity) else { return nil }
        source = a
        target = b
        guard valid else { return nil }
    }

    private var valid: Bool {
        guard source.current(), target.current(), let a = source.viewer, let b = target.viewer,
              a.registeredViewer() == nil, b.registeredViewer() == nil,
              a.blending() == nil, b.blending() == nil,
              !a.registration.hasDecision(for: b),
              !b.registration.hasDecision(for: a) else { return false }
        return true
    }

    static func active(_ viewer: ViewerController) -> Bool {
        guard let session = session(viewer) else { return false }
        guard session.valid else { session.cancel(); return false }
        return true
    }

    /// For each image of `viewer`, the image of `other` at its level, when
    /// the two are aligned by anatomy; nil otherwise.
    static func levels(of viewer: ViewerController, in other: ViewerController) -> [Int?]? {
        guard active(viewer), let session = session(viewer), let alignment = session.alignment else { return nil }
        if session.source.viewer === viewer && session.target.viewer === other { return alignment.forward }
        if session.target.viewer === viewer && session.source.viewer === other { return alignment.reverse }
        return nil
    }

    private func cancel() {
        task?.cancel()
        task = nil
        for viewer in [source.viewer,target.viewer].compactMap({$0}) where Self.session(viewer) === self {
            objc_setAssociatedObject(viewer, &Self.key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }

    private static func refusal(_ viewer: ViewerController) {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Anatomical CT synchronization unavailable", comment: "")
        alert.informativeText = NSLocalizedString("Check patient identity, acquisition planes, registration and shared anatomy. For manual alignment, select corresponding slices and use Sync.", comment: "")
        if let window = viewer.window, window.attachedSheet == nil { alert.beginSheetModal(for: window) }
    }

    static func toggle(_ viewer: ViewerController) {
        if let current = session(viewer) { current.cancel(); return }
        let choices = (ViewerController.getDisplayed2DViewers() ?? []).compactMap { other -> ViewerAnatomicalSync? in
            guard let other = other as? ViewerController, other !== viewer, !active(other) else { return nil }
            return ViewerAnatomicalSync(viewer,other)
        }
        guard !choices.isEmpty else { refusal(viewer); return }
        var chosen = choices[0]
        if choices.count > 1 {
            let picker = NSPopUpButton(frame: NSRect(x: 0,y: 0,width: 340,height: 26))
            for (i,item) in choices.enumerated() {
                picker.addItem(withTitle: "\(i+1) • " + (item.target.viewer?.window?.title ?? "CT"))
            }
            let dialog = NSAlert()
            dialog.messageText = NSLocalizedString("Synchronize CT by anatomy", comment: "")
            dialog.accessoryView = picker
            dialog.addButton(withTitle: NSLocalizedString("Sync", comment: ""))
            dialog.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
            guard dialog.runModal() == .alertFirstButtonReturn, choices.indices.contains(picker.indexOfSelectedItem) else { return }
            chosen = choices[picker.indexOfSelectedItem]
        }
        guard chosen.valid, let other = chosen.target.viewer else { return }
        for owner in [viewer,other] {
            objc_setAssociatedObject(owner, &key, chosen, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        chosen.task = Task { [weak chosen] in
            guard let chosen else { return }
            await chosen.estimate()
        }
    }

    private func estimate() async {
        defer { task = nil }
        guard let left = await source.snapshot(), let right = await target.snapshot() else {
            if !Task.isCancelled, let viewer = source.viewer, valid { Self.refusal(viewer) }
            cancel()
            return
        }
        let worker = Task.detached(priority: .userInitiated) { CTLevelAlignment.estimate(left, right) }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, valid, let viewer = source.viewer else { cancel(); return }
        guard let result else { cancel(); Self.refusal(viewer); return }
        alignment = result
        if let destination = target.viewer?.imageView(), let start = viewer.imageView() {
            _ = move(to: destination, from: start)
        }
    }

    /// Consumes messages only between this pair. At either end of a partial
    /// overlap the other viewer stays put, even if relative sync would wrap.
    func move(to view: DCMView, from other: DCMView) -> Bool {
        guard let alignment else { return false }
        guard valid else { cancel(); return false }
        let forward = source.viewer?.imageView() === other && target.viewer?.imageView() === view
        let reverse = target.viewer?.imageView() === other && source.viewer?.imageView() === view
        guard forward || reverse else { return false }
        let origin = forward ? source : target, end = forward ? target : source
        let map = forward ? alignment.forward : alignment.reverse
        guard !moving, map.indices.contains(other.curImage), let index = map[other.curImage] else { return true }
        guard let pix = other.curDCM, ObjectIdentifier(pix) == origin.pixels[other.curImage],
              let list = end.viewer?.pixList(end.identity.phase), let destination = list[index] as? DCMPix,
              ObjectIdentifier(destination) == end.pixels[index] else { cancel(); return true }
        if index != view.curImage {
            moving = true
            defer { moving = false }
            view.setIndex(index)
            end.viewer?.adjustSlider()
        }
        return true
    }
}
