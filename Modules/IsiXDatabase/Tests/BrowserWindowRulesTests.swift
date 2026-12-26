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
import Testing
@testable import IsiXDatabase

private struct Facts: BrowserMenuFacts {
    var rows: [(type: Any?, locked: Any?)] = []
    var mergeableStudies = false
    var mergeableSeries = false
    var mergeableThumbnails = false
    var differentPatients = false
    var local = true
    var readOnly = false
    var thumbnailItem = false
    var listItem = false
    var listResponder = false
    var annotations = 0
    var tag = 0

    func selectedCount() -> Int { rows.count }
    func selectedType(at position: Int) -> Any? { rows[position].type }
    func selectedLocked(at position: Int) -> Any? { rows[position].locked }
    func selectedStudiesCanMerge() -> Bool { mergeableStudies }
    func selectedStudiesNeedUnification() -> Bool { differentPatients }
    func databaseIsLocal() -> Bool { local }
    func databaseIsReadOnly() -> Bool { readOnly }
    func firstSelectedHasItem() -> Bool { !rows.isEmpty }
    func firstSelectedStudyHasReport() -> Bool { false }
    func isImageTileMenu() -> Bool { false }
    func mainWindowIsViewer() -> Bool { false }
    func commentsAutoFill() -> Bool { true }
    func hasROIImages() -> Bool { false }
    func hasROIsOrKeyImages() -> Bool { false }
    func hasKeyImages() -> Bool { false }
    func isThumbnailMenuItem() -> Bool { thumbnailItem }
    func selectionHasLinkedFiles(fromThumbnails: Bool) -> Bool { fromThumbnails }
    func isListMenuItem() -> Bool { listItem }
    func firstResponderIsList() -> Bool { listResponder }
    func firstResponderIsHistory() -> Bool { false }
    func selectedSeriesCanMerge(fromThumbnails: Bool) -> Bool { fromThumbnails ? mergeableThumbnails : mergeableSeries }
    func itemTag() -> Int { tag }
    func annotationsMode() -> Int { annotations }
}

struct BrowserWindowRulesTests {
    @Test func seriesMergeChecksTheSelectionOfItsOwnMenu() {
        let series: (type: Any?, locked: Any?) = ("Series", nil)
        var facts = Facts(rows: [series, series], mergeableThumbnails: true, differentPatients: true)
        #expect(BrowserMenuValidation.validate(action: "mergeStudies:", containsDistantStudy: false, facts: facts)
                == .init(enabled: false, title: .mergeSelectedSeries))
        #expect(BrowserMenuValidation.validate(action: "unifyStudies:", containsDistantStudy: false, facts: facts).enabled)
        #expect(BrowserMenuValidation.validate(action: "mergeSeries:", containsDistantStudy: false, facts: facts).enabled)
        facts.mergeableSeries = true
        facts.mergeableThumbnails = false
        facts.differentPatients = false
        #expect(!BrowserMenuValidation.validate(action: "unifyStudies:", containsDistantStudy: false, facts: facts).enabled)
        #expect(BrowserMenuValidation.validate(action: "mergeStudies:", containsDistantStudy: false, facts: facts)
                == .init(enabled: true, title: .mergeSelectedSeries))
        #expect(!BrowserMenuValidation.validate(action: "mergeSeries:", containsDistantStudy: false, facts: facts).enabled)
    }

    @Test func studyMergeAndUnificationRequireDifferentSelections() {
        let study: (type: Any?, locked: Any?) = ("Study", nil)
        let series: (type: Any?, locked: Any?) = ("Series", nil)
        for rows in [[study, study], [study, series], [series, study, study]] {
            var facts = Facts(rows: rows)
            #expect(!BrowserMenuValidation.validate(action: "unifyStudies:", containsDistantStudy: false, facts: facts).enabled)
            facts.differentPatients = true
            #expect(BrowserMenuValidation.validate(action: "mergeStudies:", containsDistantStudy: false, facts: facts)
                    == .init(enabled: false, title: .mergeSelectedStudies))
            #expect(BrowserMenuValidation.validate(action: "unifyStudies:", containsDistantStudy: false, facts: facts).enabled)
            #expect(!BrowserMenuValidation.validate(action: "unifyStudies:", containsDistantStudy: true, facts: facts).enabled)
            facts.differentPatients = false
            facts.mergeableStudies = true
            #expect(!BrowserMenuValidation.validate(action: "unifyStudies:", containsDistantStudy: false, facts: facts).enabled)
            #expect(BrowserMenuValidation.validate(action: "mergeStudies:", containsDistantStudy: false, facts: facts)
                    == .init(enabled: true, title: .mergeSelectedStudies))
            #expect(!BrowserMenuValidation.validate(action: "mergeStudies:", containsDistantStudy: true, facts: facts).enabled)
        }
    }

    /// Asked by the menus and by the toolbar, whose Anonymize stayed enabled in a shared database.
    @Test func anonymizingNeedsALocalDatabase() {
        let study: (type: Any?, locked: Any?) = ("Study", NSNumber(value: false))
        #expect(BrowserMenuValidation.needsLocalDatabase("anonymizeDICOM:"))
        #expect(!BrowserMenuValidation.needsLocalDatabase("exportDICOMFile:"))
        #expect(!BrowserMenuValidation.validate(action: "anonymizeDICOM:", containsDistantStudy: false, facts: Facts(rows: [study], local: false)).enabled)
        #expect(BrowserMenuValidation.validate(action: "anonymizeDICOM:", containsDistantStudy: false, facts: Facts(rows: [study])).enabled)
    }

    @Test func menuCommandsFollowTheSelection() {
        let study: (type: Any?, locked: Any?) = ("Study", NSNumber(value: false))
        let series: (type: Any?, locked: Any?) = ("Series", nil)
        #expect(!BrowserMenuValidation.validate(action: "viewerDICOM:", containsDistantStudy: false, facts: Facts()).enabled)
        #expect(BrowserMenuValidation.validate(action: "querySelectedStudy:", containsDistantStudy: true, facts: Facts(rows: [study])).enabled)
        #expect(!BrowserMenuValidation.validate(action: "retrieveSelectedPODStudies:", containsDistantStudy: false, facts: Facts(rows: [study])).enabled)
        #expect(!BrowserMenuValidation.validate(action: "delItem:", containsDistantStudy: false, facts: Facts(rows: [study], readOnly: true)).enabled)
        #expect(!BrowserMenuValidation.validate(action: "addAlbum:", containsDistantStudy: false, facts: Facts(local: false)).enabled)
        #expect(BrowserMenuValidation.validate(action: "importSurgicalProcedureLog:", containsDistantStudy: false, facts: Facts()).enabled)
        #expect(!BrowserMenuValidation.validate(action: "importSurgicalProcedureLog:", containsDistantStudy: false, facts: Facts(readOnly: true)).enabled)
        #expect(!BrowserMenuValidation.validate(action: "importSurgicalProcedureLog:", containsDistantStudy: false, facts: Facts(local: false)).enabled)

        let merge = BrowserMenuValidation.validate(action: "mergeStudies:", containsDistantStudy: false, facts: Facts(rows: [series]))
        #expect(merge == .init(enabled: false, title: .mergeSelectedSeries))
        #expect(BrowserMenuValidation.validate(action: "mergeStudies:", containsDistantStudy: false, facts: Facts(rows: [study])) == .init(enabled: false, title: .mergeSelectedStudies))

        #expect(BrowserMenuValidation.validate(action: "delItem:", containsDistantStudy: false, facts: Facts(rows: [study])).title == .deleteSelectedSeriesThumbnails)
        #expect(BrowserMenuValidation.validate(action: "delItem:", containsDistantStudy: false, facts: Facts(rows: [study], listResponder: true)).title == .deleteSelectedLines)
        #expect(BrowserMenuValidation.validate(action: "delItem:", containsDistantStudy: false, facts: Facts(rows: [study], listItem: true)).title == .deleteSelectedLines)
        // A thumbnail's menu deletes the thumbnails, and says so, with the list focused too.
        #expect(BrowserMenuValidation.validate(action: "delItem:", containsDistantStudy: false, facts: Facts(rows: [study], thumbnailItem: true, listResponder: true)).title == .deleteSelectedSeriesThumbnails)
        #expect(StudyDeletion.deletesThumbnails(hasSender: true, thumbnailsAsked: { true }, listAsked: { true }))
        #expect(!StudyDeletion.deletesThumbnails(hasSender: true, thumbnailsAsked: { false }, listAsked: { true }))
        #expect(StudyDeletion.deletesThumbnails(hasSender: true, thumbnailsAsked: { false }, listAsked: { false }))
        #expect(!StudyDeletion.deletesThumbnails(hasSender: false, thumbnailsAsked: { false }, listAsked: { false }))

        #expect(BrowserMenuValidation.validate(action: "lockStudies:", containsDistantStudy: false, facts: Facts(rows: [series, study])).enabled)
        #expect(!BrowserMenuValidation.validate(action: "unlockStudies:", containsDistantStudy: false, facts: Facts(rows: [series, study])).enabled)
        #expect(BrowserMenuValidation.validate(action: "annotMenu:", containsDistantStudy: false, facts: Facts(annotations: 2, tag: 2)).checked == true)
        #expect(BrowserMenuValidation.validate(action: "copyToDBFolder:", containsDistantStudy: false, facts: Facts(rows: [study], thumbnailItem: true)).enabled)
    }

    @Test func keysAndModifiers() {
        #expect(BrowserKeyCommand.of(character: 0x7F) == .delete)
        #expect(BrowserKeyCommand.of(character: 0x0D) == .open)
        #expect(BrowserKeyCommand.of(character: 0x20) == .toggleAnimation)
        #expect(BrowserKeyCommand.of(character: 0x41) == .typeSelect)
        #expect(BrowserModifierKeys.eventFlags(carbonModifiers: 0x0100 | 0x0800) == (1 << 20 | 1 << 19))
        #expect(BrowserModifierKeys.eventFlags(carbonModifiers: 0x0400) == 0)
    }

    @Test func animationOfTheSelectedRow() {
        #expect(PreviewAnimation.frames(type: "Series", seriesImageCount: { 1 }, firstImageFrames: { NSNumber(value: 12) }, studyImages: { nil })
                == .slider(animate: true, images: 12))
        #expect(PreviewAnimation.frames(type: "Series", seriesImageCount: { 3 }, firstImageFrames: { nil }, studyImages: { nil })
                == .slider(animate: true, images: 3))
        #expect(PreviewAnimation.frames(type: "Study", seriesImageCount: { 0 }, firstImageFrames: { nil }, studyImages: { nil }) == .refresh)
        #expect(PreviewAnimation.frames(type: "Study", seriesImageCount: { 0 }, firstImageFrames: { nil }, studyImages: { (1, { "1" as NSString }) })
                == .slider(animate: false, images: 1))
        #expect(PreviewAnimation.sliderChange(animate: true, sliderEnabled: true, images: 4) == .keep)
        #expect(PreviewAnimation.sliderChange(animate: false, sliderEnabled: true, images: 4) == .disable)
    }

    @Test func frameTheSliderShows() {
        #expect(PreviewAnimation.frameCount(images: 0, firstImageFrames: { nil }) == 0)
        #expect(PreviewAnimation.frameCount(images: 1, firstImageFrames: { nil }) == 1)
        #expect(PreviewAnimation.frameCount(images: 1, firstImageFrames: { NSNumber(value: 12) }) == 12)
        #expect(PreviewAnimation.frameCount(images: 3, firstImageFrames: { NSNumber(value: 12) }) == 3)
        // Several images: the one the slider is on, and nothing past them.
        #expect(PreviewAnimation.sliderFrame(images: 3, firstImageFrames: { nil }, position: 2) == .image(2))
        #expect(PreviewAnimation.sliderFrame(images: 3, firstImageFrames: { NSNumber(value: 9) }, position: 3) == nil)
        #expect(PreviewAnimation.sliderFrame(images: 3, firstImageFrames: { nil }, position: -1) == nil)
        // One image of one frame, whatever its row says of a file that states no Number of Frames.
        for frames: Any? in [NSNumber(value: 0), NSNumber(value: 1), nil, "0" as NSString, NSNumber(value: -1)] {
            #expect(PreviewAnimation.sliderFrame(images: 1, firstImageFrames: { frames }, position: 0) == .image(0))
            #expect(PreviewAnimation.sliderFrame(images: 1, firstImageFrames: { frames }, position: 1) == nil)
        }
        // One image of several frames: the frame the slider is on.
        #expect(PreviewAnimation.sliderFrame(images: 1, firstImageFrames: { NSNumber(value: 12) }, position: 7) == .frame(7, of: 12))
        #expect(PreviewAnimation.sliderFrame(images: 1, firstImageFrames: { "2" as NSString }, position: 0) == .frame(0, of: 2))
        // No image.
        #expect(PreviewAnimation.sliderFrame(images: 0, firstImageFrames: { NSNumber(value: 4) }, position: 0) == nil)
    }

    @Test func savedSortSearchMenuAndDefaultDatabase() {
        #expect(ListSort.restored(saved: nil, isVisible: { _ in true }) == .byName)
        #expect(ListSort.restored(saved: ["key": "date", "order": NSNumber(value: false)], isVisible: { _ in true }) == .saved(key: "date", ascending: false))
        #expect(ListSort.restored(saved: ["key": "date"], isVisible: { _ in false }) == .byName)
        #expect(ListSort.saved(ascending: true, key: nil) == ["order": NSNumber(value: true)])
        #expect(SearchMenuTemplate.seriesDescriptionIndex(itemCount: 6, indexOfTag4: 3) == 4)
        #expect(SearchMenuTemplate.seriesDescriptionIndex(itemCount: 2, indexOfTag4: -1) == 0)
        #expect(DefaultDatabase.needsReset(shown: nil, defaultPath: "/a"))
        #expect(!DefaultDatabase.needsReset(shown: "/a", defaultPath: "/a"))
        #expect(PreviewReuse.index(count: 3, path: { ["/a", "/b", "/b"][$0] as NSString }, frame: { [0, 0, 2][$0] as NSNumber },
                                   pathToFind: "/b", frameNumber: 2) == 2)
    }

    @Test func aThumbnailTagOutsideTheRowsNamesNone() {
        // The placeholders of series left out count down from -1000.
        #expect(ThumbnailCellTag.rowIndex(tag: 0, count: 3) == 0)
        #expect(ThumbnailCellTag.rowIndex(tag: 2, count: 3) == 2)
        #expect(ThumbnailCellTag.rowIndex(tag: 3, count: 3) == nil)
        #expect(ThumbnailCellTag.rowIndex(tag: -1000, count: 3) == nil)
        #expect(ThumbnailCellTag.rowIndex(tag: -1, count: 3) == nil)
        #expect(ThumbnailCellTag.rowIndex(tag: 0, count: 0) == nil)
        #expect(ThumbnailCellTag.rows(tags: [1, -1000, 0, -1001, 7], of: ["a", "b", "c"]) == ["b", "a"])
        #expect(ThumbnailCellTag.rows(tags: [-1000], of: ["a"]).isEmpty)
    }
}
