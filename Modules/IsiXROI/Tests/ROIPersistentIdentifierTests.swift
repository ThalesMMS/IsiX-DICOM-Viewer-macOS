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
@testable import IsiXROI

/// The identifier a ROI keeps across sessions: how the archive holds it
/// without a value more, what a reader that does not know it makes of it,
/// and which ROI of a viewer an identifier names.
@Suite struct ROIPersistentIdentifierTests {

    typealias Identifier = ROIPersistentIdentifier

    final class Item {}

    // MARK: The archive's last value

    @Test func anIdentifierIsArchivedAndReadBack() {
        let id = UUID()
        let text = Identifier.archived(link: .none, identifier: id)
        #expect(text == "isix-roi:" + id.uuidString)
        #expect(Identifier.identifier(archived: text) == id)
        #expect(Identifier.archived(link: .none, identifier: nil).isEmpty)
        #expect(Identifier.identifier(archived: nil) == nil && Identifier.identifier(archived: "") == nil)
    }

    /// The reader of the tie, which is the one the versions before the
    /// identifier have, takes an identifier for no tie: such a version opens
    /// the ROI as one without a tie.
    @Test func aReaderOfTiesTakesAnIdentifierForNoTie() {
        let text = Identifier.archived(link: .none, identifier: UUID())
        #expect(ROIRatioLink(archived: text) == ROIRatioLink.none)
    }

    @Test func textThatIsNoIdentifierGivesNone() {
        for text in ["isix-roi:", "isix-roi:not-a-uuid", "isix-roi:" + UUID().uuidString + "x", "1.2.840.113619.2.55", "isix-other:1"] {
            #expect(Identifier.identifier(archived: text) == nil)
        }
    }

    /// A tie stays in the archive as it was written before, and gives the
    /// ROI its identifier: the Length's own, and for a label one that
    /// follows from its two Lengths.
    @Test func aTiedROIKeepsItsTieAndIsNamedByIt() {
        let own = UUID(), other = UUID()
        let measure = ROIRatioLink.measure(own.uuidString)
        #expect(Identifier.archived(link: measure, identifier: own) == measure.archived)
        #expect(Identifier.identifier(archived: measure.archived) == own)
        // A copy of the Length holds another identifier, which the archive does not keep.
        #expect(Identifier.archived(link: measure, identifier: other) == measure.archived)

        let label = ROIRatioLink.label(numerator: own.uuidString, denominator: other.uuidString)
        let named = Identifier.identifier(tiedBy: label)
        #expect(named != nil && named == Identifier.identifier(archived: label.archived))
        #expect(named != Identifier.identifier(tiedBy: .label(numerator: other.uuidString, denominator: own.uuidString)))
        #expect(Identifier.identifier(tiedBy: .none) == nil)

        // A Length whose identifier is not a UUID is named from it all the same.
        let plain = Identifier.identifier(tiedBy: .measure("N-1"))
        #expect(plain != nil && plain == Identifier.identifier(tiedBy: .measure("N-1")) && plain != Identifier.identifier(tiedBy: .measure("N-2")))
    }

    /// The same text gives the same identifier in every process.
    @Test func aDerivedIdentifierIsFixed() {
        #expect(Identifier.derived(from: "ratio:a/b").uuidString == Identifier.derived(from: "ratio:a/b").uuidString)
        let bytes = Identifier.derived(from: "ratio:a/b").uuid
        #expect(bytes.6 >> 4 == 8 && bytes.8 >> 6 == 2)
        #expect(Identifier.derived(from: "").uuidString == "CBF29CE4-8422-8325-8422-2325CBF29CE4")
    }

    /// A Length that joins a ratio is named in it by the identifier it holds.
    @Test func aLengthJoinsARatioUnderItsOwnIdentifier() {
        let held = UUID()
        let joined = Identifier.measureIdentifier(holding: held)
        #expect(ROIRatioLink.isIdentifier(joined) && Identifier.identifier(tiedBy: .measure(joined)) == held)
        let fresh = Identifier.measureIdentifier(holding: nil)
        #expect(ROIRatioLink.isIdentifier(fresh) && fresh != Identifier.measureIdentifier(holding: nil))
    }

    // MARK: Through the archive coder

    static let end = "end of the ROI"

    func roundTrip(link: String?) -> (link: String?, inStep: Bool, values: Int) {
        let record = ROIArchiveRecord()
        record.type = 5
        record.points = []
        record.name = "length"
        record.link = link as NSString?
        let archiver = NSArchiver(forWritingWith: NSMutableData())
        ROIArchiveCoder.write(record, to: archiver)
        archiver.encode(Self.end as NSString)
        let data = archiver.archiverData as Data

        let unarchiver = NSUnarchiver(forReadingWith: data)!
        var refusal = ROIArchiveRefusal.none
        let read = ROIArchiveCoder.read(from: unarchiver, version: ROIArchiveRecord.currentVersion, pointClass: NSString.self,
                                        colorClass: NSString.self, refusal: &refusal)
        let inStep = (unarchiver.decodeObject() as? String) == Self.end

        // How many values the ROI is in the archive.
        let counter = NSUnarchiver(forReadingWith: data)!
        var values = 0
        while (counter.decodeObject() as? String) != Self.end { values += 1 }
        return (read?.link as String?, inStep && refusal == .none, values)
    }

    /// The identifier takes the place of the tie's text: the archive has the
    /// version and the number of values it had, which a reader that counts
    /// them needs, and reads back what was written.
    @Test func theArchiveKeepsItsVersionAndItsValues() {
        #expect(ROIArchiveRecord.currentVersion == 18)
        let id = UUID()
        let without = roundTrip(link: nil)
        let with = roundTrip(link: Identifier.archived(link: .none, identifier: id))
        let tied = roundTrip(link: ROIRatioLink.measure(id.uuidString).archived)
        #expect(without.inStep && with.inStep && tied.inStep)
        #expect(without.values == with.values && with.values == tied.values)
        #expect(without.link == nil && Identifier.identifier(archived: without.link) == nil)
        #expect(Identifier.identifier(archived: with.link) == id && ROIRatioLink(archived: with.link) == ROIRatioLink.none)
        #expect(Identifier.identifier(archived: tied.link) == id && ROIRatioLink(archived: tied.link) == .measure(id.uuidString))
    }

    @Test func automaticBrushLink() throws {
        var link = ROIStructureLink()
        #expect(!link.showsAxes)
        let group = link.group(named: "A")
        #expect(group != link.group(named: "B"))
        #expect(group != ROIStructureLink().group(named: "A"))
        #expect(ROIStructureLink.read(link.archived(identifier: nil))?.structure == link)
        link.showsAxes = true
        #expect(link.group(named: "A") == group)
        let identifier = UUID()
        let saved = roundTrip(link: link.archived(identifier: identifier))
        #expect(saved.inStep)
        let restored = try #require(ROIStructureLink.read(saved.link))
        #expect(restored.structure == link)
        #expect(restored.identifier == identifier)
        #expect(ROIRatioLink(archived: saved.link) == .none)
        let text = try #require(saved.link)
        #expect(ROIStructureLink.read(text + "invalid") == nil)
        #expect(ROIStructureLink.read(ROIPersistentIdentifier.archived(link: .none, identifier: identifier)) == nil)
    }

    @Test func onlyOriginalAutomaticMaskStyleIsMigrated() throws {
        func link(_ name: String, _ opacity: Float = 0.48) -> ROIStructureLink? {
            ROIStructureLink.legacy(name: name, opacity: opacity, format: "Structure %ld", anatomy: ["Spleen"])
        }
        let first = try #require(link("Structure 1 · Spleen"))
        #expect(!first.showsAxes)
        #expect(first == link("Structure 1 · Spleen"))
        #expect(first.id != link("Structure 2 · Spleen")?.id)
        #expect(link("Structure 1 · Spleen", 0.5) == nil)
        #expect(link("Structure 1 · Manual") == nil)
        #expect(link("Mask 1 · Spleen") == nil)
    }

    // MARK: The ROIs of a viewer by identifier

    @Test func aROIKeepsTheIdentifierItHoldsOrTakesANewOne() {
        var index = ROIIdentityIndex<Item>()
        let held = UUID(), minted = UUID()
        let first = Item(), second = Item()
        #expect(index.identifier(of: first, held: held, isPresent: { _ in true }) == held)
        #expect(index.identifier(of: second, held: nil, isPresent: { _ in true }, mint: { minted }) == minted)
        // Asked again, each answers the same.
        #expect(index.identifier(of: first, held: held, isPresent: { _ in true }, mint: { UUID() }) == held)
        #expect(index.identifier(of: second, held: minted, isPresent: { _ in true }, mint: { UUID() }) == minted)
        #expect(index.object(for: held) === first && index.object(for: minted) === second && index.count == 2)
    }

    /// What its tie suggests is taken when the ROI holds nothing.
    @Test func aTiedROITakesTheIdentifierOfItsTie() {
        var index = ROIIdentityIndex<Item>()
        let suggested = UUID(), held = UUID()
        let item = Item(), other = Item()
        #expect(index.identifier(of: item, held: nil, suggested: suggested, isPresent: { _ in true }) == suggested)
        #expect(index.identifier(of: other, held: held, suggested: suggested, isPresent: { _ in true }) == held)
    }

    /// A copy made through the archive holds its original's identifier:
    /// while the original is in the viewer the copy gets another.
    @Test func aCopyBesideItsOriginalGetsAnotherIdentifier() {
        var index = ROIIdentityIndex<Item>()
        let shared = UUID(), minted = UUID()
        let original = Item(), copy = Item()
        #expect(index.identifier(of: original, held: shared, isPresent: { _ in true }) == shared)
        #expect(index.identifier(of: copy, held: shared, isPresent: { $0 === original }, mint: { minted }) == minted)
        #expect(index.object(for: shared) === original && index.object(for: minted) === copy)
    }

    /// A ROI taken out and put back by an undo is another object with the
    /// same archive: it is the ROI it was.
    @Test func aROIPutBackIsTheROIItWas() {
        var index = ROIIdentityIndex<Item>()
        let id = UUID()
        let removed = Item(), restored = Item()
        #expect(index.identifier(of: removed, held: id, isPresent: { _ in true }) == id)
        #expect(index.identifier(of: restored, held: id, isPresent: { _ in false }, mint: { UUID() }) == id)
        #expect(index.object(for: id) === restored)
    }

    @Test func aROIThatIsGoneLeavesItsIdentifierFree() {
        var index = ROIIdentityIndex<Item>()
        let id = UUID()
        var gone: Item? = Item()
        #expect(index.identifier(of: gone!, held: id, isPresent: { _ in true }) == id)
        gone = nil
        #expect(index.object(for: id) == nil && index.count == 1)
        let next = Item()
        #expect(index.identifier(of: next, held: id, isPresent: { _ in true }, mint: { UUID() }) == id)
        #expect(index.count == 1 && index.object(for: id) === next)
    }

    @Test func wherAROIWasFoundIsKeptWithIt() {
        typealias Place = ROIIdentityIndex<Item>.Place
        var index = ROIIdentityIndex<Item>()
        let id = UUID()
        let item = Item()
        _ = index.identifier(of: item, held: id, place: Place(phase: 1, slice: 7), isPresent: { _ in true })
        #expect(index.place(for: id) == Place(phase: 1, slice: 7))
        // Asked without a place, the one known stays.
        _ = index.identifier(of: item, held: id, isPresent: { _ in true })
        #expect(index.place(for: id) == Place(phase: 1, slice: 7))
        index.note(Place(phase: 0, slice: 2), for: id)
        #expect(index.place(for: id) == Place(phase: 0, slice: 2))
        // Another object under the identifier starts without a place.
        let other = Item()
        _ = index.identifier(of: other, held: id, isPresent: { _ in false })
        #expect(index.place(for: id) == nil)
    }

    /// A ROI that leaves is forgotten by its address, which is all that can
    /// be read of it then; one that took its identifier meanwhile stays.
    @Test func aROIIsForgottenByItsAddress() {
        func address(_ item: Item) -> UInt { UInt(bitPattern: Unmanaged.passUnretained(item).toOpaque()) }
        var index = ROIIdentityIndex<Item>()
        let id = UUID()
        let removed = Item(), restored = Item()
        _ = index.identifier(of: removed, held: id, isPresent: { _ in true })
        _ = index.identifier(of: restored, held: id, isPresent: { _ in false })
        index.forget(id, objectAt: address(removed))
        #expect(index.object(for: id) === restored)
        index.forget(id, objectAt: address(restored))
        #expect(index.object(for: id) == nil && index.count == 0)
        index.forget(UUID(), objectAt: 0)
    }
}
