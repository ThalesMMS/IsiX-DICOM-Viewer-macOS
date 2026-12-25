//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Testing
import IsiXROI

/// The selection and the groups of the ROIs of one image.
struct ROISelectionTests {

    @Test func selectedMeansSelectedBeingModifiedOrBeingDrawn() {
        #expect(ROISelection.isSelected(ROISelection.selected))
        #expect(ROISelection.isSelected(ROISelection.selectedModify))
        #expect(ROISelection.isSelected(ROISelection.drawing))
        #expect(!ROISelection.isSelected(ROISelection.sleep))
        #expect(ROISelection.groupMode(ROISelection.selectedModify) == ROISelection.selected)
        #expect(ROISelection.groupMode(ROISelection.sleep) == ROISelection.sleep)
    }

    @Test func theSelectedROIsAreFoundInTheOrderOfTheList() {
        let selection = ROISelection(modes: [0, 2, 0, 3, 1, 0])
        #expect(selection.selectedIndexes == [1, 3, 4])
        #expect(selection.firstSelected == 1)
        #expect(selection.lastSelected == 4)
        #expect(selection.current == ROISelection.Current(index: 4, selectsIt: false))
    }

    @Test func withoutASelectionTheOnlyROIOfTheImageIsTheSelectedOne() {
        #expect(ROISelection(modes: [0]).current == ROISelection.Current(index: 0, selectsIt: true))
        #expect(ROISelection(modes: [0, 0]).current == nil)
        #expect(ROISelection(modes: []).current == nil)
        #expect(ROISelection(modes: []).firstSelected == nil)
    }

    @Test func thePanelsChoicesAreTheirTags() {
        #expect(ROISelection.Scope(rawValue: 0) == .image)
        #expect(ROISelection.Scope(rawValue: 1) == .series)
        #expect(ROISelection.Scope(rawValue: 2) == .selected)
        #expect(ROISelection.Scope(rawValue: 3) == .sameNameAsSelected)
        #expect(ROISelection.Scope(rawValue: 4) == nil)
    }
}

struct ROIGroupsTests {
    struct Item: Equatable {
        var name: String
        var group: Double
    }

    func names(_ items: [Item]) -> String { items.map(\.name).joined(separator: " ") }

    func front(_ items: [Item], _ target: Item) -> [Item] {
        ROIGroups.broughtToFront(items, target, group: \.group, same: { $0 == $1 })
    }

    func back(_ items: [Item], _ target: Item) -> [Item] {
        ROIGroups.sentToBack(items, target, group: \.group, same: { $0 == $1 })
    }

    @Test func aNewGroupIsNamedAfterTheMomentAndUngroupingIsNoGroup() {
        #expect(ROIGroups.groupID(grouping: true, now: 812.5) == 812.5)
        #expect(ROIGroups.groupID(grouping: false, now: 812.5) == ROIGroups.ungrouped)
        #expect(ROIGroups.members(of: 7, in: [7, 0, 7, 3]) == [0, 2])
        #expect(ROIGroups.members(of: 0, in: [0, 0]).isEmpty)
    }

    @Test func copiedROIsKeepTheirGroupsUnderNewNumbers() {
        // Two ROIs of a group, one of none and two of another group.
        let copied = ROIGroups.renewed([7, 0, 7, 3, 3], now: 812.5)
        #expect(copied[0] == copied[2] && copied[3] == copied[4])
        #expect(copied[1] == ROIGroups.ungrouped)
        #expect(Set(copied).count == 3 && Set(copied).isDisjoint(with: [7, 3]))
        #expect(ROIGroups.renewed([], now: 812.5).isEmpty)
    }

    @Test func manyGroupsCopiedAtOnceStayApart() {
        // A date of today, where numbers a fraction of a microsecond apart are one.
        let now = 820_000_000.123, groups = [now] + (1...200).map(Double.init)
        let copied = ROIGroups.renewed(groups, now: now)
        #expect(Set(copied).count == groups.count && Set(copied).isDisjoint(with: groups))
    }

    @Test func anUngroupedROIGoesToTheFrontOrTheBackAlone() {
        let a = Item(name: "a", group: 0), b = Item(name: "b", group: 0), c = Item(name: "c", group: 0)
        #expect(names(back([a, b, c], a)) == "b c a")
        #expect(names(front([b, c, a], a)) == "a b c")
        // Taken out of every place it had.
        #expect(names(front([b, a, c, a], a)) == "a b c")
    }

    @Test func aGroupMovesWholeAndKeepsItsOrder() {
        let g1 = Item(name: "g1", group: 7), g2 = Item(name: "g2", group: 7), x = Item(name: "x", group: 0)
        let g3 = Item(name: "g3", group: 7)
        #expect(names(back([g1, x, g2, g3], g2)) == "x g1 g2 g3")
        #expect(names(front([x, g1, g2, g3], g2)) == "g1 g2 g3 x")
        #expect(names(front([g1, x, g1, g2], g2)) == "g1 g2 x")
    }
}

/// The ROIs a command reaches past the image shown.
struct ROICommandReachTests {
    final class Mark { let name: String; init(_ name: String) { self.name = name } }

    @Test func aSelectionOnTheImageShownAsksNothing() {
        let a = Mark("a"), b = Mark("b")
        let reach = ROICommandReach([[], [a, b], []], shown: 1)
        #expect(reach.shown.map(\.name) == ["a", "b"] && reach.others.isEmpty && !reach.goesPastTheImage)
        #expect(reach.series.count == 2 && reach.imageCount == 1)
    }

    @Test func ROIsOfOtherImagesAreCountedWithTheirImages() {
        let a = Mark("a"), b = Mark("b"), c = Mark("c"), d = Mark("d")
        let reach = ROICommandReach([[a], [], [b, c], [d]], shown: 2)
        #expect(reach.shown.map(\.name) == ["b", "c"] && reach.others.map(\.name) == ["a", "d"])
        #expect(reach.goesPastTheImage && reach.series.count == 4 && reach.imageCount == 3)
        let hidden = ROICommandReach([[a], []], shown: 1)
        #expect(hidden.shown.isEmpty && hidden.goesPastTheImage && hidden.imageCount == 1)
    }

    @Test func aROIShownOnEveryImageIsOne() {
        let alias = Mark("alias"), other = Mark("other")
        let alone = ROICommandReach([[alias], [alias], [alias]], shown: 1)
        #expect(!alone.goesPastTheImage && alone.series.count == 1 && alone.imageCount == 1)
        let both = ROICommandReach([[alias, other], [alias], [alias]], shown: 1)
        #expect(both.others.map(\.name) == ["other"] && both.series.count == 2 && both.imageCount == 2)
    }

    @Test func anImagePastTheListsShowsNone() {
        #expect(!ROICommandReach<Mark>([], shown: 0).goesPastTheImage)
        #expect(ROICommandReach([[Mark("a")]], shown: 5).shown.isEmpty)
    }
}
