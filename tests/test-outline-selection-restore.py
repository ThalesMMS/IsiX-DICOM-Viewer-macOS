#!/usr/bin/env python3
"""The selected study and series survive a refresh that replaces the objects.

The browser remembered the selected rows as the objects themselves and asked the
outline for `rowForItem:` afterwards. Refreshing a remote index replaces those
objects, so the lookup answered -1 - NSUIntegerMax as an index - and the
selection was lost, which is the report of the list jumping back to the first
patient on every refresh.

An update of a shared database also empties the list before it replaces the
index, so no row was selected when the list was made again, and the outline,
which allows no empty selection, took its first row: the next command was about
another patient. What the list showed is held meanwhile (HeldOutlineList), which
the second program runs with a real outline and a real matrix of thumbnails.

The exam selected also leaves the list by itself, a smart album's filter no
longer keeping it at a refresh nobody asked for. The outline then kept the
number of the row, and the next exam was the one selected: that program also
takes rows out of the middle and of the end of the list.

The browser's selection sites are in the class's Swift files and in the types
they hand their work to (ViewerOpener and its navigation, and the others).
"""
from pathlib import Path
from sources import class_text
import re, subprocess, tempfile

root = Path(__file__).resolve().parents[1]
browser = class_text('BrowserController')
# Part of BrowserController is Swift extensions (BrowserController+*.swift); the
# selection sites of the database drag export block are there.
extensions = '\n'.join(path.read_text() for path in sorted((root / 'Horos/Sources').glob('BrowserController+*.swift')))
# Opening the selected studies one by one is the browser's ViewerOpener's, and
# finding a study or the next patient its navigation's (ViewerOpener+Navigation.swift).
extensions += '\n' + (root / 'Horos/Sources/ViewerOpener.swift').read_text()
extensions += '\n' + (root / 'Horos/Sources/ViewerOpener+Navigation.swift').read_text()
assert 'indexSetWithIndex: [databaseOutline rowForItem:' not in browser, \
    'a row that the outline does not hold can reach selectRowIndexes: again as -1'
assert not re.search(r'(IndexSet\(integer|NSIndexSet\(index):[^\n)]*[dD]atabaseOutline[?!]?\.row\(forItem:', extensions), \
    'a row that the outline does not hold can reach selectRowIndexes: again as -1'
# Merging and unifying studies left the class for StudyMergeJob.swift, whose
# three selections go through one guarded helper, refresh(selecting:).
merging = (root / 'Horos/Sources/StudyMergeJob.swift').read_text()
assert merging.count('OutlineSelectionRestore.select(') == 1 and 'private func refresh(selecting study: Any?)' in merging, \
    'the merge no longer selects its study through the guarded selection'
assert browser.count('HorosOutlineSelectionRestore selectItem:') + extensions.count('OutlineSelectionRestore.select(') \
    + merging.count('refresh(selecting:') >= 8, 'the guarded selection is no longer used everywhere it was'
# -outlineViewRefresh restores it, building the list in StudyListContent.swift.
study_list = (root / 'Horos/Sources/StudyListContent.swift').read_text()
assert 'OutlineSelectionRestore.rows(matching: OutlineSelectionRestore.identifiers(for: previousObjects)' in study_list, \
    'the browser no longer restores the selection by identifier'
# An exam and a copy of it are told apart before the row is selected.
assert re.search(r'OutlineSelectionRestore\.rows\(matching: .*\n(?:\s*//.*\n)*\s*rows = OutlineSelectionRestore\.rows\(among: rows, listed: currentItems, '
                 r'selected: previousObjects, patient: \{ StudyListItem\.patientUID\(ofRow: \$0\) \}\)', study_list), \
    'the browser selects the copy of an exam with it'
# The update of a shared database holds the list before the browser forgets it,
# and the refresh puts back what was held once the new index is listed.
remote = (root / 'Horos/Sources/RemoteDicomDatabase.swift').read_text()
assert re.search(r'browser\.studyList\.holdList\(\)\n\s*browser\.willChangeContext\(\)', remote), \
    'an update of a shared database no longer holds what the list shows'
refresh = study_list[study_list.index('func refresh(whileHidden: Bool) -> String? {'):]
steps = ['var previousObjects: [Any] = held?.rows ?? []', 'let automatic = held != nil || listed == request',
         'OutlineSelectionRestore.willReload(databaseOutline, automatic: automatic)', 'held?.isExpanded(study)', 'databaseOutline.expandItem(obj)',
         'held.leftUnselected(Self.heldRow(currentItems[$0], besides: database))',
         'browser.previewPane.thumbnailsToSelect = held?.thumbnails ?? []', 'databaseOutline.selectRowIndexes(rows, byExtendingSelection: false)', 'OutlineSelectionRestore.selectNone(in: databaseOutline)',
         'if let held, failure == nil {', 'held.scrollBack(databaseOutline)', 'browser.announceListSelection()',
         'browser.previewPane.thumbnailsToSelect = []']
places = [refresh.find(step) for step in steps]
assert -1 not in places and places == sorted(places), f'the refresh no longer puts back what was held: {places}'
assert 'outline?.allowsEmptySelection = false' in (root / 'Horos/Sources/BrowserController+OutlineSelection.swift').read_text(), \
    'the list may still be without a selection once a row is selected'
pane = (root / 'Horos/Sources/BrowserPreviewPane.swift').read_text()


def member(signature):
    at = pane.index(signature)
    return pane[at:pane.index('\n    }\n', at) + 7]


assert 'if sameRow { self.select(thumbnails: positions) } else { self.selectThumbnails() }' in member('    func showThumbnails(of item: Any, sameRow: Bool) {'), \
    'the thumbnails selected are no longer put back'

source = r'''
import CoreData
import Foundation

// Managed objects with the attributes the outline holds, in a throwaway store.
let model = NSManagedObjectModel()
func entity(_ name: String, _ attributes: [String]) -> NSEntityDescription {
    let description = NSEntityDescription()
    description.name = name
    description.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
    description.properties = attributes.map {
        let attribute = NSAttributeDescription()
        attribute.name = $0
        attribute.attributeType = .stringAttributeType
        return attribute
    }
    return description
}
model.entities = [entity("Study", ["studyInstanceUID", "name", "patientUID"]),
                  entity("Series", ["seriesInstanceUID", "studyInstanceUID", "name"]),
                  entity("Album", ["name"])]
let studyOfSeries = NSRelationshipDescription()
studyOfSeries.name = "study"
studyOfSeries.destinationEntity = model.entities[0]
studyOfSeries.maxCount = 1
model.entities[1].properties.append(studyOfSeries)
let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil, options: nil)
let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
context.persistentStoreCoordinator = coordinator

func make(_ name: String, _ values: [String: String]) -> NSManagedObject {
    let object = NSEntityDescription.insertNewObject(forEntityName: name, into: context)
    for (key, value) in values { object.setValue(value, forKey: key) }
    return object
}

// The list before a refresh, and the same list rebuilt as new objects after one.
func build() -> [NSManagedObject] {
    [make("Study", ["studyInstanceUID": "1.2.3", "name": "Alpha"]),
     make("Study", ["studyInstanceUID": "1.2.4", "name": "Bravo"]),
     make("Series", ["seriesInstanceUID": "1.2.4.1", "studyInstanceUID": "1.2.4", "name": "axial"]),
     make("Series", ["seriesInstanceUID": "1.2.4.2", "studyInstanceUID": "1.2.4", "name": "coronal"]),
     make("Study", ["studyInstanceUID": "1.2.5", "name": "Charlie"])]
}
let before = build()
let after = build()

// The second study and its second series were selected; after the refresh the
// same two rows have to come back, and by identifier, not by pointer.
let selected = [before[1], before[3]]
let identifiers = OutlineSelectionRestore.identifiers(for: selected)
precondition(identifiers == ["study:1.2.4", "series:1.2.4.2"], "\(identifiers)")
let rows = OutlineSelectionRestore.rows(matching: identifiers, in: after)
precondition(rows == IndexSet([1, 3]) && OutlineSelectionRestore.rows(among: rows, listed: after, selected: selected, patient: { _ in nil }) == rows, "\(rows)")
// None of the new objects is the old one, which is the case that used to fail.
precondition(!after.contains(where: { $0 === before[1] }))

// A row that really is gone is simply not selected, and nothing else moves.
let shorter = [after[0], after[4]]
precondition(OutlineSelectionRestore.rows(matching: identifiers, in: shorter).isEmpty)
// A study and a series never answer for each other, even with the same text.
let ambiguous = OutlineSelectionRestore.rows(matching: ["study:1.2.4.2"], in: after)
precondition(ambiguous.isEmpty, "a series identifier matched a study")
// An album row, which has neither identifier, is skipped rather than crashing.
let album = make("Album", ["name": "Today"])
precondition(OutlineSelectionRestore.identifier(for: album) != nil)
precondition(OutlineSelectionRestore.identifiers(for: [album, NSNull()]).count == 1)
precondition(OutlineSelectionRestore.rows(matching: [], in: after).isEmpty)

// An exam and its anonymized copy in one database, each with one series: the
// same identifiers, two patients.
func exam(_ patient: String) -> [NSManagedObject] {
    [make("Study", ["studyInstanceUID": "1.9", "name": patient, "patientUID": patient]),
     make("Series", ["seriesInstanceUID": "1.9.1", "studyInstanceUID": "1.9", "name": patient])]
}
let original = exam("DOE"), copy = exam("ANON"), arrived = make("Study", ["studyInstanceUID": "1.8", "name": "New", "patientUID": "NEW"])
func restored(_ selected: [Any], in listed: [Any]) -> [Int] {
    let found = OutlineSelectionRestore.rows(matching: OutlineSelectionRestore.identifiers(for: selected), in: listed)
    // The patient of a series is that of its study, which has its name here.
    return Array(OutlineSelectionRestore.rows(among: found, listed: listed, selected: selected) { ($0 as? NSManagedObject)?.value(forKey: "name") as? String })
}
let both = original + copy, listed = [arrived] + copy + original
precondition(OutlineSelectionRestore.rows(matching: ["study:1.9"], in: listed) == IndexSet([1, 3]), "the identifier tells the copy apart by itself")
precondition(restored([original[0]], in: listed) == [3] && restored([copy[0]], in: listed) == [1], "a study selected its copy")
precondition(restored([original[1]], in: listed) == [4] && restored([copy[1]], in: listed) == [2], "a series selected the one of the copy")
precondition(restored(both, in: listed) == [1, 2, 3, 4], "the two selected are not both selected again")
precondition(restored([original[0], copy[1]], in: listed) == [2, 3])
// The object was replaced: the identifier finds the row, and the patient tells it from the copy, which does not take its place.
precondition(restored([exam("DOE")[0]], in: listed) == [3] && restored([exam("DOE")[1]], in: listed) == [4], "the row of a replaced object")
precondition(restored([original[0]], in: [arrived] + copy).isEmpty, "the copy was selected in the place of the exam that left")
precondition(restored(both, in: [arrived] + copy) == [1, 2])
// A row held while its objects went, and a study of a node, whose patient is not written as the database's.
final class NodeStudy: NSObject { @objc let studyInstanceUID = "1.9", name = "Doe Jane" }
let node = NodeStudy()
precondition(restored([HeldOutlineRow(identifier: "study:1.9", origin: nil, patientUID: "DOE")], in: listed) == [1, 3])
precondition(restored([node], in: [arrived, original[0]]) == [1] && restored([original[0]], in: [arrived, node]) == [1], "a study retrieved from a node")
precondition(restored([node], in: [node, original[0]]) == [0])

// The localizers of every study have one key. Two exams, of two patients and of one.
func localizers(_ study: String, of patient: String) -> [NSManagedObject] {
    let exam = make("Study", ["studyInstanceUID": study, "name": patient, "patientUID": patient])
    let series = make("Series", ["seriesInstanceUID": "LOCALIZER", "name": patient])
    series.setValue(exam, forKey: "study")
    return [exam, series]
}
for other in ["SOUZA", "SILVA"] {
    func list() -> [NSManagedObject] { localizers("1.10", of: "SILVA") + localizers("1.11", of: other) }
    let before = list(), after = list()
    precondition(restored([before[1]], in: before) == [1], "the localizers of the other exam selected")
    precondition(restored([before[3]], in: after) == [3], "the localizers of the other exam selected, the objects replaced")
    // Held while the index of a shared database is replaced: the identifier finds the row by itself.
    let held = HeldOutlineRow(identifier: OutlineSelectionRestore.identifier(for: before[1])!, origin: nil, patientUID: "SILVA")
    precondition(restored([held], in: after) == [1], "the localizers of the other exam selected with the row held")
}

// Selecting one item: an outline that does not hold it must keep its selection.
import AppKit
final class Outline: NSOutlineView {
    var held: [Any] = []
    override func row(forItem item: Any?) -> Int {
        guard let item = item as? NSObject else { return -1 }
        return held.firstIndex(where: { ($0 as? NSObject) === item }) ?? -1
    }
    var selected = IndexSet()
    override func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
        selected = extend ? selected.union(indexes) : indexes
    }
}
// The selection is the outline's, on the main actor.
MainActor.assumeIsolated {
let outline = Outline()
outline.held = after
OutlineSelectionRestore.select(after[2], in: outline, extending: false)
precondition(outline.selected == IndexSet(integer: 2))
OutlineSelectionRestore.select(before[0], in: outline, extending: false)
precondition(outline.selected == IndexSet(integer: 2), "an absent item changed the selection")
OutlineSelectionRestore.select(nil, in: outline, extending: false)
precondition(outline.selected == IndexSet(integer: 2), "nil changed the selection")
print("PASS: the selection is found again after the objects are replaced, a row that is gone is not selected, study and series identifiers do not cross, the localizers of an exam are not those of another, and an absent item leaves the selection alone")
}
'''
# The same list over a real outline, emptied and made again as the update of a
# shared database does, and the thumbnails of BrowserPreviewPane.
held = source[:source.index('func make(')].replace('import Foundation', 'import AppKit') + r'''
@objc(DicomImage) final class DicomImage: NSObject {
    let uid: String, frameID: NSNumber?
    init(_ uid: String, _ frame: Int) { self.uid = uid; frameID = frame as NSNumber }
    func sopInstanceUID() -> String? { uid }
}
@MainActor final class Browser { var horos_matrixViewArray: [Any]? = []; var horos_oMatrix: NSMatrix? }
@MainActor final class Pane {
    let browser = Browser()
PANE
}

@MainActor final class List: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    final class Node { let study: NSManagedObject, series: [NSManagedObject]; init(_ study: NSManagedObject, _ series: [NSManagedObject]) { self.study = study; self.series = series } }
    var nodes: [Node] = []
    var selections: [[String]] = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: .titled, backing: .buffered, defer: true)
    let outline = NSOutlineView()

    override init() {
        super.init()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        // As MainMenu.xib makes the list.
        outline.allowsMultipleSelection = true
        outline.allowsEmptySelection = false
        outline.dataSource = self
        outline.delegate = self
        scroll.documentView = outline
        window.contentView = scroll
    }
    private func node(_ item: Any?) -> Node? { nodes.first { $0.study === item as AnyObject? } }
    func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? nodes.count : node(item)?.series.count ?? 0 }
    func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { item == nil ? nodes[index].study : node(item)!.series[index] }
    func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool { node(item) != nil }
    func outlineView(_ view: NSOutlineView, objectValueFor column: NSTableColumn?, byItem item: Any?) -> Any? { (item as? NSManagedObject)?.value(forKey: "name") }
    func outlineViewSelectionDidChange(_ notification: Notification) { selections.append(selected) }

    var items: [Any] { (0..<outline.numberOfRows).map { outline.item(atRow: $0)! } }
    var selected: [String] { outline.selectedRowIndexes.map { OutlineSelectionRestore.identifier(for: outline.item(atRow: $0))! } }
    var open: [String] { items.filter { outline.isItemExpanded($0) }.map { OutlineSelectionRestore.identifier(for: $0)! } }
    var top: CGFloat { outline.enclosingScrollView!.contentView.bounds.origin.y }

    /// The rows of an index, all of them new objects.
    static func index(_ studies: [Int]) -> [Node] {
        func make(_ entity: String, _ values: [String: String]) -> NSManagedObject {
            let object = NSEntityDescription.insertNewObject(forEntityName: entity, into: context)
            for (key, value) in values { object.setValue(value, forKey: key) }
            return object
        }
        return studies.map { n in
            // -2 is the anonymized copy of the study 2, with its identifiers; 1002 the study 2 with its patient corrected.
            Node(make("Study", ["studyInstanceUID": "1.\\(abs(n) % 1000)", "name": "Patient \\(n)", "patientUID": "\\(n)"]),
                 (1...3).map { make("Series", ["seriesInstanceUID": "1.\\(n).\\($0)", "studyInstanceUID": "1.\\(n)", "name": "series \\($0)"]) })
        }
    }
    static func describe(_ row: Any) -> HeldOutlineRow? {
        let study = (row as? NSManagedObject).flatMap { $0.entity.name == "Study" ? $0 : nil }
        return OutlineSelectionRestore.identifier(for: row).map { HeldOutlineRow(identifier: $0, origin: nil, patientUID: study?.value(forKey: "patientUID") as? String) }
    }
    func show(_ studies: [Int]) { nodes = Self.index(studies); outline.reloadData() }
    /// The update of a shared database: held or not, emptied, and made again.
    func update(_ studies: [Int], holding: Bool = true) {
        let held = holding ? HeldOutlineList(outline, of: self, thumbnails: [], describe: Self.describe) : nil
        nodes = []
        outline.reloadData()
        selections = []
        show(studies)
        for item in nodes.map(\\.study) where held?.isExpanded(item) == true { outline.expandItem(item) }
        var rows = OutlineSelectionRestore.rows(matching: OutlineSelectionRestore.identifiers(for: held?.rows ?? []), in: items)
        if let held { rows = rows.filteredIndexSet { !held.leftUnselected(Self.describe(items[$0])) } }
        if !rows.isEmpty { outline.selectRowIndexes(rows, byExtendingSelection: false) }
        held?.scrollBack(outline)
        window.contentView?.layoutSubtreeIfNeeded()
    }
    /// A refresh of the list, which keeps the objects of the studies it still has.
    func refresh(_ shown: [Node], automatic: Bool) {
        let previous = outline.selectedRowIndexes.map { outline.item(atRow: $0)! }
        nodes = shown
        OutlineSelectionRestore.willReload(outline, automatic: automatic)
        outline.reloadData()
        let rows = OutlineSelectionRestore.rows(matching: OutlineSelectionRestore.identifiers(for: previous), in: items)
        if !rows.isEmpty {
            outline.selectRowIndexes(rows, byExtendingSelection: false)
        } else if automatic, !previous.isEmpty {
            OutlineSelectionRestore.selectNone(in: outline)
        }
    }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    let list = List(), studies = Array(1...60)
    @MainActor func prepare() {
        list.outline.allowsEmptySelection = false
        list.show(studies)
        list.outline.expandItem(list.nodes[29].study)
        // The study 28, the second series of the study 30 and the study 33.
        list.outline.selectRowIndexes(IndexSet([27, 31, 35]), byExtendingSelection: false)
        list.outline.enclosingScrollView!.contentView.scroll(to: NSPoint(x: 0, y: 400))
        list.window.contentView?.layoutSubtreeIfNeeded()
    }
    let chosen = ["study:1.28", "series:1.30.2", "study:1.33"]
    prepare()
    precondition(list.selected == chosen && list.open == ["study:1.30"] && list.top == 400, "\\(list.selected) \\(list.open) \\(list.top)")

    // What an update did: the first study selected, nothing open, the list at its top.
    list.update(studies, holding: false)
    precondition(list.selected == ["study:1.1"] && list.open.isEmpty, "without holding the list: \\(list.selected) \\(list.open)")

    prepare()
    list.update(studies)
    precondition(list.selected == chosen && list.open == ["study:1.30"] && list.top == 400, "\\(list.selected) \\(list.open) \\(list.top)")
    precondition(list.selections == [chosen], "another study was selected meanwhile: \\(list.selections)")

    // A study that came, and one selected that left.
    list.update([0] + studies.filter { $0 != 33 })
    precondition(list.selected == Array(chosen.prefix(2)) && list.open == ["study:1.30"], "\\(list.selected) \\(list.open)")

    // All those selected left: none is selected in their place, nor by the next updates.
    list.update(studies.filter { ![28, 30].contains($0) })
    precondition(list.selected.isEmpty && list.selections.isEmpty, "selected in the place of those that left: \\(list.selected)")
    list.outline.reloadData()
    list.update(studies)
    precondition(list.selected.isEmpty, "selected in the place of those that left, later: \\(list.selected)")

    // The copy of an exam has its identifiers and another patient: it is not selected with it.
    list.outline.allowsEmptySelection = false
    list.show([1, -2, 2, 3])
    list.outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
    list.update([1, -2, 2, 3])
    precondition(list.outline.selectedRowIndexes == IndexSet(integer: 2), "the copy of the study selected: \\(Array(list.outline.selectedRowIndexes))")
    // Its patient was corrected on the server: it is still the study selected. It left: the copy does not take its place.
    list.update([1, -2, 1002, 3])
    precondition(list.outline.selectedRowIndexes == IndexSet(integer: 2), "the study of a corrected patient: \\(Array(list.outline.selectedRowIndexes))")
    list.update([1, -2, 3])
    precondition(list.selected.isEmpty, "the copy selected in the place of the study: \\(Array(list.outline.selectedRowIndexes))")

    // A list without rows has nothing to hold, and takes its first row as before.
    list.outline.allowsEmptySelection = false
    list.show([])
    list.update(studies)
    precondition(list.selected == ["study:1.1"], "a list that was empty: \\(list.selected)")

    // The study selected leaves the list by itself: from the middle, from the end, and the only one.
    for (all, gone) in [([1, 2, 3], 2), ([1, 2, 3], 3), ([1, 2, 3], 1), ([1], 1)] {
        let nodes = List.index(all), others = nodes.enumerated().filter { all[$0.offset] != gone }.map(\\.element)
        @MainActor func choose() {
            list.outline.allowsEmptySelection = false
            list.nodes = nodes
            list.outline.reloadData()
            list.outline.selectRowIndexes(IndexSet(integer: all.firstIndex(of: gone)!), byExtendingSelection: false)
            precondition(list.selected == ["study:1.\\(gone)"], "\\(list.selected)")
        }
        choose()
        list.nodes = others
        list.outline.reloadData()
        precondition(list.selected.count == min(others.count, 1), "the outline no longer takes another row by itself: \\(list.selected)")

        choose()
        list.refresh(others, automatic: true)
        precondition(list.selected.isEmpty, "\\(gone) of \\(all) left, and \\(list.selected) is selected")
        // Nor by the refreshes that follow, a study coming, or that one again.
        list.outline.reloadData()
        for later in [others, List.index([9]) + others, nodes] {
            list.refresh(later, automatic: true)
            precondition(list.selected.isEmpty, "\\(gone) of \\(all) left, and later \\(list.selected) is selected")
        }
        // Another list, which the user asks for, has a row selected.
        list.refresh(List.index([7, 8]), automatic: false)
        precondition(list.selected.count == 1, "the list asked for has \\(list.selected) selected")
    }
    // The study selected stays: elsewhere in the list, and as another object.
    let four = List.index([1, 2, 3, 4])
    list.outline.allowsEmptySelection = false
    list.nodes = four
    list.outline.reloadData()
    list.outline.selectRowIndexes(IndexSet([1, 2]), byExtendingSelection: false)
    list.refresh(List.index([9]) + [four[3], four[2], four[0]], automatic: true)
    precondition(list.selected == ["study:1.3"], "one of the two selected left: \\(list.selected)")
    list.refresh(List.index([1, 3, 4]), automatic: true)
    precondition(list.selected == ["study:1.3"], "the object replaced: \\(list.selected)")

    // The thumbnails selected, in a matrix whose cells wait for their icons.
    let pane = Pane()
    @MainActor func thumbnails(_ rows: [Any]) {
        let cell = NSButtonCell()
        cell.setButtonType(.pushOnPushOff)
        let matrix = NSMatrix(frame: NSRect(x: 0, y: 0, width: 200, height: 200), mode: .listModeMatrix, prototype: cell, numberOfRows: 3, numberOfColumns: 2)
        for (tag, cell) in matrix.cells.enumerated() { cell.tag = tag; cell.isEnabled = false }
        matrix.selectCell(withTag: 0)
        pane.browser.horos_matrixViewArray = rows
        pane.browser.horos_oMatrix = matrix
    }
    @MainActor func tags() -> [Int] { (pane.browser.horos_oMatrix?.selectedCells ?? []).map(\\.tag).sorted() }
    let series = List.index([1])[0].series, again = List.index([1])[0].series
    thumbnails(series)
    pane.browser.horos_oMatrix?.selectCell(withTag: 1)
    pane.browser.horos_oMatrix?.cell(withTag: 2)?.state = .on
    pane.browser.horos_oMatrix?.cell(withTag: 2)?.isHighlighted = true
    pane.thumbnailsToSelect = pane.selectedThumbnails()
    precondition(Set(pane.thumbnailsToSelect) == ["series:1.1.2", "series:1.1.3"], "\\(pane.thumbnailsToSelect)")
    thumbnails([List.index([1])[0].study] + again)
    pane.selectThumbnails()
    precondition(tags() == [2, 3] && pane.browser.horos_oMatrix?.selectedCell()?.tag == 2, "the series selected: \\(tags())")
    thumbnails([DicomImage("1", 0), DicomImage("1", 1), DicomImage("2", 0)])
    pane.browser.horos_oMatrix?.selectCell(withTag: 1)
    pane.thumbnailsToSelect = pane.selectedThumbnails()
    thumbnails([DicomImage("1", 0), DicomImage("1", 1), DicomImage("2", 0)])
    pane.selectThumbnails()
    precondition(tags() == [1], "the frame selected: \\(tags())")
    pane.thumbnailsToSelect = ["image:9 0"]
    thumbnails([DicomImage("1", 0)])
    pane.selectThumbnails()
    precondition(tags() == [0], "without the one selected, the first: \\(tags())")
    // Files that arrive give the selected thumbnails other places: those of before are left, and the preview's comes first.
    thumbnails([List.index([1])[0].study] + again)
    pane.select(thumbnails: [0, 1])
    pane.select(thumbnails: [3, 2])
    precondition(tags() == [2, 3] && pane.browser.horos_oMatrix?.selectedCell()?.tag == 3, "the series selected, moved: \\(tags())")
    pane.select(thumbnails: [])
    precondition(tags() == [2, 3], "without any left, the selection stays: \\(tags())")
    print("PASS: an update of the index keeps the studies and series selected, the rows open, the position and the thumbnails, and selects no study in the place of one that left, nor does a refresh nobody asked for")
}
'''.replace('\\\\', '\\').replace('PANE\n', '\n'.join(member(signature) for signature in (
    '    var thumbnailsToSelect: [String] = []\n\n    /// The thumbnails selected, by', '    private static func identifier(of row: Any)',
    '    private func selectThumbnails()', '    private func select(thumbnails positions: [Int])', '    private func matrixCell(')).replace('private ', '') + '\n')

with tempfile.TemporaryDirectory(prefix='horos-outline-selection-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(source)
    subprocess.run(['xcrun', 'swiftc', str(root / 'Horos/Sources/OutlineSelectionRestore.swift'),
                    str(p / 'main.swift'), '-o', str(p / 'test')], check=True)
    subprocess.run([str(p / 'test')], check=True)
    (p / 'held').mkdir()
    (p / 'held/main.swift').write_text(held)
    subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', str(root / 'Horos/Sources/OutlineSelectionRestore.swift'),
                    str(p / 'held/main.swift'), '-o', str(p / 'holding')], check=True)
    subprocess.run([str(p / 'holding')], check=True)
