/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit
import IsiXPreferences
import IsiXROI

/// The checks of each ROI: shown, locked, selectable.
private enum ROIManagerCheck: String {
    case visible, locked, selectable
}

/// The comments of the inspector. Empty for ROIs of different comments, it
/// says so in the place of the text, as the placeholder of a text field.
private final class ROICommentsTextView: NSTextView {
    var placeholder = "" {
        didSet {
            setAccessibilityPlaceholderValue(placeholder.isEmpty ? nil : placeholder)
            needsDisplay = true
        }
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let origin = NSPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0), y: textContainerOrigin.y)
        (placeholder as NSString).draw(at: origin, withAttributes: [
            .font: font ?? .systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.placeholderTextColor])
    }
}

/// The content of the window. Command-Delete deletes the selected ROIs, as
/// Delete does in the list. The windows are asked about the key before the
/// menu bar, where it is Delete All ROIs in this Series: left to the menu, it
/// took every ROI of the viewer behind. While a name, a comment or the filter
/// is typed, it is the text's.
final class ROIManagerContentView: NSView {
    var deleteSelection: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let window, window.isKeyWindow, TextEditingMenuKeys.isCommandDelete(event), !TextEditingMenuKeys.isEditingText(in: window) else {
            return super.performKeyEquivalent(with: event)
        }
        deleteSelection?()
        return true
    }
}

/// Window Controller for ROI management
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// <Horos/ROIManagerController.h> are those of the former class.
///
/// As before, the controller owns itself while its window is open: code that
/// makes one does not release it, and -windowWillClose: autoreleases it.
///
/// The window lists the ROIs of the slice on screen or of the whole series,
/// grouped by name (ROIManagerModel), filtered by text and by state, with an
/// inspector for the selected ROIs on the right. It reads the viewer only
/// when it is visible, and once for a burst of changes: a reslice or a plugin
/// import changes thousands of ROIs. Volumes are computed off the main thread
/// and areas are kept per ROI until it changes.
@objc(ROIManagerController)
public final class ROIManagerController: NSWindowController, NSOutlineViewDataSource, NSOutlineViewDelegate,
                                         NSMenuDelegate, NSTextViewDelegate, NSTextFieldDelegate {
    /// Not retained, as before. `unowned(unsafe)` and not `weak`: the viewer
    /// is compared by identity with the object of its close notification.
    private unowned(unsafe) var viewer: ViewerController?
    /// The xib's table; the window shows `outline` in its place.
    @IBOutlet var tableView: NSTableView!
    /// YES from -windowWillClose: on, as the flag of OSIWindowController: the
    /// lookups by nib name that reuse this window skip it, since its
    /// -windowWillClose: autoreleased it.
    @objc(windowWillClose) public private(set) var closing = false

    static let scopeDefaultsKey = ViewerPreferences.roiManagerScope.name

    private var outline: NSOutlineView!
    private var scopeControl: NSSegmentedControl!
    private var selectedOnlyButton: NSButton!
    private var visibleOnlyButton: NSButton!
    private var lockedOnlyButton: NSButton!
    private var groupButton: NSButton!
    private var searchField: NSSearchField!
    private var summaryLabel: NSTextField!
    private var split: NSSplitView!
    private var inspector: NSView!
    private var inspectorTitle: NSTextField!
    private var nameField: NSTextField!
    /// The ROIs the name field was last filled for, and the name it was given.
    private var nameShown: (rois: Set<ObjectIdentifier>, text: String) = ([], "")
    private var colorWell: NSColorWell!
    private var opacitySlider: NSSlider!
    private var thicknessSlider: NSSlider!
    private var visibleCheck: NSButton!
    private var lockedCheck: NSButton!
    private var selectableCheck: NSButton!
    private var commentsView: ROICommentsTextView!
    /// What was typed in it and is not in the ROIs yet.
    private var commentEdit = ROICommentEdit<ROI>()
    /// The undo steps of the edits made here.
    private let undoSteps = ROIEditSteps()
    private var infoButton: NSButton!

    private var items: [AnyObject] = []
    private var scope = ROIManagerScope.slice
    private var filter = ROIManagerFilter()
    private var groupByName = true
    private var expandedNames = Set<String>()
    private let coalescer = ROIManagerCoalescer()
    private var syncingSelection = false
    /// The selected ROIs in the order they were selected, the first first:
    /// the ratio of two Lengths divides the first by the second.
    private var selectionSequence: [ObjectIdentifier] = []
    /// A ROI the viewer selected, to show once the list is rebuilt.
    private weak var revealROI: ROI?
    /// cm² of each ROI, until it changes.
    private let areas = NSMapTable<ROI, NSNumber>.weakToStrongObjects()
    /// Volume and dimensions always refer to the same snapshot of a group.
    private var measurements: [String: ROIGroupMeasurements] = [:]
    private var measurementTask: Task<Void, Never>?
    private var volumeGeneration = 0
    private var listedMovie: Int16?
    /// The title of the nib, before the series listed.
    private var nibTitle = ""

    /// The texts of the nib come from the catalog in a language that has no
    /// copy of it.
    public override func loadWindow() {
        if !loadWindowReadingCatalog() { super.loadWindow() }
    }

    /// Overridden so that -initWithWindowNibName: is inherited, unchanged.
    public override init(window: NSWindow?) {
        super.init(window: window)
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    /// Default initializer
    @objc(initWithViewer:)
    public convenience init(viewer v: ViewerController!) {
        self.init(windowNibName: "ROIManager")
        viewer = nil
        scope = ROIManagerScope(rawValue: PreferencesSource.process.preferences[ViewerPreferences.roiManagerScope]) ?? .slice

        window?.setFrameAutosaveName("ROIManagerWindow")

        // register to notification
        let nc = NotificationCenter.default
        nc.addObserver(self,
                       selector: #selector(CloseViewerNotification(_:)),
                       name: NSNotification.Name.OsirixCloseViewer,
                       object: nil)
        nc.addObserver(self,
                       selector: #selector(roiListModification(_:)),
                       name: NSNotification.Name.OsirixROIChange,
                       object: nil)
        nc.addObserver(self, selector: #selector(roiListModification(_:)),
                       name: NSNotification.Name.OsirixRecomputeROI, object: nil)
        nc.addObserver(self,
                       selector: #selector(fireUpdate(_:)),
                       name: NSNotification.Name.OsirixRemoveROI,
                       object: nil)
        nc.addObserver(self,
                       selector: #selector(currentImageChanged(_:)),
                       name: NSNotification.Name.OsirixDCMUpdateCurrentImage,
                       object: nil)
        nc.addObserver(self,
                       selector: #selector(roiSelected(_:)),
                       name: NSNotification.Name.OsirixROISelected,
                       object: nil)
        nc.addObserver(self,
                       selector: #selector(windowOcclusionChanged(_:)),
                       name: NSWindow.didChangeOcclusionStateNotification,
                       object: window)

        viewer = v

        fireUpdate(nil)
    }

    // MARK: - Window

    /// Lists the ROIs of `other`, which asked for the window: there is one for
    /// all the viewers. What is being typed goes to the ROIs it was typed for,
    /// in the viewer listed until now. Asked again by that viewer, nothing
    /// changes: its selection and the comment being typed stay.
    func list(_ other: ViewerController) {
        guard other !== viewer, !closing else { return }
        // Ends the editing of a name, in the list or in the inspector.
        window?.makeFirstResponder(nil)
        storeComments()
        syncingSelection = true
        outline?.deselectAll(nil)
        syncingSelection = false
        selectionSequence.removeAll()
        revealROI = nil
        areas.removeAllObjects()
        viewer = other
        rebuild()
    }

    /// The series listed, which the names of its ROIs do not tell from another's.
    private func updateTitle() {
        guard let viewer else { return }
        let title = [nibTitle, ViewerROINames.seriesTitle(of: viewer)].filter { !$0.isEmpty }.joined(separator: " - ")
        if window?.title != title { window?.title = title }
    }

    public override func windowDidLoad() {
        super.windowDidLoad()
        guard let window else { return }
        nibTitle = window.title
        window.minSize = NSSize(width: 640, height: 320)
        // The nib holds the window at 800 points at the most, the size of the table it showed: the window could
        // not be made as wide as the list and its inspector, and a saved frame came back cut to 800.
        window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        if window.frame.width < 640 || window.frame.height < 320 {
            // Leave room for the three diameters beside the volume and the inspector.
            window.setContentSize(NSSize(width: 1136, height: 460))
        }
        buildContent(in: window)
    }

    private func button(_ title: String, _ action: Selector, toggle: Bool = false) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        if toggle {
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .accessoryBarAction
        }
        return button
    }

    private func buildContent(in window: NSWindow) {
        let content = ROIManagerContentView(frame: window.contentView?.bounds ?? .zero)
        content.deleteSelection = { [weak self] in self?.deleteROI(nil) }
        window.contentView = content

        scopeControl = NSSegmentedControl(labels: [NSLocalizedString("This Slice", comment: "ROI Manager: list the ROIs of the image on screen"),
                                                   NSLocalizedString("Series", comment: "ROI Manager: list the ROIs of every image")],
                                          trackingMode: .selectOne, target: self, action: #selector(scopeChanged(_:)))
        scopeControl.controlSize = .small
        scopeControl.selectedSegment = scope.rawValue
        selectedOnlyButton = button(NSLocalizedString("Selected", comment: "ROI Manager filter"), #selector(filterChanged(_:)), toggle: true)
        visibleOnlyButton = button(NSLocalizedString("Visible", comment: "ROI Manager filter"), #selector(filterChanged(_:)), toggle: true)
        lockedOnlyButton = button(NSLocalizedString("Locked", comment: "ROI Manager filter"), #selector(filterChanged(_:)), toggle: true)
        groupButton = button(NSLocalizedString("Group by Name", comment: "ROI Manager"), #selector(filterChanged(_:)), toggle: true)
        groupButton.state = .on
        searchField = NSSearchField()
        searchField.controlSize = .small
        searchField.placeholderString = NSLocalizedString("Filter by name", comment: "ROI Manager")
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(filterChanged(_:))
        searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        let top = NSStackView(views: [scopeControl, selectedOnlyButton, visibleOnlyButton, lockedOnlyButton, groupButton, searchField])
        top.spacing = 6
        top.setHuggingPriority(.defaultLow, for: .horizontal)

        outline = NSOutlineView()
        outline.headerView = NSTableHeaderView()
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = true
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        // A table made in code has 17 points between its columns, and the outline was 801 points wide for the
        // 650 of its columns: it has the 3 points of the tables of the nibs.
        outline.intercellSpacing = NSSize(width: 3, height: 2)
        func column(_ id: String, _ title: String, _ width: CGFloat, cell: NSCell? = nil) -> NSTableColumn {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = min(width, 20)
            if let cell { column.dataCell = cell }
            outline.addTableColumn(column)
            return column
        }
        let swatch = NSImageCell()
        swatch.imageScaling = .scaleNone
        _ = column("color", "", 18, cell: swatch)
        let name = column("name", NSLocalizedString("Name", comment: ""), 184)
        (name.dataCell as? NSTextFieldCell)?.lineBreakMode = .byTruncatingTail
        name.isEditable = true
        name.minWidth = 80
        outline.outlineTableColumn = name
        _ = column("slice", NSLocalizedString("Slice", comment: "ROI Manager column"), 70)
        _ = column("count", "#", 40)
        // Room for a volume and its mark of incomplete.
        let measure = column("measure", NSLocalizedString("Measure", comment: "ROI Manager column: area of a ROI, volume of a group"), 146)
        (measure.dataCell as? NSTextFieldCell)?.lineBreakMode = .byTruncatingTail
        _ = column("scaleSource", NSLocalizedString("Scale source", comment: "Origin of a measured distance or area"), 138)
        let diameters = column("diameters", NSLocalizedString("3D diameters (mm)", comment: "ROI Manager column"), 174)
        diameters.headerToolTip = NSLocalizedString("Longest 3D distance × maximum width perpendicular to it × thickness perpendicular to both.", comment: "ROI Manager diameters")
        diameters.headerCell.alignment = .center
        diameters.minWidth = 154
        if let cell = diameters.dataCell as? NSTextFieldCell {
            cell.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            cell.alignment = .center
        }
        for (check, title) in [(ROIManagerCheck.visible, NSLocalizedString("Visible", comment: "")),
                               (.locked, NSLocalizedString("Locked", comment: "")),
                               (.selectable, NSLocalizedString("Selectable", comment: ""))] {
            let cell = NSButtonCell()
            cell.setButtonType(.switch)
            cell.allowsMixedState = true
            cell.title = ""
            cell.controlSize = .small
            let c = column(check.rawValue, title, 64, cell: cell)
            c.headerCell.alignment = .center
        }
        // The outline reads the widths and the order the user left its columns in when it is given the name
        // they are saved under, and only the columns it has then: named before it had any, it saved them and
        // never read them again.
        outline.autosaveName = "ROIManagerOutline"
        outline.autosaveTableColumns = true
        // The widths above are those of the English headers, and the saved ones were left under the headers of
        // the language of that day: a longer header, "Заблокирована" in the 64 points of "Locked", takes the
        // room it needs from the columns that have some to spare, and no column can be made narrower than its
        // header after that.
        PaneFit.fitColumns(of: outline)
        for column in outline.tableColumns where !column.title.isEmpty {
            column.minWidth = max(column.minWidth, ceil(column.headerCell.cellSize.width))
        }
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(goToSlice(_:))
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        tableView = outline
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .noBorder

        inspector = buildInspector()
        split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(scroll)
        split.addArrangedSubview(inspector)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 1)
        split.autosaveName = "ROIManagerSplit"

        let remove = NSButton(image: NSImage(named: NSImage.removeTemplateName)!, target: self, action: #selector(deleteROI(_:)))
        remove.bezelStyle = .smallSquare
        remove.toolTip = NSLocalizedString("Delete the selected ROIs", comment: "ROI Manager")
        let export = button(NSLocalizedString("Export CSV…", comment: "ROI Manager: export the ROIs of the series as CSV"), #selector(saveCSV(_:)))
        let inspectorToggle = NSButton(image: NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: NSLocalizedString("Inspector", comment: "")) ?? NSImage(),
                                       target: self, action: #selector(toggleInspector(_:)))
        inspectorToggle.bezelStyle = .smallSquare
        inspectorToggle.toolTip = NSLocalizedString("Show or hide the inspector", comment: "ROI Manager")
        summaryLabel = NSTextField(labelWithString: "")
        summaryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bottom = NSStackView(views: [remove, export, summaryLabel, inspectorToggle])
        bottom.spacing = 8
        bottom.setCustomSpacing(4, after: remove)

        for view in [top, split, bottom] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            top.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -10),
            split.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottom.topAnchor.constraint(equalTo: split.bottomAnchor, constant: 6),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -6),
            inspector.widthAnchor.constraint(greaterThanOrEqualToConstant: 230),
            scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
        ])
        updateInspector()
    }

    private func buildInspector() -> NSView {
        inspectorTitle = NSTextField(labelWithString: "")
        inspectorTitle.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        inspectorTitle.lineBreakMode = .byTruncatingTail
        nameField = NSTextField(string: "")
        nameField.placeholderString = NSLocalizedString("Name", comment: "")
        nameField.target = self
        nameField.action = #selector(nameEdited(_:))
        colorWell = NSColorWell(frame: NSRect(x: 0, y: 0, width: 44, height: 24))
        colorWell.target = self
        colorWell.action = #selector(colorChanged(_:))
        opacitySlider = NSSlider(value: 1, minValue: 0.05, maxValue: 1, target: self, action: #selector(opacityChanged(_:)))
        opacitySlider.controlSize = .small
        thicknessSlider = NSSlider(value: 2, minValue: 1, maxValue: 20, target: self, action: #selector(thicknessChanged(_:)))
        thicknessSlider.controlSize = .small
        func check(_ title: String, _ action: Selector) -> NSButton {
            let button = NSButton(checkboxWithTitle: title, target: self, action: action)
            button.allowsMixedState = true
            return button
        }
        visibleCheck = check(NSLocalizedString("Visible", comment: ""), #selector(inspectorCheckChanged(_:)))
        lockedCheck = check(NSLocalizedString("Locked", comment: ""), #selector(inspectorCheckChanged(_:)))
        selectableCheck = check(NSLocalizedString("Selectable", comment: ""), #selector(inspectorCheckChanged(_:)))
        commentsView = ROICommentsTextView()
        commentsView.isRichText = false
        commentsView.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        commentsView.delegate = self
        let comments = NSScrollView()
        comments.documentView = commentsView
        comments.hasVerticalScroller = true
        comments.borderType = .bezelBorder
        commentsView.autoresizingMask = [.width]
        comments.heightAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
        infoButton = NSButton(title: NSLocalizedString("Full Info…", comment: "ROI Manager: open the ROI window"), target: self, action: #selector(showInfo(_:)))
        infoButton.controlSize = .small

        func row(_ label: String, _ control: NSView) -> NSView {
            let text = NSTextField(labelWithString: label)
            text.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            text.alignment = .right
            text.widthAnchor.constraint(equalToConstant: 70).isActive = true
            let stack = NSStackView(views: [text, control])
            stack.spacing = 6
            return stack
        }
        let stack = NSStackView(views: [
            inspectorTitle,
            row(NSLocalizedString("Name:", comment: ""), nameField),
            row(NSLocalizedString("Color:", comment: ""), colorWell),
            row(NSLocalizedString("Opacity:", comment: ""), opacitySlider),
            row(NSLocalizedString("Thickness:", comment: ""), thicknessSlider),
            visibleCheck, lockedCheck, selectableCheck,
            NSTextField(labelWithString: NSLocalizedString("Comments:", comment: "")),
            comments,
            infoButton,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        stack.setHuggingPriority(.defaultLow, for: .vertical)
        for view in stack.arrangedSubviews where view is NSStackView || view === comments {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20).isActive = true
        }
        return stack
    }

    // MARK: - Reading the viewer

    /// `[[viewer roiList] objectAtIndex: [[viewer imageView] curImage]]`.
    private func currentROIList() -> NSMutableArray? {
        guard let viewer = viewer, let roiList = viewer.roiList() else { return nil }
        return roiList.object(at: Int(viewer.imageView()?.curImage ?? 0)) as? NSMutableArray
    }

    /// The image number the viewer shows for a slice of its lists, from 0:
    /// a series shown flipped counts its images from the other end.
    private func displayed(_ slice: Int) -> Int {
        guard let viewer, viewer.imageView()?.flippedData == true else { return slice }
        return Int(viewer.getNumberOfImages()) - 1 - slice
    }

    /// Shows a slice of the viewer's lists, the one of a ROI the user chose.
    private func show(slice: Int) {
        guard let viewer else { return }
        ViewerSlices(viewer: viewer).show(index: displayed(slice), movingOthers: true)
    }

    private func slices() -> [[AnyObject]] {
        guard let roiList = viewer?.roiList() else { return [] }
        return (0..<roiList.count).map { (roiList.object(at: $0) as? NSArray as? [AnyObject]) ?? [] }
    }

    private static let reader = ROIManagerReader(
        name: { ($0 as? ROI)?.name ?? "" },
        hidden: { ($0 as? ROI)?.hidden ?? false },
        locked: { ($0 as? ROI)?.locked ?? false },
        selected: { roi in
            let mode = (roi as? ROI)?.roImode ?? 0
            return mode == Int(ROI_selected) || mode == Int(ROI_selectedModify) || mode == Int(ROI_drawing)
        },
        unnamed: { ROIObjectJoin.isUnnamed($0) })

    /// Changes come in bursts: one rebuild for each, and none while hidden.
    private func scheduleRebuild() {
        guard coalescer.changed(visible: window?.isVisible == true) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.coalescer.fired()
                self.rebuild()
            }
        }
    }

    private func rebuild() {
        guard let outline, viewer != nil, !closing else { return }
        coalescer.rebuilt()
        measurementTask?.cancel()
        volumeGeneration += 1
        listedMovie = viewer?.curMovieIndex()
        updateTitle()
        measurements.removeAll(keepingCapacity: true)
        let selected = Set(selectedROIs().map(ObjectIdentifier.init))
        let current = Int(viewer?.imageView()?.curImage ?? 0)
        items = ROIManagerModel.items(slices: slices(), currentSlice: current, scope: scope, filter: filter,
                                      groupByName: groupByName, reader: Self.reader)
        syncingSelection = true
        outline.reloadData()
        for case let group as ROIManagerGroup in items where expandedNames.contains(group.name) {
            outline.expandItem(group)
        }
        var rows = IndexSet()
        for row in 0..<outline.numberOfRows {
            if let group = outline.item(atRow: row) as? ROIManagerGroup, !outline.isItemExpanded(group),
               group.rows.allSatisfy({ selected.contains(ObjectIdentifier($0.roi)) }) {
                rows.insert(row)
            }
            if let item = outline.item(atRow: row) as? ROIManagerRow, let roi = item.roi as? ROI,
               selected.contains(ObjectIdentifier(roi)) || roi === revealROI {
                rows.insert(row)
            }
        }
        if let reveal = revealROI, !rows.contains(where: { (outline.item(atRow: $0) as? ROIManagerRow)?.roi === reveal }) {
            for case let group as ROIManagerGroup in items where group.rows.contains(where: { $0.roi === reveal }) {
                outline.expandItem(group)
                expandedNames.insert(group.name)
            }
            for row in 0..<outline.numberOfRows where (outline.item(atRow: row) as? ROIManagerRow)?.roi === reveal { rows.insert(row) }
        }
        outline.selectRowIndexes(rows, byExtendingSelection: false)
        if revealROI != nil, let first = rows.first { outline.scrollRowToVisible(first) }
        revealROI = nil
        syncingSelection = false
        let all = ROIManagerModel.rows(of: items)
        let groups = items.filter { $0 is ROIManagerGroup }.count
        summaryLabel.stringValue = String(format: NSLocalizedString("ROIs (%ld) · Groups (%ld)", comment: "ROI Manager footer"), all.count, groups)
        updateInspector()
        computeVolumes()
    }

    /// Snapshot the current list before measuring it off the main thread.
    private func computeVolumes() {
        let generation = volumeGeneration
        guard let images = viewer?.pixList() as? [DCMPix] else { return }
        var jobs: [String: [ROIGroupSlice]] = [:]
        for case let group as ROIManagerGroup in items where group.sliceCount >= 2 {
            var bySlice: [Int: [ROI]] = [:]
            for row in group.rows {
                guard let roi = row.roi as? ROI, roi.isValidForVolume() else { continue }
                bySlice[row.slice, default: []].append(roi)
            }
            jobs[group.name] = ROIGroupSlice.snapshot(bySlice, images: images, areaOf: area(of:))
        }
        guard !jobs.isEmpty else { return }
        let origins = ROIGroupSlice.origins(images)
        let volumeJobs = jobs
        measurementTask = Task.detached(priority: .userInitiated) { [weak self] in
            var results: [String: ROIGroupMeasurements] = [:]
            for (name, slices) in volumeJobs {
                guard !Task.isCancelled else { return }
                results[name] = ROIGroupMeasurements.measure(slices, origins: origins)
            }
            guard !Task.isCancelled else { return }
            await self?.showMeasurements(results, generation: generation)
        }
    }

    private func showMeasurements(_ results: [String: ROIGroupMeasurements], generation: Int) {
        guard !closing, generation == volumeGeneration, let outline else { return }
        measurements = results
        let columns = ["measure", "diameters"].map { outline.column(withIdentifier: NSUserInterfaceItemIdentifier($0)) }
        outline.reloadData(forRowIndexes: IndexSet(0..<outline.numberOfRows), columnIndexes: IndexSet(columns.filter { $0 >= 0 }))
    }

    private func area(of roi: ROI) -> Double {
        guard ROICSVExport.hasArea(typeCode: Int(roi.type.rawValue)) else { return 0 }
        if let area = areas.object(forKey: roi) { return area.doubleValue }
        let area = Double(roi.roiArea())
        areas.setObject(NSNumber(value: area), forKey: roi)
        return area
    }

    // MARK: - The table of the former plug-in SDK

    // The window lists its ROIs in an outline. The data source of the table it
    // had is still answered, for the image the viewer shows: `FormerROIManagerTable`.
    @objc(numberOfRowsInTableView:) public func legacyNumberOfRows(in tableView: NSTableView?) -> Int {
        FormerROIManagerTable(viewer: viewer).count
    }

    @objc(tableView:objectValueForTableColumn:row:) public func legacyTableView(_ tableView: NSTableView?, objectValueFor column: NSTableColumn?, row: Int) -> Any? {
        FormerROIManagerTable(viewer: viewer).value(column: column?.identifier.rawValue, row: row)
    }

    // MARK: - Notifications

    /// Also the action of the timer -fireUpdate: scheduled, which passed the
    /// timer: the parameter is not bridged to Notification.
    @objc(roiListModification:)
    public func roiListModification(_ note: NSNotification!) {
        if let roi = note?.object as? ROI {
            areas.removeObject(forKey: roi)
        } else if note?.object == nil || note?.name == .OsirixRecomputeROI {
            areas.removeAllObjects()
        }
        scheduleRebuild()
    }

    @objc(fireUpdate:)
    public func fireUpdate(_ note: NSNotification!) {
        scheduleRebuild()
    }

    @objc(currentImageChanged:)
    func currentImageChanged(_ note: NSNotification!) {
        // Every viewer posts it, at each image of a cine too: that of another
        // viewer changes nothing here.
        if let view = note?.object as? DCMView, view !== viewer?.imageView(),
           viewer?.imageViews()?.contains(view) != true { return }
        // Every phase owns a different series list, even at the same slice.
        if scope == .slice || listedMovie != viewer?.curMovieIndex() { scheduleRebuild() }
    }

    @objc(roiSelected:)
    func roiSelected(_ note: NSNotification!) {
        guard !syncingSelection else { return }
        if let roi = note?.object as? ROI { revealROI = roi }
        scheduleRebuild()
    }

    @objc(windowOcclusionChanged:)
    func windowOcclusionChanged(_ note: NSNotification!) {
        if window?.occlusionState.contains(.visible) == true && coalescer.dirty { scheduleRebuild() }
    }

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        if coalescer.dirty { scheduleRebuild() }
    }

    // MARK: - Controls

    @objc func scopeChanged(_ sender: Any?) {
        scope = ROIManagerScope(rawValue: scopeControl.selectedSegment) ?? .slice
        PreferencesSource.process.preferences.set(scope.rawValue, for: ViewerPreferences.roiManagerScope)
        rebuild()
    }

    @objc func filterChanged(_ sender: Any?) {
        filter.text = searchField.stringValue
        filter.selectedOnly = selectedOnlyButton.state == .on
        filter.visibleOnly = visibleOnlyButton.state == .on
        filter.lockedOnly = lockedOnlyButton.state == .on
        groupByName = groupButton.state == .on
        rebuild()
    }

    @objc func toggleInspector(_ sender: Any?) {
        inspector.isHidden.toggle()
        split.adjustSubviews()
    }

    // MARK: - Selection

    private func selectedItems() -> [AnyObject] {
        guard let outline else { return [] }
        return outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as AnyObject? }
    }

    private func selectedRows() -> [ROIManagerRow] {
        var seen = Set<ObjectIdentifier>()
        return ROIManagerModel.rows(of: selectedItems()).filter { seen.insert(ObjectIdentifier($0.roi)).inserted }
    }

    private func selectedROIs() -> [ROI] {
        selectedRows().compactMap { $0.roi as? ROI }
    }

    public func outlineViewSelectionDidChange(_ notification: Notification) {
        let now = selectedRows().map { ObjectIdentifier($0.roi) }
        selectionSequence = selectionSequence.filter(now.contains) + now.filter { !selectionSequence.contains($0) }
        // A list being made again passes through selections that are not the
        // user's, and updates the inspector at its end.
        guard !syncingSelection else { return }
        updateInspector()
        guard let viewer, let view = viewer.imageView() else { return }
        let rows = selectedRows()
        guard !rows.isEmpty else { return }
        syncingSelection = true
        defer { syncingSelection = false }
        // One slice chosen: go there, and select its ROIs on it.
        let slices = Set(rows.map(\.slice))
        if slices.count == 1, let slice = slices.first, slice != Int(view.curImage) {
            show(slice: slice)
        }
        let chosen = Set(rows.filter { $0.slice == Int(view.curImage) }.compactMap { ($0.roi as? ROI).map(ObjectIdentifier.init) })
        for case let roi as ROI in (currentROIList() as? [Any]) ?? [] where !roi.hidden {
            roi.roImode = chosen.contains(ObjectIdentifier(roi)) && roi.selectable ? Int(ROI_selected) : Int(ROI_sleep)
        }
        view.setNeedsDisplay(view.bounds)
    }

    public func outlineViewItemDidExpand(_ notification: Notification) {
        if let group = notification.userInfo?["NSObject"] as? ROIManagerGroup { expandedNames.insert(group.name) }
    }

    public func outlineViewItemDidCollapse(_ notification: Notification) {
        if let group = notification.userInfo?["NSObject"] as? ROIManagerGroup { expandedNames.remove(group.name) }
    }

    @objc func goToSlice(_ sender: Any?) {
        guard let outline, outline.clickedRow >= 0 || outline.selectedRow >= 0 else { return }
        let item = outline.item(atRow: outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow)
        let slice = (item as? ROIManagerRow)?.slice ?? (item as? ROIManagerGroup)?.firstSlice
        if let slice { show(slice: slice) }
    }

    // MARK: - Data source

    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return items.count }
        return (item as? ROIManagerGroup)?.rows.count ?? 0
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return items[index] }
        return (item as! ROIManagerGroup).rows[index]
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is ROIManagerGroup
    }

    private func rois(of item: Any?) -> [ROI] {
        if let row = item as? ROIManagerRow { return (row.roi as? ROI).map { [$0] } ?? [] }
        if let group = item as? ROIManagerGroup { return group.rows.compactMap { $0.roi as? ROI } }
        return []
    }

    private static var swatches: [UInt64: NSImage] = [:]

    private func swatch(_ roi: ROI) -> NSImage {
        let rgb = roi.rgbcolor
        let key = UInt64(rgb.red) << 32 | UInt64(rgb.green) << 16 | UInt64(rgb.blue)
        if let image = Self.swatches[key] { return image }
        let color = NSColor(calibratedRed: CGFloat(rgb.red) / 65535, green: CGFloat(rgb.green) / 65535, blue: CGFloat(rgb.blue) / 65535, alpha: 1)
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 2, yRadius: 2).fill()
            return true
        }
        Self.swatches[key] = image
        return image
    }

    private static func areaText(_ cm2: Double) -> String {
        if cm2 <= 0 { return "—" }
        return cm2 < 1 ? String(format: "%.1f mm²", cm2 * 100) : String(format: "%.2f cm²", cm2)
    }

    private func measureText(_ roi: ROI) -> String {
        if let length = roi as? HorosVolumeLengthROI { return LengthPresentation.string(millimetres: length.distanceMM) }
        if roi.type == .tMesure, (roi.points?.count ?? 0) >= 2 {
            let length = Double(roi.mesureLength(nil))
            return roi.hasPhysicalScale ? LengthPresentation.string(centimetres: length)
                : LengthPresentation.string(pixels: length).replacingOccurrences(of: " pix", with: " px")
        }
        if let angle = roi.measuredAngle {
            // With the decimals of its label on the image.
            return angle.isFinite ? String(format: roi.type == .tAngle ? "%.3f°" : "%.2f°", angle) : "—"
        }
        if !roi.hasPhysicalScale, ROICSVExport.hasArea(typeCode: Int(roi.type.rawValue)) {
            return String(format: "%.2f px²", abs(ViewerROICSVExport.pixelArea(of: roi)))
        }
        return Self.areaText(area(of: roi))
    }

    private func checkValue(_ check: ROIManagerCheck, _ roi: ROI) -> Bool {
        switch check {
        case .visible: return !roi.hidden
        case .locked: return roi.locked
        case .selectable: return roi.selectable
        }
    }

    public func outlineView(_ outlineView: NSOutlineView, objectValueFor tableColumn: NSTableColumn?, byItem item: Any?) -> Any? {
        let column = tableColumn?.identifier.rawValue ?? ""
        if let check = ROIManagerCheck(rawValue: column) {
            return NSNumber(value: ROIManagerModel.state(of: rois(of: item).map { checkValue(check, $0) }))
        }
        if let row = item as? ROIManagerRow, let roi = row.roi as? ROI {
            switch column {
            case "color": return swatch(roi)
            case "name": return roi.name
            case "slice": return "\(displayed(row.slice) + 1)"
            case "measure": return measureText(roi)
            case "scaleSource": return roi.measurementScaleLabel
            default: return nil
            }
        }
        if let group = item as? ROIManagerGroup {
            switch column {
            case "color": return (group.rows.first?.roi as? ROI).map(swatch)
            case "name": return group.name
            case "slice":
                let ends = [displayed(group.firstSlice) + 1, displayed(group.lastSlice) + 1].sorted()
                return ends[0] == ends[1] ? "\(ends[0])" : "\(ends[0])–\(ends[1])"
            case "count": return "\(group.rows.count)"
            case "scaleSource":
                let sources = Set(rois(of: item).map(\.measurementScaleLabel).filter { !$0.isEmpty })
                return sources.count == 1 ? sources.first : (sources.isEmpty ? nil : "…")
            case "measure":
                let members = rois(of: item)
                if members.count == 1, let roi = members.first { return measureText(roi) }
                if members.contains(where: { !$0.hasPhysicalScale }) { return "—" }
                if group.sliceCount >= 2 {
                    guard let result = measurements[group.name] else { return "…" }
                    return result.volumeText ?? "—"
                }
                return Self.areaText(group.rows.compactMap { $0.roi as? ROI }.reduce(0) { $0 + area(of: $1) })
            case "diameters":
                guard group.sliceCount >= 2 else { return nil }
                guard let result = measurements[group.name] else { return "…" }
                return result.dimensionsText ?? "—"
            default: return nil
            }
        }
        return nil
    }

    public func outlineView(_ outlineView: NSOutlineView, toolTipFor cell: NSCell, rect: NSRectPointer, tableColumn: NSTableColumn?, item: Any, mouseLocation: NSPoint) -> String {
        guard tableColumn?.identifier.rawValue == "measure", let group = item as? ROIManagerGroup, group.sliceCount >= 2,
              rois(of: item).allSatisfy(\.hasPhysicalScale) else { return "" }
        return measurements[group.name]?.gapText ?? ""
    }

    public func outlineView(_ outlineView: NSOutlineView, setObjectValue anObject: Any?, for tableColumn: NSTableColumn?, byItem item: Any?) {
        let column = tableColumn?.identifier.rawValue ?? ""
        if let check = ROIManagerCheck(rawValue: column) {
            let rois = rois(of: item)
            set(check, to: ROIManagerModel.state(of: rois.map { checkValue(check, $0) }) != 1, for: rois)
            return
        }
        guard column == "name" else { return }
        let editedROI = (item as? ROIManagerRow)?.roi as? ROI
        let former = editedROI?.name ?? (item as? ROIManagerGroup)?.name
        if former != anObject as? String { undoSteps.record(rois(of: item), in: viewer) }

        // ROIs that share a name are one object, renamed together on every
        // slice. "Unnamed" ones were never grouped by the user: only the
        // edited ROI takes the new name.
        if let editedROI = editedROI, ROIObjectJoin.isUnnamed(editedROI.name) {
            editedROI.name = anObject as? String
            NotificationCenter.default.post(name: NSNotification.Name.OsirixROIChange, object: editedROI, userInfo: nil)
        } else {
            viewer?.renameSeriesROIwithName(former, newName: anObject as? String)
        }

        scheduleRebuild()
    }

    public func outlineView(_ outlineView: NSOutlineView, shouldEdit tableColumn: NSTableColumn?, item: Any) -> Bool {
        let column = tableColumn?.identifier.rawValue ?? ""
        return column == "name" || ROIManagerCheck(rawValue: column) != nil
    }

    // MARK: - Changing ROIs

    private func set(_ check: ROIManagerCheck, to value: Bool, for rois: [ROI]) {
        guard !rois.isEmpty else { return }
        if rois.contains(where: { checkValue(check, $0) != value }) { undoSteps.record(rois, in: viewer) }
        for roi in rois {
            switch check {
            case .visible: roi.hidden = !value
            case .locked: roi.locked = value
            case .selectable: roi.selectable = value
            }
        }
        viewer?.imageView()?.needsDisplay = true
        rebuild()
    }

    @objc func inspectorCheckChanged(_ sender: NSButton) {
        // A mixed check, clicked, turns on.
        let value = sender.state != .off
        sender.state = value ? .on : .off
        let check: ROIManagerCheck = sender === visibleCheck ? .visible : sender === lockedCheck ? .locked : .selectable
        set(check, to: value, for: selectedROIs())
    }

    private func announceChange(of roi: ROI?) {
        NotificationCenter.default.post(name: NSNotification.Name.OsirixROIChange, object: roi, userInfo: nil)
    }

    @objc func nameEdited(_ sender: Any?) {
        let rois = selectedROIs()
        guard !rois.isEmpty, !nameField.stringValue.isEmpty else { return }
        let names = Set(rois.map { $0.name ?? "" })
        if names != [nameField.stringValue] { undoSteps.record(rois, in: viewer) }
        if rois.count == 1, let roi = rois.first, ROIObjectJoin.isUnnamed(roi.name) {
            roi.name = nameField.stringValue
            announceChange(of: roi)
        } else if names.count == 1, let name = names.first, !ROIObjectJoin.isUnnamed(name) {
            viewer?.renameSeriesROIwithName(name, newName: nameField.stringValue)
        } else {
            for roi in rois { roi.name = nameField.stringValue }
            announceChange(of: rois.first)
        }
        scheduleRebuild()
    }

    /// The colour of the well as a ROI keeps it.
    private var colorInWell: RGBColor? {
        guard let color = colorWell.color.usingColorSpace(.genericRGB) else { return nil }
        return RGBColor(red: UInt16(color.redComponent * 65535), green: UInt16(color.greenComponent * 65535), blue: UInt16(color.blueComponent * 65535))
    }

    @objc func colorChanged(_ sender: Any?) {
        guard let rgb = colorInWell else { return }
        let rois = selectedROIs()
        if rois.contains(where: { !ROIEditSteps.sameColor($0.rgbcolor, rgb) }) { undoSteps.record(.color, of: rois, in: viewer) }
        for roi in rois { roi.setColor(rgb, globally: false) }
        // What draws a ROI elsewhere, as the planes of an MPR do a point, is told of its colour.
        for roi in rois { announceChange(of: roi) }
        viewer?.imageView()?.needsDisplay = true
        outline.reloadData(forRowIndexes: IndexSet(0..<outline.numberOfRows), columnIndexes: IndexSet(integer: 0))
    }

    @objc func opacityChanged(_ sender: Any?) {
        let rois = selectedROIs(), opacity = opacitySlider.floatValue
        if rois.contains(where: { $0.opacity != opacity }) { undoSteps.record(.opacity, of: rois, in: viewer) }
        for roi in rois { roi.setOpacity(opacity, globally: false) }
        viewer?.imageView()?.needsDisplay = true
    }

    @objc func thicknessChanged(_ sender: Any?) {
        // A ROI keeps the thickness rounded.
        let rois = selectedROIs(), thickness = thicknessSlider.floatValue.rounded()
        if rois.contains(where: { $0.thickness != thickness }) { undoSteps.record(.thickness, of: rois, in: viewer) }
        for roi in rois { roi.setThickness(thickness, globally: false) }
        viewer?.imageView()?.needsDisplay = true
    }

    public func textDidChange(_ notification: Notification) {
        guard (notification.object as AnyObject?) === commentsView else { return }
        // The string of the view still wraps its storage: NSString(string:) copies it.
        commentEdit.type(NSString(string: commentsView.string) as String)
    }

    public func textDidEndEditing(_ notification: Notification) {
        guard (notification.object as AnyObject?) === commentsView else { return }
        storeComments()
    }

    /// The text view does not end its editing when the window is left for the viewer.
    @objc(windowDidResignKey:)
    public func windowDidResignKey(_ notification: NSNotification!) {
        storeComments()
    }

    /// Stores the comment typed, as one undo step, in the ROIs it was typed
    /// for: those the viewer still lists, not the ones an undo replaced.
    private func storeComments() {
        guard let edit = commentEdit.take() else { return }
        commentsView.placeholder = ""
        guard let viewer else { return }
        let rois = ROIEditSteps.listed(edit.owners, in: viewer).filter { ($0.comments ?? "") != edit.text }
        undoSteps.record(rois, in: viewer)
        for roi in rois { roi.comments = edit.text }
    }

    private func updateInspector() {
        guard inspectorTitle != nil else { return }
        let rois = selectedROIs()
        // The list was made again under the comment being typed: it stays in
        // the field. With another selection it is stored first.
        let typing = commentEdit.waits(for: rois)
        if !typing { storeComments() }
        let controls: [NSControl] = [nameField, colorWell, opacitySlider, thicknessSlider, visibleCheck, lockedCheck, selectableCheck, infoButton]
        for control in controls { control.isEnabled = !rois.isEmpty }
        commentsView.isEditable = !rois.isEmpty
        guard let first = rois.first else {
            inspectorTitle.stringValue = NSLocalizedString("No ROI selected", comment: "ROI Manager inspector")
            nameField.stringValue = ""
            nameShown = ([], "")
            showComments(of: [])
            return
        }
        let names = Set(rois.map { $0.name ?? "" })
        inspectorTitle.stringValue = rois.count == 1 ? (first.name ?? "")
            : String(format: NSLocalizedString("%ld ROIs", comment: "ROI Manager inspector: how many are selected"), rois.count)
        // A name being typed for these ROIs stays while they keep the one the
        // field was given: a change of colour makes the list again under it.
        let name = names.count == 1 ? (names.first ?? "") : "", owners = Set(rois.map(ObjectIdentifier.init))
        if nameField.currentEditor() == nil || nameShown != (owners, name) { nameField.stringValue = name }
        nameShown = (owners, name)
        nameField.placeholderString = names.count == 1 ? NSLocalizedString("Name", comment: "") : NSLocalizedString("Several names", comment: "ROI Manager inspector")
        let rgb = first.rgbcolor
        // Left alone when it has that colour: given again while the colour panel is open, it would change the panel's.
        if !(colorInWell.map { ROIEditSteps.sameColor($0, rgb) } ?? false) {
            colorWell.color = NSColor(calibratedRed: CGFloat(rgb.red) / 65535, green: CGFloat(rgb.green) / 65535, blue: CGFloat(rgb.blue) / 65535, alpha: 1)
        }
        opacitySlider.floatValue = first.opacity
        thicknessSlider.floatValue = first.thickness
        visibleCheck.state = NSControl.StateValue(rawValue: ROIManagerModel.state(of: rois.map { !$0.hidden }))
        lockedCheck.state = NSControl.StateValue(rawValue: ROIManagerModel.state(of: rois.map(\.locked)))
        selectableCheck.state = NSControl.StateValue(rawValue: ROIManagerModel.state(of: rois.map(\.selectable)))
        if !typing { showComments(of: rois) }
    }

    private func showComments(of rois: [ROI]) {
        commentEdit.show(rois, comments: rois.map { $0.comments ?? "" })
        commentsView.string = commentEdit.text
        commentsView.placeholder = commentEdit.differs ? NSLocalizedString("Several comments", comment: "ROI Manager inspector: the selected ROIs have different comments") : ""
    }

    @objc func showInfo(_ sender: Any?) {
        guard let roi = selectedROIs().first, let viewer else { return }
        for window in NSApp.windows where window.windowController?.windowNibName == "ROI" && !horosWindowControllerIsClosing(window.windowController) {
            if ((window.windowController as AnyObject?)?.curROI?() as AnyObject?) === roi {
                window.makeKeyAndOrderFront(self)
                return
            }
        }
        let roiWin = ROIWindow(roi: roi, viewer)
        // The ROI window releases itself when it closes.
        _ = Unmanaged.passRetained(roiWin)
        roiWin.showWindow(self)
    }

    @objc func setVisibleFromMenu(_ sender: NSMenuItem) { set(.visible, to: sender.tag == 1, for: selectedROIs()) }
    @objc func setLockedFromMenu(_ sender: NSMenuItem) { set(.locked, to: sender.tag == 1, for: selectedROIs()) }

    @objc func setGroupedFromMenu(_ sender: NSMenuItem) {
        // A group is selected and deleted together, as -setSelectedROIsGrouped: makes it.
        let groupID: TimeInterval = sender.tag == 1 ? Date.timeIntervalSinceReferenceDate : 0
        let rois = selectedROIs()
        if rois.contains(where: { $0.groupID != groupID }) { undoSteps.record(rois, in: viewer) }
        for roi in rois { roi.groupID = groupID }
        NotificationCenter.default.post(name: NSNotification.Name.OsirixROIChange, object: nil, userInfo: nil)
    }

    /// The two selected rows when they are two Lengths that make a ratio,
    /// the one selected first as the numerator; nil for any other selection.
    private func ratioMembers() -> (numerator: ViewerRatioMember, denominator: ViewerRatioMember)? {
        let rows = selectedRows().sorted {
            (selectionSequence.firstIndex(of: ObjectIdentifier($0.roi)) ?? .max) < (selectionSequence.firstIndex(of: ObjectIdentifier($1.roi)) ?? .max)
        }
        guard rows.count == 2, let first = rows[0].roi as? ROI, let second = rows[1].roi as? ROI,
              ViewerLengthRatio.isRatio(first, over: second) else { return nil }
        return (ViewerRatioMember(roi: first, slice: rows[0].slice), ViewerRatioMember(roi: second, slice: rows[1].slice))
    }

    /// Ratio of Two Lengths, on two selected rows: the label goes on the
    /// image shown when one of the two is on it, otherwise on the numerator's.
    @objc func addRatioFromMenu(_ sender: Any?) {
        guard let viewer, let members = ratioMembers(),
              ViewerLengthRatio.add(numerator: members.numerator, denominator: members.denominator, in: viewer) != nil else {
            NSSound.beep()
            return
        }
    }

    public override func keyDown(with event: NSEvent) {
        guard let characters = event.characters, (characters as NSString).length > 0 else { return }

        let c = Int((characters as NSString).character(at: 0))

        if c == NSDeleteFunctionKey || c == NSDeleteCharacter || c == NSBackspaceCharacter || c == NSDeleteCharFunctionKey {
            deleteROI(self)
        } else if event.modifierFlags.contains(.command), characters == "i" {
            showInfo(self)
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: - Context menu

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let rois = outline.clickedRow >= 0 && !outline.selectedRowIndexes.contains(outline.clickedRow)
            ? rois(of: outline.item(atRow: outline.clickedRow)) : selectedROIs()
        if outline.clickedRow >= 0 && !outline.selectedRowIndexes.contains(outline.clickedRow) {
            outline.selectRowIndexes(IndexSet(integer: outline.clickedRow), byExtendingSelection: false)
        }
        guard !rois.isEmpty else { return }
        func add(_ title: String, _ action: Selector, tag: Int = 0, key: String = "") {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.tag = tag
        }
        let hidden = rois.allSatisfy(\.hidden)
        add(hidden ? NSLocalizedString("Show", comment: "ROI Manager menu") : NSLocalizedString("Hide", comment: "ROI Manager menu"),
            #selector(setVisibleFromMenu(_:)), tag: hidden ? 1 : 0)
        let locked = rois.allSatisfy(\.locked)
        add(locked ? NSLocalizedString("Unlock", comment: "ROI Manager menu") : NSLocalizedString("Lock", comment: "ROI Manager menu"),
            #selector(setLockedFromMenu(_:)), tag: locked ? 0 : 1)
        add(NSLocalizedString("Group", comment: "ROI Manager menu"), #selector(setGroupedFromMenu(_:)), tag: 1)
        add(NSLocalizedString("Ungroup", comment: "ROI Manager menu"), #selector(setGroupedFromMenu(_:)), tag: 0)
        if ratioMembers() != nil { add(ViewerLengthRatio.title, #selector(addRatioFromMenu(_:))) }
        menu.addItem(.separator())
        add(NSLocalizedString("Go to Slice", comment: "ROI Manager menu"), #selector(goToSlice(_:)))
        add(NSLocalizedString("ROI Info…", comment: "ROI Manager menu"), #selector(showInfo(_:)), key: "i")
        menu.addItem(.separator())
        add(NSLocalizedString("Delete", comment: "ROI Manager menu"), #selector(deleteROI(_:)))
    }

    // MARK: - Delete

    /// Delete ROI
    @IBAction @objc(deleteROI:)
    public func deleteROI(_ sender: Any!) {
        let selectedROIs = self.selectedROIs()
        guard !selectedROIs.isEmpty, let viewer else { return }

        // Only the selected rows' ROIs: a removal by name also took every
        // other ROI of the series with that name, on every slice.
        let current = currentROIList()
        if selectedROIs.allSatisfy({ current?.indexOfObjectIdentical(to: $0) ?? NSNotFound != NSNotFound }) {
            viewer.imageView()?.deleteROIs(selectedROIs)
        } else {
            removeAcrossSlices(selectedROIs)
        }

        NotificationCenter.default.post(name: NSNotification.Name.OsirixUpdateView, object: nil, userInfo: nil)
    }

    /// The selected ROIs of other slices too, as -deleteROIs: removes those of
    /// the slice on screen: one undo step, locked ROIs kept.
    private func removeAcrossSlices(_ rois: [ROI]) {
        guard let viewer, let roiList = viewer.roiList() else { return }
        let wanted = Set(rois.filter { !$0.locked }.map(ObjectIdentifier.init))
        guard !wanted.isEmpty else { return }
        viewer.add(toUndoQueue: "roi")
        viewer.imageView()?.stopROIEditingForce(true)
        for index in 0..<roiList.count {
            guard let slice = roiList.object(at: index) as? NSMutableArray else { continue }
            for i in stride(from: slice.count - 1, through: 0, by: -1) {
                guard let roi = slice.object(at: i) as? ROI, wanted.contains(ObjectIdentifier(roi)) else { continue }
                NotificationCenter.default.post(name: NSNotification.Name.OsirixRemoveROI, object: roi, userInfo: nil)
                slice.removeObject(at: i)
            }
        }
        NotificationCenter.default.post(name: NSNotification.Name.OsirixROIRemovedFromArray, object: nil, userInfo: nil)
        if let view = viewer.imageView() { view.setIndex(view.curImage) }
    }

    // MARK: - CSV

    /// The "Export CSV…" button: what ROI ▸ Export ROIs as CSV… writes, every
    /// ROI of the viewer's series, asked for in a sheet on this window.
    @objc func saveCSV(_ sender: Any?) {
        guard let viewer, let window else { return }
        ViewerROICSVExport.runExportPanel(for: viewer, sheetOn: window)
    }

    /// The listed ROIs, one per line, with their pixel statistics: the file
    /// the window used to save, kept for the callers of this selector.
    @objc(writeCSVToURL:error:)
    func writeCSV(to url: URL) throws {
        var table = [ROIManagerModel.csvHeader + ["Scale Source"]]
        for row in ROIManagerModel.rows(of: items) {
            guard let roi = row.roi as? ROI else { continue }
            var s = ROIManagerStatistics()
            if let pix = viewer?.pixList()?.object(at: row.slice) as? DCMPix {
                pix.computeROI(roi, &s.mean, &s.total, &s.deviation, &s.minimum, &s.maximum)
            }
            table.append(ROIManagerModel.csvRecord(name: roi.name ?? "", slice: displayed(row.slice), areaCm2: area(of: roi), statistics: s,
                                                   hidden: roi.hidden, locked: roi.locked, comments: roi.comments ?? "") + [roi.measurementScaleCode])
        }
        try StudyMetadataExport.data(forCSV: StudyMetadataExport.csv(fromRows: table)).write(to: url, options: .atomic)
    }

    // MARK: - Closing

    // delegate method setROIMode

    @objc(CloseViewerNotification:)
    func CloseViewerNotification(_ note: NSNotification!) {
        if (note.object as AnyObject?) === viewer {
            // Before the viewer saves its ROIs, which it does next.
            storeComments()
            // A viewer that changes its data (a plane change, another
            // series) posts it too, and stays: the list follows its new ROIs.
            if viewer?.horos_windowWillClose == false {
                areas.removeAllObjects()
                scheduleRebuild()
                return
            }
            viewer = nil

            NSLog("ROIManager CloseViewerNotification")

            window?.close()
        }
    }

    @objc(windowWillClose:)
    public func windowWillClose(_ notification: NSNotification!) {
        storeComments()
        closing = true
        measurementTask?.cancel()
        window?.acceptsMouseMovedEvents = false

        NotificationCenter.default.removeObserver(self)

        NSLog("ROIManager windowWillClose")

        // [self autorelease]: the reference the code that made it kept.
        _ = Unmanaged.passUnretained(self).autorelease()
    }

    isolated deinit {
        NSLog("ROIManager dealloc")
        outline?.dataSource = nil
        outline?.delegate = nil
        viewer = nil

        NotificationCenter.default.removeObserver(self)
    }
}
