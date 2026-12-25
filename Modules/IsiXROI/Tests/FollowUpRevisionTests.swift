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

struct FollowUpRevisionTests {
    typealias Tracking = LesionFollowUp
    typealias Record = Tracking.History
    typealias Choice = Tracking.ReportSelection
    let first = Tracking.Revision(key:"r10",source:"A/1/10/100/1/41",legacy:"old-10")
    let second = Tracking.Revision(key:"r12",source:"A/2/20/200/3/42",legacy:"old-12")
    let changed = Tracking.Revision(key:"r14",source:"A/2/20/200/3/42")
    let homonym = Tracking.Revision(key:"other",source:"A/2/20/200/3/43")
    let start = Date(timeIntervalSince1970:0)
    let end = Date(timeIntervalSince1970:86400)
    func reopen(_ journal: Record) throws -> Record {
        try JSONDecoder().decode(Record.self,from:JSONEncoder().encode(journal))
    }
    func item(_ key: String, _ value: Double, _ unit: Tracking.Unit = .mm) -> Tracking.Observation {
        .init(key:key,unit:unit,method:"ROI",value:value,center:[15,10,1],extent:[5,1,1])
    }
    func journal() throws -> Record {
        var history = Record()
        let saved = history.confirm(previous:["r10"],current:["r12"],registration:"fixed",revisions:[first,second,homonym])
        try #require(saved)
        return try reopen(history)
    }

    @Test func sameOccurrenceRequiresReviewAfterGeometryEdit() throws {
        var history = try journal()
        let link = try #require(history.links.first)
        #expect(Record.state(of:link,previous:[first],current:[second,homonym],registration:"fixed") == .reviewed)
        #expect(Record.state(of:link,previous:[first],current:[changed,homonym],registration:"fixed") == .pending)
        #expect(Record.state(of:link,previous:[first],current:[second],registration:"moved") == .pending)
        #expect(history.active(previous:["r10"],current:["r14"],registration:"fixed",compatiblePhase:true).isEmpty)
        #expect(link.refers(to:changed,earlier:false))
        #expect(!link.refers(to:homonym,earlier:false))
        for source in ["B/2/20/200/3/42","A/2/20/201/3/42","A/2/20/200/2/42"] {
            let other = Tracking.Revision(key:"unrelated",source:source)
            #expect(Record.state(of:link,previous:[first],current:[other],registration:"fixed") == .unavailable)
        }
        #expect(Record.state(of:link,previous:[first],current:[],registration:"fixed") == .unavailable)
        #expect(Record.state(of:link,previous:[first],current:[second],registration:"fixed") == .reviewed)
        let edited = history.confirm(previous:["r10"],current:["r14"],registration:"fixed",revisions:[first,changed])
        #expect(edited)
        history = try reopen(history)
        #expect(history.links.count == 1 && history.links[0].track == link.track)
        let delta = Tracking.Difference(from:item("r10",10),to:item("r14",14),earlier:start,later:end)
        #expect(delta?.change == 4 && delta?.percent == 40)
        history.undoLast()
        #expect(history.links == [link])
        history.unlink(link)
        history = try reopen(history)
        #expect(history.links.isEmpty)
        history.undoLast()
        #expect(history.links == [link])
    }

    @Test func exactLegacyMigrationOnly() throws {
        let data = Data("""
        {"links":[{"track":"11111111-1111-1111-1111-111111111111","previous":["old-10"],
        "current":["old-12"],"registration":"fixed","confirmed":1},
        {"track":"22222222-2222-2222-2222-222222222222","previous":["missing"],
        "current":["obsolete"],"registration":"fixed","confirmed":2}],"undo":[]}
        """.utf8)
        var history = try JSONDecoder().decode(Record.self,from:data)
        let original = history.links
        let ambiguous = history.migrate(previous:[first,first],current:[second])
        #expect(!ambiguous && history.links == original)
        let migrated = history.migrate(previous:[first],current:[second])
        #expect(migrated)
        history = try reopen(history)
        #expect(history.links.count == 2)
        #expect(history.links[0].track == original[0].track)
        #expect(history.links[0].sources == ["r10":"A/1/10/100/1/41","r12":"A/2/20/200/3/42"])
        #expect(history.links[1] == original[1])
        #expect(Record.state(of:history.links[1],previous:[first],current:[second],registration:"fixed") == .legacy)
    }

    @Test func explicitReportingChoiceDoesNotEditGeometry() throws {
        var history = try journal()
        let link = history.links[0]
        let thirty = Tracking.Revision(key:"thirty",source:"A/2/20/201/3/51")
        let twenty = Tracking.Revision(key:"twenty",source:"A/2/20/201/3/52")
        let revisions = [first,second,thirty,twenty]
        let values = [item("thirty",30),item("twenty",20),item("area",400,.area),item("volume",2,.mL)]
        let prior = try #require(Choice(kind:.shortAxis,category:.target,measurement:item("r10",10),context:"viewer"))
        let short = try #require(Choice(kind:.shortAxis,category:.target,measurement:values[1],context:"viewer"))
        let selection = history.select(prior,short,for:link,revisions:revisions)
        #expect(selection)
        history = try reopen(history)
        #expect(history.links[0].report?.value(in:values) == 20)
        #expect(history.links[0].report?.value(in:[values[0]]) == nil)
        #expect(history.links[0].report?.category == .target)
        let long = try #require(Choice(kind:.longAxis,category:.nonTarget,measurement:values[0],context:"viewer"))
        let alternative = history.select(prior,long,for:history.links[0],revisions:revisions)
        #expect(alternative)
        #expect(history.links[0].report?.value(in:values) == 30)
        #expect(history.links[0].track == link.track)
        #expect(history.active(previous:["r10"],current:["thirty"],registration:"fixed",compatiblePhase:true).isEmpty)
        history.undoLast()
        #expect(history.links[0].report == short)
        #expect(values.map(\.value) == [30,20,400,2])
        for value in values.suffix(2) {
            #expect(Choice(kind:.longAxis,category:.target,measurement:value,context:"viewer") == nil)
        }
        for kind in [Choice.Kind.notAssessed,.nonMeasurable,.distance] {
            let zero = item("zero",0)
            let choice = try #require(Choice(kind:kind,category:.unspecified,measurement:zero,context:"viewer"))
            let decoded = try JSONDecoder().decode(Choice.self,from:JSONEncoder().encode(choice))
            #expect(decoded.kind == kind && decoded.category == .unspecified)
            #expect(decoded.value(in:[zero]) == (kind == .distance ? 0 : nil))
        }
    }

    @Test func localSummaryIsRevisionBound() throws {
        let link = try journal().links[0]
        func row(_ name: String, _ previous: Double, _ current: Double) -> Tracking.SummaryRow? {
            .init(link:link,name:name,previous:item("r10",previous),current:item("r12",current),
                  earlier:start,later:end,registration:"fixed")
        }
        let preview = try #require(row("Nódulo\n superior",10,12))
        let utc = try #require(TimeZone(secondsFromGMT:0))
        #expect(preview.text(locale:Locale(identifier:"en_US"),timeZone:utc) ==
                "Nódulo superior • 1970-01-01  10 mm → 1970-01-02  12 mm • Δ +2 mm (+20%)")
        let pt = try #require(row("Foco",10,12.25))
        #expect(pt.text(locale:Locale(identifier:"pt_BR"),timeZone:utc) ==
                "Foco • 1970-01-01  10 mm → 1970-01-02  12,25 mm • Δ +2,25 mm (+22,5%)")
        let zero = try #require(row("Foco",0,8))
        #expect(zero.text(locale:Locale(identifier:"en_US"),timeZone:utc) ==
                "Foco • 1970-01-01  0 mm → 1970-01-02  8 mm • Δ +8 mm")
        #expect(preview != row("Foco",10,12))
        #expect(Tracking.SummaryRow(link:link,name:"Test",previous:item("r10",10),current:item("r14",14),
                                    earlier:start,later:end,registration:"fixed") == nil)
    }

    @Test func guidedCopyKeepsProvenanceUntilExplicitReview() throws {
        var history = try journal()
        let initial = history.links[0]
        let matrix: [Double] = [1,0,0,5,0,1,0,-3,0,0,1,2,0,0,0,1]
        let offset: [Double] = [1,1,-1]
        let copy = Tracking.Revision(key:"destination",source:"A/2/20/200/3/44")
        let event = try #require(Tracking.Derivation(origin:first,destination:copy,matrix:matrix,offsetMM:offset,algorithm:"rigid-v1"))
        let created = history.propose(event,track:initial.track,originIsEarlier:true,registration:"fixed")
        let duplicate = history.propose(event,track:initial.track,originIsEarlier:true,registration:"fixed")
        #expect(created && !duplicate)
        history = try reopen(history)
        #expect(history.links.count == 2)
        let proposal = history.links[1]
        #expect(proposal.pending == true && proposal.derivation?.matrix == matrix && proposal.derivation?.offsetMM == offset)
        #expect(history.active(previous:["r10"],current:["r12","destination"],registration:"fixed",compatiblePhase:true) == [initial])
        #expect(Tracking.SummaryRow(link:proposal,name:"Foco",previous:item("r10",10),current:item("destination",10),
                                    earlier:start,later:end,registration:"fixed") == nil)
        let correction = Tracking.Revision(key:"adjusted",source:copy.source)
        let confirmed = history.confirm(previous:["r10"],current:["adjusted"],registration:"fixed",
                                        track:proposal.track,revisions:[first,correction])
        #expect(confirmed)
        #expect(history.links.count == 1 && history.links[0].derivation == event)
        #expect(history.active(previous:["r10"],current:["adjusted"],registration:"fixed",compatiblePhase:true).count == 1)
        #expect(history.active(previous:["r10"],current:["adjusted"],registration:"edited",compatiblePhase:true).isEmpty)
        #expect(history.active(previous:["r11"],current:["adjusted"],registration:"fixed",compatiblePhase:true).isEmpty)
        history.discardDerived(destination:copy.source)
        #expect(history.links == [initial])
        history.undoLast()
        #expect(history.links == [initial])
    }
}
