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
import IsiXSegmentation

/// Controls belonging to the review of a vertebral body layer. An accepted
/// mask is independent of the reader's decision on the compression proposal.
@MainActor
final class ViewerVertebralReview {
    private var levelReview: SpineLevels?
    private var corrections = [String:String]()
    private var revision = UUID()
    private var offer: UUID?
    let decision = NSPopUpButton()
    let next = NSButton(title: NSLocalizedString("Next candidate", comment: "Spine"), target: nil, action: nil)
    let draft = NSButton(title: NSLocalizedString("Review in draft…", comment: "Spine"), target: nil, action: nil)

    init(context: MaskLayer?) {
        levelReview = context.flatMap { SpineLevelsWindow.activeLevels(for: $0) }
        decision.addItems(withTitles: [NSLocalizedString("Not reviewed", comment: "Spine"),
                                      NSLocalizedString("Retain suggestion", comment: "Spine"),
                                      NSLocalizedString("Dismiss suggestion", comment: "Spine")])
        draft.isEnabled = false
        decision.isEnabled = false
        next.isEnabled = false
    }

    var choice: AnatomyMaskReview.CompressionDecision? {
        switch decision.indexOfSelectedItem {
        case 1: .retain
        case 2: .dismiss
        default: nil
        }
    }

    func select(_ piece: AnatomyMaskReview.Piece?) {
        decision.isEnabled = piece?.compression == .candidate
        decision.selectItem(at: piece?.decision == .retain ? 1 : piece?.decision == .dismiss ? 2 : 0)
    }

    func update(_ model: AnatomyMaskReview, busy: Bool) {
        draft.isEnabled = !busy && offer == nil && !model.retainedCandidates.isEmpty
        next.isEnabled = !busy && model.nextCandidate(after: -1) != nil
    }

    /// Keep the edit even if the levels window closes in the same event.
    /// Invalidate pending text before it can be appended to the draft.
    func updateLevels(_ levels: SpineLevels) {
        levelReview = levels
        if numberingChanged { revision = UUID() }
    }

    var numberingChanged: Bool {
        (levelReview?.thoracolumbarCorrections ?? [:]) != corrections
    }

    func assess(_ review: inout AnatomyMaskReview, masks: ViewerMaskLayers) throws {
        revision = UUID()
        let source = review.source
        if let levelReview {
            try review.applyLevels(levelReview)
            corrections = levelReview.thoracolumbarCorrections
        }
        let plane = review.plane
        // Cache only during synchronous access on the viewer's main actor.
        // The owner of each buffer remains alive for the entire traversal.
        let laid = masks.navigationImages(layer: source)
        var frames = [Int: (DCMPix, UnsafeBufferPointer<Float>)]()
        try review.assessCompression { index in
            let z = index / plane
            if frames[z] == nil {
                guard let laid, let frame = ViewerMaskLayers.samples(of: laid.images[z], layer: source, calibrated: true)
                else { return nil }
                frames[z] = frame
            }
            return frames[z]?.1[index % plane]
        }
    }

    func status(_ piece: AnatomyMaskReview.Piece) -> String {
        switch piece.compression {
        case .candidate:
            let candidate = NSLocalizedString("Possible compression", comment: "Spine")
            if piece.decision == .dismiss { return "× " + candidate }
            return (piece.decision == .retain ? "✓ " : "◆ ") + candidate
        case .noCandidate: return NSLocalizedString("No suggestion", comment: "Spine")
        case .incomplete: return NSLocalizedString("Partial coverage", comment: "Masks")
        case .numbering: return NSLocalizedString("Uncertain level", comment: "Masks")
        case .metal: return NSLocalizedString("Check for metal", comment: "Spine")
        case .unstable: return NSLocalizedString("Unclear endplates", comment: "Masks")
        case .context: return NSLocalizedString("No reliable adjacent level", comment: "Spine")
        case .missingCT: return NSLocalizedString("Missing or uncalibrated CT data", comment: "Spine")
        case nil: return NSLocalizedString("Not measurable", comment: "Masks")
        }
    }

    func totals(_ model: AnatomyMaskReview) -> String {
        let suggestions = model.pieces.filter { $0.compression == .candidate && $0.decision != .dismiss }
        let evaluated = model.pieces.filter { $0.compression == .candidate || $0.compression == .noCandidate }
        let coverage = NSLocalizedString("Evaluated", comment: "Spine")
        let count = NSLocalizedString("Possible compression", comment: "Spine")
        let total = evaluated.isEmpty ? "—" : String(suggestions.count)
        return "\(coverage) \(evaluated.count)/\(model.pieces.count) · \(count) \(total) · " + VertebralCompression.version
    }

    /// The viewer numbers its images from the other end: a draft offered with
    /// the former numbers is not appended any more.
    func numbersChanged() { revision = UUID() }

    func present(_ model: AnatomyMaskReview, masks: ViewerMaskLayers, valid: @escaping @MainActor () -> Bool,
                 finished: @escaping @MainActor (Bool?) -> Void) -> Bool {
        let key = model.source.key
        guard !model.retainedCandidates.isEmpty, offer == nil else { return false }
        let text = model.draftLines(finding: NSLocalizedString("Possible compression", comment: "Spine"),
                                    sliceTitle: NSLocalizedString("Slice", comment: ""),
                                    instanceTitle: NSLocalizedString("Instance Number", comment: "")) { slice in
            (ShownSliceNumber.text(masks.shownNumber(ofSlice: slice, of: model.source)),
             masks.instanceNumber(ofSlice: slice, of: model.source).map(String.init))
        }
        let header = NSLocalizedString("Reviewed", comment: "Masks") + " · " +
            NSLocalizedString("Vertebral morphometry", comment: "Masks") + " · " +
            VertebralCompression.version + " · " + NSLocalizedString("Phase", comment: "") + " \(key.phase + 1)"
        let token = UUID(), current = revision
        offer = token
        let opened = IsiXPluginHost.shared.presentReportDraft(
            studyUID: key.studyInstanceUID, seriesUID: key.seriesInstanceUID,
            revision: current, operation: token, text: ([header] + text).joined(separator: "\n"),
            isCurrent: { [weak self] in
                self?.revision == current && self?.offer == token && valid()
            }, completion: { [weak self] answer in
                guard self?.offer == token else { return }
                self?.offer = nil
                finished(answer)
            })
        if !opened { offer = nil }
        return opened
    }
}
