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

struct TargetResponseTests {
    typealias R = TargetResponse
    let track = UUID(uuidString:"11111111-1111-1111-1111-111111111111")!

    func reading(_ value: Double, organ: R.Organ = .liver, state: R.Value? = nil, id: UUID? = nil) throws -> R.Reading {
        let item = LesionFollowUp.Observation(key:"\(value)",unit:.mm,method:"ROI",value:value,center:[0,0,0],extent:[1,1,1])
        let choice = try #require(LesionFollowUp.ReportSelection(kind:organ == .lymphNodes ? .shortAxis : .longAxis,
            category:.target,measurement:item,context:"viewer"))
        return try #require(R.Reading(track:id ?? track,organ:organ,selection:choice,item:item,reviewed:true,state:state))
    }
    func visit(_ day: Int, _ readings: [R.Reading], _ others: R.NonTargets = .complete,
               _ new: R.NewLesion = .absent, patient: String = "A", thickness: Double = 5) -> R.Visit {
        .init(patient:patient,study:"visit \(day)",date:Date(timeIntervalSince1970:Double(day)*86400),
              thicknessMM:thickness,readings:readings,nonTargets:others,newLesion:new)
    }
    func result(_ baseline: Double, _ current: Double, minimum: Double? = nil,
                organ: R.Organ = .liver, state: R.Value? = nil) throws -> R.Result {
        var follow = [try visit(2,[reading(current,organ:organ,state:state)])]
        if let minimum { follow.append(try visit(1,[reading(minimum,organ:organ)])) }
        let episode = try R.Episode(baseline:visit(0,[reading(baseline,organ:organ)]),visits:follow)
        return try #require(episode.calculate().last)
    }

    @Test func baselineLimits() throws {
        for (value,organ) in [(14.9,R.Organ.lymphNodes),(9.9,.lung)] {
            #expect(throws:R.Limitation.invalidBaseline) { try result(value,9,organ:organ) }
        }
        #expect(try result(10,10).overall == .SD)
        #expect(try result(15,15,organ:.lymphNodes).overall == .SD)
        #expect(throws:R.Limitation.noTargets) { try R.Episode(baseline:visit(0,[]),visits:[]) }
        for organs in [[R.Organ.lung,.lung,.lung],[.lymphNodes,.lymphNodes,.lymphNodes],
                       [.lung,.liver,.lung,.kidney,.liver,.kidney]] {
            let targets = try organs.map { try reading(16,organ:$0,id:UUID()) }
            #expect(throws:R.Limitation.tooManyTargets) { try R.Episode(baseline:visit(0,targets),visits:[]) }
        }
        let base = try visit(0,[reading(30)])
        #expect(throws:R.Limitation.conflictingIdentity) {
            try R.Episode(baseline:base,visits:[visit(1,[reading(20)],patient:"B")])
        }
        #expect(throws:R.Limitation.unsupportedAcquisition) {
            try R.Episode(baseline:base,visits:[visit(1,[reading(20)],thickness:5.1)])
        }
        for (kind,unit) in [(LesionFollowUp.ReportSelection.Kind.area,LesionFollowUp.Unit.area),(.volume,.mL),(.distance,.mm),(.longAxis,.mm)] {
            let item = LesionFollowUp.Observation(key:"r",unit:unit,method:"ROI",value:30,center:[0,0,0],extent:[1,1,1])
            let choice = try #require(LesionFollowUp.ReportSelection(kind:kind,category:.target,measurement:item,context:"viewer"))
            #expect(R.Reading(track:track,organ:.liver,selection:choice,item:item,reviewed:kind != .longAxis) == nil)
        }
    }

    @Test func targetThresholds() throws {
        #expect(try result(100,70).targets == .PR)
        #expect(try result(100,70.1).targets == .SD)
        #expect(try result(20,24).targets == .SD)
        #expect(try result(20,25).targets == .PD)
        #expect(try result(100,60,minimum:50).targets == .PD)
        #expect(try result(15,9.9,organ:.lymphNodes).targets == .CR)
        #expect(try result(15,10,organ:.lymphNodes).targets == .PR)
        #expect(try result(15,2).sum == 2)
        #expect(try result(15,2,state:.tooSmall).sum == 5)
        #expect(try result(15,2,state:.missing).sum == nil)
        #expect(try result(15,2,state:.disappeared).sum == 0)
        // Too small to measure is below the limit of a node, and is a lesion still present elsewhere.
        #expect(try result(16,2,organ:.lymphNodes,state:.tooSmall).targets == .CR)
        #expect(try result(16,2,organ:.lymphNodes,state:.tooSmall).overall == .CR)
        #expect(try result(16,2,state:.tooSmall).targets == .PR)
        #expect(try result(16,2,organ:.lymphNodes,state:.missing).targets == .NE)
        let node = UUID()
        let both = try visit(0,[reading(30),reading(16,organ:.lymphNodes,id:node)])
        for (liver,expected) in [(R.Value.disappeared,R.Response.CR),(.tooSmall,.PR),(.missing,.NE)] {
            let follow = try visit(1,[reading(2,state:liver),reading(2,organ:.lymphNodes,state:.tooSmall,id:node)])
            #expect(try R.Episode(baseline:both,visits:[follow]).calculate().last?.targets == expected)
        }
        let base = try visit(0,[reading(20)])
        for (other,reason) in [(R.NonTargets.complete,R.Limitation.reappearance),(.persistent,.zeroNadir)] {
            let follow = try [visit(1,[reading(2,state:.disappeared)],other),visit(2,[reading(5)])]
            let last = try R.Episode(baseline:base,visits:follow).calculate().last
            #expect(last?.limitation == reason && last?.overall == .NE)
        }
        // After a complete response with a node of 8 mm: the sum of the node grows, the liver reappears.
        let targets = try visit(0,[reading(30),reading(20,organ:.lymphNodes,id:node)])
        let gone = try visit(1,[reading(2,state:.disappeared),reading(8,organ:.lymphNodes,id:node)])
        let cases: [(R.Value?,Double,R.Value?,R.Response,R.Limitation?)] = [
            (.disappeared,30,nil,.PD,nil),(.missing,30,nil,.PD,nil),
            (.disappeared,11,nil,.NE,.reappearance),(.missing,11,nil,.NE,nil),
            (nil,30,nil,.NE,.reappearance),(nil,30,.missing,.NE,.reappearance),
            (.tooSmall,8,nil,.NE,.reappearance)
        ]
        for (liver,size,state,expected,reason) in cases {
            let now = try visit(2,[reading(30,state:liver),reading(size,organ:.lymphNodes,state:state,id:node)])
            let results = try R.Episode(baseline:targets,visits:[gone,now]).calculate()
            #expect(results[0].overall == .CR && results[1].nadir == 8)
            #expect(results[1].targets == expected && results[1].overall == expected && results[1].limitation == reason)
        }
    }

    @Test func timePointTable() throws {
        let base = try visit(0,[reading(100)])
        let cases: [(Double?,R.NonTargets,R.NewLesion,R.Response)] = [
            (0,.complete,.absent,.CR),(0,.persistent,.absent,.PR),(0,.notEvaluated,.absent,.PR),
            (70,.complete,.absent,.PR),(70,.notEvaluated,.absent,.PR),(80,.persistent,.absent,.SD),
            (80,.notEvaluated,.absent,.SD),(nil,.complete,.absent,.NE),(125,.notEvaluated,.absent,.PD),
            (nil,.progressing,.absent,.PD),(nil,.notEvaluated,.unequivocal,.PD),
            (70,.complete,.indeterminate,.NE),(125,.complete,.indeterminate,.PD)
        ]
        for (value,others,new,expected) in cases {
            let readings = try value.map { [try reading($0,state:$0 == 0 ? .disappeared : nil)] } ?? []
            let result = try R.Episode(baseline:base,visits:[visit(1,readings,others,new)]).calculate()
            #expect(result.first?.overall == expected)
        }
    }

    func entry(_ key: String, _ mm: Double) -> R.Roster.Entry {
        .init(item:.init(key:key,unit:.mm,method:"ROI",value:mm,center:[0,0,0],extent:[1,1,1]),
              revision:.init(key:key,source:"source "+key))
    }
    /// The journal of an interval with these pairs, reviewed as targets.
    func links(_ pairs: [(R.Roster.Entry,R.Roster.Entry,UUID)], category: LesionFollowUp.ReportSelection.Category = .target)
        throws -> LesionFollowUp.History {
        var history = LesionFollowUp.History()
        for (left,right,track) in pairs {
            let revisions = [left.revision,right.revision]
            let confirmed = history.confirm(previous:[left.revision.key],current:[right.revision.key],registration:"r",
                                            track:track,revisions:revisions)
            let choices = try [left,right].map {
                try #require(LesionFollowUp.ReportSelection(kind:.longAxis,category:category,measurement:$0.item,context:"viewer"))
            }
            let link = try #require(history.links.last)
            let selected = history.select(choices[0],choices[1],for:link,revisions:revisions)
            try #require(confirmed && selected)
        }
        return history
    }

    @Test func targetWithNothingMeasuredNow() throws {
        let last = try reading(40)
        #expect(R.Reading(after:last,state:.tooSmall) == nil && R.Reading(after:last,state:.length(40)) == nil)
        let gone = try #require(R.Reading(after:last,state:.disappeared))
        #expect(!gone.measured && last.measured && gone.revision == last.revision && gone.organ == last.organ)
        let restored = try JSONDecoder().decode(R.Reading.self,from:JSONEncoder().encode(gone))
        #expect(restored == gone && !restored.measured)
        // What earlier versions stored says nothing of it, and is of a measurement.
        let stored = Data(#"{"track":"11111111-1111-1111-1111-111111111111","organ":"liver","revision":"k","value":{"disappeared":{}}}"#.utf8)
        let old = try JSONDecoder().decode(R.Reading.self,from:stored)
        #expect(old.measured && old.value == .disappeared)
    }

    /// Two metastases of 40 mm, one of which is gone in the second exam and has
    /// nothing drawn there, followed to a third exam.
    @Test func targetGoneFromTheLaterExam() throws {
        let kept = [entry("kept 1",40),entry("kept 2",40),entry("kept 3",30)], gone = entry("gone 1",40)
        let history = try links([(kept[0],kept[1],track)])
        let short = entry("short",9)
        let roster = R.Roster(history:history,active:history.links,preceding:[],earlier:[kept[0],gone,short],later:[kept[1]],episode:nil)
        #expect(roster.subjects.map(\.revision) == ["kept 1","gone 1"])
        let lost = roster.subjects[1]
        #expect(lost.evidence == .earlier(nil) && lost.answers == [.disappeared,.missing,.notTarget])
        // No response while one of them has no state.
        #expect(throws:R.Unanswered(open:[lost.track],unreviewed:[])) {
            try roster.readings(continuing:false,[track:(.liver,.measured)])
        }
        #expect(throws:R.Unanswered(open:[track,lost.track],unreviewed:[])) {
            try roster.readings(continuing:false,[track:(nil,.measured),lost.track:(.liver,.measured)])
        }
        let alone = try roster.readings(continuing:false,[track:(.liver,.measured),lost.track:(nil,.notTarget)])
        #expect(alone.baseline.count == 1)
        let first = try roster.readings(continuing:false,[track:(.liver,.measured),lost.track:(.liver,.disappeared)])
        var journal = R.Journal()
        try journal.revise(baseline:visit(1,first.baseline),visits:[visit(2,first.current)])
        let result = try #require(journal.current?.calculate().last)
        #expect(result.baseline == 80 && result.sum == 40 && result.overall == .PR)

        // Stored, and continued in the next exam, which has nothing of it either.
        journal = try JSONDecoder().decode(R.Journal.self,from:JSONEncoder().encode(journal))
        let episode = try #require(journal.current)
        let next = try links([(kept[1],kept[2],track)])
        let onward = R.Roster(history:next,active:next.links,preceding:history.links,earlier:[kept[1]],later:[kept[2]],episode:episode)
        #expect(onward.subjects.map(\.track) == [track,lost.track] && onward.subjects.map(\.organ) == [.liver,.liver])
        #expect(onward.subjects[1].evidence == .neither)
        #expect(throws:R.Unanswered(open:[lost.track],unreviewed:[])) {
            try onward.readings(continuing:true,[track:(.liver,.measured),lost.track:(.liver,nil)])
        }
        #expect(throws:R.Limitation.conflictingIdentity) {
            try onward.readings(continuing:true,[track:(.lung,.measured),lost.track:(.liver,.disappeared)])
        }
        let second = try onward.readings(continuing:true,[track:(.liver,.measured),lost.track:(.liver,.disappeared)])
        try journal.revise(baseline:episode.baseline,visits:episode.visits+[visit(3,second.current)])
        #expect(try journal.current?.calculate().map(\.sum) == [40,30])
        // A new baseline cannot have what the earlier exam does not.
        #expect(try onward.readings(continuing:false,[track:(.liver,.measured)]).baseline.map(\.track) == [track])
    }

    /// Two metastases of 40 mm, one of which was not assessed, or was gone, in the
    /// second exam, and has 30 mm in the third.
    @Test(arguments:[(R.Answer.missing,[nil,70] as [Decimal?],R.Response.SD),(.disappeared,[40,70],.PD)])
    func targetMeasuredAgain(answer: R.Answer, sums: [Decimal?], response: R.Response) throws {
        let kept = (1...4).map { entry("kept \($0)",40) }, lost = entry("lost 1",40), back = entry("back 3",30), later = entry("back 4",20)
        let area = R.Roster.Entry(item:.init(key:"area",unit:.area,method:"ROI",value:90,center:[0,0,0],extent:[1,1,1]),
                                  revision:.init(key:"area",source:"source area"))
        let first = try links([(kept[0],kept[1],track)]), second = try links([(kept[1],kept[2],track)])
        let start = R.Roster(history:first,active:first.links,preceding:[],earlier:[kept[0],lost],later:[kept[1]],episode:nil)
        let target = start.subjects[1].track
        let begun = try start.readings(continuing:false,[track:(.liver,.measured),target:(.liver,answer)])
        let episode = try R.Episode(baseline:visit(1,begun.baseline),visits:[visit(2,begun.current)])

        let roster = R.Roster(history:second,active:second.links,preceding:first.links,earlier:[kept[1]],later:[kept[2],area,back],episode:episode)
        #expect(roster.subjects.map(\.track) == [track,target] && roster.subjects[0].measurements.isEmpty)
        #expect(roster.subjects[1].measurements == ["back 3"] && roster.subjects[1].answers == [.measured,.disappeared,.missing])
        let choices: [UUID:(organ: R.Organ?, answer: R.Answer?)] = [track:(.liver,.measured),target:(.liver,.measured)]
        // The reader says which measurement it is, and not that of the other lesion.
        for chosen in [[:],[target:"kept 3"]] {
            #expect(throws:R.Unanswered(open:[target],unreviewed:[])) { try roster.readings(continuing:true,choices,measurements:chosen) }
        }
        let now = try roster.readings(continuing:true,choices,measurements:[target:"back 3"]).current
        #expect(now.map(\.value) == [.length(40),.length(30)] && now[1].measured && now[1].revision == "back 3")
        let onward = try R.Episode(baseline:episode.baseline,visits:episode.visits+[visit(3,now)])
        #expect(try onward.calculate().map(\.sum) == sums && onward.calculate().last?.overall == response)

        // It stands while its measurement does, and is not the pair of another lesion.
        let prior = begun.current[1], before = [kept[1].revision]
        #expect(second.supports(now[1],after:prior,active:second.links,earlier:before,later:[back.revision]))
        #expect(!second.supports(now[1],after:prior,active:second.links,earlier:before,later:[kept[2].revision]))
        let other = try links([(kept[1],back,track)])
        #expect(!other.supports(now[1],after:prior,active:other.links,earlier:before,later:[back.revision]))

        // Followed from there on, by a pair with a track of its own.
        let third = try links([(kept[2],kept[3],track),(back,later,UUID())])
        let next = R.Roster(history:third,active:third.links,preceding:second.links,earlier:[kept[2],back],later:[kept[3],later],episode:onward)
        #expect(next.subjects.map(\.track) == [track,target] && next.subjects.map(\.organ) == [.liver,.liver])
        let last = try next.readings(continuing:true,choices).current
        #expect(try R.Episode(baseline:onward.baseline,visits:onward.visits+[visit(4,last)]).calculate().last?.sum == 60)
        #expect(third.supports(last[1],after:now[1],active:third.links,earlier:[kept[2],back].map(\.revision),later:[kept[3],later].map(\.revision)))
    }

    /// One measurement cannot be the one with which two targets came back.
    @Test func measurementOfOneTarget() throws {
        let old = [entry("one",40),entry("two",40)], back = entry("back",30), none = LesionFollowUp.History()
        let start = R.Roster(history:none,active:[],preceding:[],earlier:old,later:[],episode:nil), tracks = start.subjects.map(\.track)
        let begun = try start.readings(continuing:false,[tracks[0]:(.liver,.missing),tracks[1]:(.liver,.missing)])
        let episode = try R.Episode(baseline:visit(1,begun.baseline),visits:[visit(2,begun.current)])
        let roster = R.Roster(history:none,active:[],preceding:[],earlier:[],later:[back],episode:episode)
        #expect(throws:R.Limitation.conflictingIdentity) {
            try roster.readings(continuing:true,[tracks[0]:(.liver,.measured),tracks[1]:(.liver,.measured)],measurements:[tracks[0]:"back",tracks[1]:"back"])
        }
    }

    /// Without a measurement in the later exam, a target is known by what it was
    /// in the interval before. One that is paired but not reviewed is not gone.
    @Test func targetsOfTheEarlierExam() throws {
        let first = entry("first",40), second = entry("second",30), third = entry("third",20)
        let before = try links([(first,second,track)])
        let known = try R.Roster(history:before,active:before.links,preceding:[],earlier:[first],later:[second],episode:nil)
            .readings(continuing:false,[track:(.liver,.measured)])
        let episode = try R.Episode(baseline:visit(1,known.baseline),visits:[visit(2,known.current)])
        let none = LesionFollowUp.History()
        for known in [nil,episode] {
            let roster = R.Roster(history:none,active:[],preceding:before.links,earlier:[second],later:[],episode:known)
            #expect(roster.subjects.map(\.track) == [track] && roster.subjects[0].evidence == .earlier(before.links[0].report))
            let answers = [track:(organ:R.Organ?.some(.liver),answer:R.Answer?.some(.disappeared))]
            #expect(try roster.readings(continuing:known != nil,answers).current.map(\.value) == [.disappeared])
        }
        // "Not a target" leaves nothing out of an episode that has it.
        let roster = R.Roster(history:none,active:[],preceding:[],earlier:[second],later:[],episode:episode)
        #expect(throws:R.Unanswered(open:[track],unreviewed:[])) {
            try roster.readings(continuing:true,[track:(.liver,.notTarget)])
        }
        // Reviewed as something else, it is nobody's target.
        let other = try links([(first,second,track)],category:.nonTarget)
        #expect(R.Roster(history:none,active:[],preceding:other.links,earlier:[second],later:[],episode:nil).subjects.isEmpty)
        // Paired, but the pair is not of two targets, or awaits its review.
        let pair = try links([(second,third,track)],category:.nonTarget)
        let unreviewed = R.Roster(history:pair,active:pair.links,preceding:before.links,earlier:[second],later:[third],episode:episode)
        #expect(throws:R.Unanswered(open:[],unreviewed:[track])) { try unreviewed.readings(continuing:true,[:]) }
        let target = try links([(second,third,track)])
        let pending = R.Roster(history:target,active:[],preceding:[],earlier:[second],later:[third],episode:nil)
        #expect(throws:R.Unanswered(open:[],unreviewed:[track])) { try pending.readings(continuing:false,[:]) }
        // A target of the interval before whose new pair has no type yet is not
        // left out of a new baseline either, unless the pair says it is no target.
        var untyped = LesionFollowUp.History()
        let confirmed = untyped.confirm(previous:["second"],current:["third"],registration:"r",track:track,
                                        revisions:[second.revision,third.revision])
        try #require(confirmed)
        for (history,open) in try [(untyped,[track]),(links([(second,third,track)],category:.unspecified),[track]),(pair,[])] {
            let roster = R.Roster(history:history,active:history.links,preceding:before.links,earlier:[second],later:[third],episode:nil)
            #expect(roster.subjects.map(\.track) == open)
            guard !open.isEmpty else { continue }
            #expect(throws:R.Unanswered(open:[],unreviewed:open)) { try roster.readings(continuing:false,[:]) }
        }
        // The measurement it was paired with was deleted.
        let deleted = R.Roster(history:target,active:[],preceding:[],earlier:[second],later:[],episode:nil)
        #expect(deleted.subjects.map(\.evidence) == [.earlier(target.links[0].priorReport)] && deleted.subjects[0].track == track)
    }

    /// The patient of a visit is what it was called then, and finds nothing.
    @Test func journalIsFoundByItsExams() throws {
        let domain = "test.response." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName:domain))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            preferences.removePersistentDomain(forName:domain)
            try? FileManager.default.removeItem(at:folder)
        }
        let store = FollowUpStore(folder:folder,preferences:preferences)
        func journal(_ days: [Int], patient: String) throws -> R.Journal {
            var journal = R.Journal()
            let visits = try days.map { try visit($0,[reading(30)],patient:patient) }
            try journal.revise(baseline:visits[0],visits:Array(visits.dropFirst()))
            return journal
        }
        func found(_ earlier: Int, _ later: Int, open: [Int] = []) -> String? {
            store.response(earlier:"visit \(earlier)",later:"visit \(later)",open:Set(open.map { "visit \($0)" })).found?.name
        }
        let names = ["one","two"].map { FollowUpStore.responses + $0 }
        // One of an earlier version, still in the preferences, and one of now.
        preferences.set(try JSONEncoder().encode(journal([1,2],patient:"one")),forKey:names[0])
        #expect(found(1,2) == names[0] && found(2,3) == names[0] && found(3,4,open:[1,2,3,4]) == names[0])
        // Not that of other exams, whoever they are of.
        #expect(found(3,4) == nil)
        try store.write(journal([5,6],patient:"one"),names[1])
        #expect(found(5,6).map { $0.hasSuffix("two") } == true && found(1,2) == names[0] && found(7,8) == nil)
        // Of two that hold an exam, the one with both, and then the one to continue.
        let restarted = FollowUpStore.responses + "restarted"
        try store.write(journal([2,3],patient:"other"),restarted)
        #expect(found(2,3) == restarted && found(1,2) == names[0] && found(2,4) == names[0])
        #expect(!store.response(earlier:"visit 7",later:"visit 8",open:[]).unreadable)
        preferences.set(Data("{".utf8),forKey:FollowUpStore.responses + "damaged")
        let none = store.response(earlier:"visit 7",later:"visit 8",open:[])
        #expect(none.found == nil && none.unreadable)
    }

    @Test func correctedExamsKeepTheirAssessment() throws {
        var journal = R.Journal()
        try journal.revise(baseline:visit(1,[reading(30)]),visits:[visit(3,[reading(20)])])
        journal.review(try #require(journal.current?.revision))
        let before = try #require(journal.current)
        let moved = journal.move(["30.0":"new"]), again = journal.move(["30.0":"new"])
        #expect(moved && !again && journal.current?.baseline.readings.map(\.revision) == ["new"])
        // The order of the visits decides the response, the days do not.
        let day = Date(timeIntervalSince1970:2*86400), dated = journal.follow(dates:["visit 1":day,"other":.distantPast])
        #expect(dated && journal.current?.baseline.date == day)
        #expect(try journal.current?.calculate().map(\.overall) == before.calculate().map(\.overall))
        #expect(journal.current?.revision == before.revision && journal.current?.reviewedAt == before.reviewedAt)
        let turned = journal.follow(dates:["visit 1":Date(timeIntervalSince1970:4*86400)])
        #expect(!turned && journal.current?.baseline.date == day)
    }

    @Test func episodeRevisions() throws {
        var journal = R.Journal()
        let base = try visit(0,[reading(100)])
        let low = try visit(1,[reading(50)]), current = try visit(3,[reading(60)])
        let missing = visit(2,[])
        try journal.revise(baseline:base,visits:[current,missing,low])
        let first = try #require(journal.current)
        #expect(first.reviewedAt == nil)
        let results = try first.calculate()
        #expect(results[1].sum == nil && results[1].overall == .NE)
        #expect(results[2].nadirRevision == low.revision && results[2].nadirDate == low.date)
        #expect(results[2].overall == .PD)
        journal.review(first.revision)
        try journal.revise(baseline:base,visits:[visit(1,[reading(55)]),missing,current])
        journal = try JSONDecoder().decode(R.Journal.self,from:JSONEncoder().encode(journal))
        #expect(journal.current?.reviewedAt == nil)
        #expect(try journal.current?.calculate().last?.overall == .PR)
        try journal.revise(baseline:visit(0,[reading(80)]),visits:[current])
        #expect(try journal.current?.calculate().last?.overall == .SD)
        journal.undoLast()
        journal.undoLast()
        #expect(journal.current?.revision == first.revision && journal.current?.reviewedAt != nil)
        #expect(try journal.current?.calculate().last?.overall == .PD)
    }
}
