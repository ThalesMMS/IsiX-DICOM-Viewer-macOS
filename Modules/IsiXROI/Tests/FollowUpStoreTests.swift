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
import IsiXROI

/// Each test has a folder and a preference domain of its own.
final class FollowUpStoreTests {
    typealias History = LesionFollowUp.History
    let domain = "test.followup." + UUID().uuidString
    let preferences: UserDefaults
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store: FollowUpStore
    let name = FollowUpStore.links + "a/b+c="

    init() throws {
        preferences = try #require(UserDefaults(suiteName:domain))
        store = FollowUpStore(folder:folder,preferences:preferences)
    }
    deinit {
        preferences.removePersistentDomain(forName:domain)
        try? FileManager.default.removeItem(at:folder)
    }

    func history(_ previous: String = "a", _ current: String = "b", track: UUID = UUID()) -> History {
        var history = History()
        history.confirm(previous:[previous],current:[current],registration:"fixed",track:track,
                        revisions:[.init(key:previous,source:"at "+previous),.init(key:current,source:"at "+current)])
        return history
    }
    func files() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
    }

    /// Once the disc is ejected its copy is gone, and it is another at the next
    /// opening: neither the links nor the reports are in it.
    @Test func workOnADiscIsWithTheDefaultDatabase() {
        for (kind,name) in [(FollowUpFolder.journals,"Lesion Follow-up.noindex"),(.reports,"LinearReports.noindex")] {
            func path(_ active: String?, disc: Bool, _ standard: String?) -> String? {
                kind.url(active:active,isDiscCopy:disc,standard:standard)?.path
            }
            #expect(path("/tmp/disc 1",disc:true,"/data") == "/data/"+name)
            #expect(path("/tmp/disc 2",disc:true,"/data") == "/data/"+name)
            #expect(path("/data",disc:false,"/data") == "/data/"+name)
            #expect(path("/other",disc:false,"/data") == "/other/"+name)
            #expect(path("/tmp/disc 1",disc:true,nil) == nil && path(nil,disc:false,"/data") == nil && path("",disc:false,"/data") == nil)
        }
    }

    @Test func journalsAreFilesOfTheirFolder() throws {
        #expect(try store.read(name,as:History.self) == nil && store.names(FollowUpStore.links).isEmpty)
        let saved = history()
        try store.write(saved,name)
        #expect(try store.read(name,as:History.self)?.links == saved.links)
        #expect(preferences.object(forKey:name) == nil)
        let file = try #require(files().first)
        let mode = try FileManager.default.attributesOfItem(atPath:file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        // The names it lists lead to the same journals, and to those of one kind.
        #expect(try store.names(FollowUpStore.links).map { try store.read($0,as:History.self)?.links } == [saved.links])
        #expect(store.names(FollowUpStore.responses).isEmpty)
        #expect(throws:FollowUpStore.Failure.self) { try FollowUpStore(folder:nil,preferences:preferences).write(saved,name) }
    }

    @Test func journalOfThePreferencesMovesOnce() throws {
        var saved = history()
        let unlinked = saved.links[0]
        saved.unlink(unlinked)
        preferences.set(try JSONEncoder().encode(saved),forKey:name)
        // Listing and reading the journals of every exam moves none of them.
        #expect(store.names(FollowUpStore.links) == [name])
        #expect(try store.read(name,as:History.self)?.links == [])
        #expect(preferences.data(forKey:name) != nil)
        var taken = try #require(try store.take(name,as:History.self))
        #expect(preferences.object(forKey:name) == nil && store.names(FollowUpStore.links).count == 1)
        taken.undoLast()
        #expect(taken.links == [unlinked])
        // An older copy that comes back to the preferences is not the journal.
        try store.write(taken,name)
        preferences.set(try JSONEncoder().encode(History()),forKey:name)
        #expect(try store.take(name,as:History.self)?.links == [unlinked])
        #expect(store.names(FollowUpStore.links).count == 1)
    }

    @Test func journalStaysInThePreferencesWithoutAFolder() throws {
        let saved = history()
        preferences.set(try JSONEncoder().encode(saved),forKey:name)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o500])
        #expect(try store.take(name,as:History.self)?.links == saved.links)
        #expect(preferences.data(forKey:name) != nil)
    }

    let first = FollowUpExam(study:"1.2",series:"1.2.1",phase:0), second = FollowUpExam(study:"1.3",series:"1.3.1",phase:0)
    func former(_ patient: String = "P1", day: Double = 1) -> String {
        FollowUpExam.formerLinks(first,second,patient:patient,dates:(Date(timeIntervalSince1970:0),Date(timeIntervalSince1970:day*86400)))
    }

    @Test func linksOfTheFormerNameMoveOnce() throws {
        var saved = history()
        let unlinked = saved.links[0]
        saved.unlink(unlinked)
        preferences.set(try JSONEncoder().encode(saved),forKey:former())
        // Another pair of exams, or another series of these, never finds them.
        for (a,b) in [(first,FollowUpExam(study:"1.4",series:"1.4.1",phase:0)),(first,FollowUpExam(study:"1.3",series:"1.3.2",phase:0)),
                      (first,FollowUpExam(study:"1.3",series:"1.3.1",phase:1))] {
            let name = FollowUpExam.formerLinks(a,b,patient:"P1",dates:(Date(timeIntervalSince1970:0),Date(timeIntervalSince1970:86400)))
            #expect(try store.links(a,b,former:name) == nil)
        }
        var moved = try #require(try store.links(first,second,former:former()))
        #expect(preferences.object(forKey:former()) == nil)
        #expect(store.names(FollowUpStore.links).count == 1)
        moved.undoLast()
        #expect(moved.links == [unlinked])
        // Neither the ID nor the date leads to them from now on.
        #expect(former("P2",day:2) != former())
        #expect(try store.links(first,second,former:former("P2",day:2))?.links == [])
    }

    @Test func correctedDateCanTurnTheInterval() throws {
        let saved = history()
        try store.write(saved,FollowUpExam.links(first,second))
        let turned = try #require(try store.links(second,first,former:"none"))
        #expect(turned.links.map(\.previous) == [["b"]] && turned.links.map(\.current) == [["a"]])
        #expect(turned.links[0].track == saved.links[0].track && turned.links[0].sources == saved.links[0].sources)
        #expect(store.names(FollowUpStore.links).count == 1)
        #expect(try store.links(first,second,former:"none")?.links == saved.links)
    }

    @Test func oneTrackInEveryJournal() throws {
        let kept = UUID(), replaced = UUID(), other = UUID()
        let names = ["1-2","2-3","3-4","damaged"].map { FollowUpStore.links + $0 }
        try store.write(history("a","b",track:kept),names[0])
        try store.write(history("b","c",track:replaced),names[1])
        // The link of an interval that is not open, and one only an undo has.
        var unlinked = history("c","d",track:replaced)
        unlinked.unlink(unlinked.links[0])
        preferences.set(try JSONEncoder().encode(unlinked),forKey:names[2])
        preferences.set(Data("{".utf8),forKey:names[3])

        func reading(_ key: String, _ track: UUID) throws -> TargetResponse.Reading {
            let item = LesionFollowUp.Observation(key:key,unit:.mm,method:"ROI",value:20,center:[0,0,0],extent:[1,1,1])
            let choice = try #require(LesionFollowUp.ReportSelection(kind:.longAxis,category:.target,measurement:item,context:"viewer"))
            return try #require(TargetResponse.Reading(track:track,organ:.liver,selection:choice,item:item,reviewed:true))
        }
        func visit(_ day: Double, _ readings: [TargetResponse.Reading]) -> TargetResponse.Visit {
            .init(patient:"P",study:"\(day)",date:Date(timeIntervalSince1970:day*86400),thicknessMM:1,readings:readings,
                  nonTargets:.complete,newLesion:.absent)
        }
        var assessment = TargetResponse.Journal()
        try assessment.revise(baseline:visit(2,[reading("b",replaced)]),visits:[visit(3,[reading("c",replaced)])])
        assessment.review(try #require(assessment.current?.revision))
        let response = FollowUpStore.responses + "one"
        try store.write(assessment,response)

        #expect(try store.unify([replaced],as:kept))
        for name in names.prefix(3) {
            var journal = try #require(try store.read(name,as:History.self))
            if name == names[2] { journal.undoLast() }
            #expect(journal.links.map(\.track) == [kept])
        }
        let read = try #require(try store.read(response,as:TargetResponse.Journal.self)?.current)
        #expect((read.baseline.readings+read.visits[0].readings).map(\.track) == [kept,kept] && read.reviewedAt != nil)

        // Two lesions in one interval refuse it, and no journal is changed.
        var both = history("b","c",track:kept)
        both.confirm(previous:["e"],current:["f"],registration:"fixed",track:other)
        try store.write(both,names[1])
        #expect(try !store.unify([kept],as:other))
        #expect(try store.read(names[0],as:History.self)?.links.map(\.track) == [kept])
    }

    @Test func unreadableJournalIsNotAnEmptyOne() throws {
        try store.write(history(),name)
        let file = try #require(files().first), damaged = Data("{\"links\":[".utf8)
        try damaged.write(to:file)
        #expect(throws:FollowUpStore.Failure.unreadable) { try store.take(name,as:History.self) }
        #expect(try Data(contentsOf:file) == damaged)
        let other = FollowUpStore.links + "other"
        preferences.set(damaged,forKey:other)
        #expect(throws:FollowUpStore.Failure.unreadable) { try store.take(other,as:History.self) }
        #expect(preferences.data(forKey:other) == damaged)
        #expect(try files().count == 1)
        #expect(throws:FollowUpStore.Failure.unreadable) { try store.links(first,second,former:other) }
    }
}
