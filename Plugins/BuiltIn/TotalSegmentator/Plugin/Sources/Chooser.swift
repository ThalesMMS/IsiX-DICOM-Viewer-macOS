//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// MLX runs only on Apple silicon: the x86_64 slice of the plug-in leaves this out (TotalSegmentatorPlugin).
#if arch(arm64)
import AppKit
import TotalSegmentatorPluginEngine

/// Asks which resolution to run, says what it downloads, and starts nothing until the user clicks.
@MainActor
final class Chooser: NSObject {
    enum Answer {
        case run(TaskPlan)
        case licenses
        case cancel
    }

    private let plans: [TaskPlan]
    private let library: ModelLibrary
    private let alert = NSAlert()
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let catalog = NSTextField(wrappingLabelWithString: "")
    private let classes = NSTextView.scrollableTextView()

    init(plans: [TaskPlan], library: ModelLibrary) {
        self.plans = plans
        self.library = library
        super.init()
        alert.messageText = L("TotalSegmentator (experimental)")
        alert.addButton(withTitle: L("Segment"))
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: L("Licenses and Models…"))
        popup.autoenablesItems = false
        for plan in plans {
            popup.addItem(withTitle: Self.title(of: plan))
        }
        let first = plans.firstIndex { $0.isAvailable } ?? 0
        popup.selectItem(at: first)
        popup.target = self
        popup.action = #selector(choose(_:))

        let label = NSTextField(labelWithString: L("Task"))
        let row = NSStackView(views: [label, popup])
        row.orientation = .horizontal
        row.spacing = 8
        let notes = NSTextField(wrappingLabelWithString: plans.first?.task == "total_mr"
            ? L("Ventricle, head muscle and abdominal muscle tasks require a CT series.")
            : L("Whole-body CT groups the brain into one label. Ventricle parts are separate. Other internal brain structures and thigh and shoulder muscles require a separate license."))
        let width: CGFloat = 416
        for field in [catalog, status, notes] {
            field.preferredMaxLayoutWidth = width
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            field.textColor = .secondaryLabelColor
        }
        classes.widthAnchor.constraint(equalToConstant: width).isActive = true
        classes.heightAnchor.constraint(equalToConstant: 136).isActive = true
        if let text = classes.documentView as? NSTextView {
            text.isEditable = false
            text.isRichText = false
            text.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            text.textContainerInset = NSSize(width: 6, height: 4)
            text.setAccessibilityLabel(L("Structures"))
        }
        let stack = NSStackView(views: [row, catalog, classes, notes, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: width, height: 316)
        alert.accessoryView = stack
        update()
    }

    func run() -> Answer {
        alert.layout()
        switch alert.runModal() {
        case .alertFirstButtonReturn where plans.indices.contains(popup.indexOfSelectedItem) && plans[popup.indexOfSelectedItem].isAvailable:
            return .run(plans[popup.indexOfSelectedItem])
        case .alertThirdButtonReturn: return .licenses
        default: return .cancel
        }
    }

    @objc private func choose(_ sender: Any?) {
        update()
    }

    private func update() {
        guard plans.indices.contains(popup.indexOfSelectedItem) else {
            alert.buttons[0].isEnabled = false
            return
        }
        let plan = plans[popup.indexOfSelectedItem]
        guard let record = library.catalog.record(plan.task) else {
            alert.buttons[0].isEnabled = false
            return
        }
        let ids = plan.datasets.map { String($0) }.joined(separator: ", ")
        let installed = plan.datasets.filter { plan.installed[$0] != nil }.count
        catalog.stringValue = L("%@ · 3D · TotalSegmentator %@ · Models %@ (%d of %d installed)",
                                record.modality.rawValue, library.upstreamVersion, ids, installed, plan.datasets.count)
        if let bytes = SeriesPlan.storageBytes(of: plan, library: library) {
            catalog.stringValue += " · " + L("%@ on disk", size(bytes))
        }
        if let text = classes.documentView as? NSTextView {
            text.string = record.labels.keys.sorted().compactMap { value in
                record.labels[value].map { "\(value)   " + $0.replacingOccurrences(of: "_", with: " ") }
            }.joined(separator: "\n")
            text.scrollToBeginningOfDocument(nil)
        }
        alert.informativeText = L("Structures in this task: %d. This Mac processes the images, displays a mask and saves a segmentation series. For research only.",
                                  library.structureCount(of: plan.task))
        let button = alert.buttons[0]
        button.isEnabled = plan.isAvailable
        if !plan.isAvailable {
            button.title = L("Segment")
            status.stringValue = plan.unsupportedReason.map { L("This resolution does not run: %@", $0) }
                ?? L("The model of this resolution is not offered for download yet.")
        } else if plan.needsDownload {
            button.title = L("Download %@ and Segment", size(plan.downloadBytes))
            status.stringValue = L("Downloads %@ of models from github.com/ThalesMMS/TotalSegmentator-MLX, once: they then stay on this Mac. The images never leave it.",
                                   size(plan.downloadBytes))
        } else {
            button.title = L("Segment")
            status.stringValue = L("The models are on this Mac. The images never leave it.")
        }
    }

    static func title(of plan: TaskPlan) -> String {
        if plan.task != "total" { return L(plan.task) }
        let count = plan.datasets.count
        return switch plan.profile {
        case .standard: count == 1 ? L("Standard: %@ mm, one model", number(1.5))
                                   : L("Standard: %@ mm, %d models", number(1.5), count)
        case .fast: count == 1 ? L("Fast: %@ mm, one model", number(3)) : L("Fast: %@ mm, %d models", number(3), count)
        }
    }
}

#endif
