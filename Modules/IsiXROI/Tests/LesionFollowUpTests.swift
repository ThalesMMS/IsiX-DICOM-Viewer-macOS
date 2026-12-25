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
import simd
import Testing
import IsiXROI

struct LesionFollowUpTests {
    typealias Tracking = LesionFollowUp
    typealias Detection = LesionFollowUp.Observation
    func observation(_ key: String, _ position: Double, volume: Double = 10, side: String = "L",
                     unit: LesionFollowUp.Unit = .mL, covered: Bool = true) -> Detection {
        .init(key:key,unit:unit,method:"SEG",value:volume,center:[position,0,0],extent:[10,10,10],
              organ:"lung",side:side,covered:covered)
    }

    @Test func nativeMeasurements() {
        let yesterday = Date(timeIntervalSince1970:1), today = Date(timeIntervalSince1970:86401)
        let a = observation("a",1), b = observation("b",1,volume:12)
        let delta = Tracking.Difference(from:a,to:b,earlier:yesterday,later:today)
        #expect(delta?.change == 2 && delta?.percent == 20)
        #expect(Tracking.Difference(from:b,to:a,earlier:today,later:yesterday) == nil)
        let zero = observation("zero",1,volume:0)
        let fromZero = Tracking.Difference(from:zero,to:b,earlier:yesterday,later:today)
        #expect(fromZero?.change == 12 && fromZero?.percent == nil)
        #expect(!a.compatible(with:observation("bad",.nan)))
        #expect(!a.compatible(with:observation("bad",2,unit:.mm)))
        #expect(!a.compatible(with:observation("bad",1,side:"R")))
    }

    @Test func globalPairsAndCoverage() {
        let previous = [observation("1",1),observation("2",30)]
        let current = [observation("2",30.5),observation("1",1.5,volume:12),
                       observation("3",80),observation("4",120,covered:false)]
        let pairs = Tracking.propose(previous:previous,current:current,registered:true,compatiblePhase:true,bothSearchesComplete:true)
        #expect(pairs.compactMap(\.after) == [1,0,2,3])
        #expect(pairs.map(\.status) == [.proposed,.proposed,.possibleNew,.notAssessable])
        let none = Tracking.propose(previous:previous,current:[],registered:true,compatiblePhase:true,bothSearchesComplete:false)
        #expect(none.allSatisfy { $0.status == .notAssessable })
        let missing = Tracking.propose(previous:previous,current:[],registered:true,compatiblePhase:true,bothSearchesComplete:true)
        #expect(missing.allSatisfy { $0.status == .notFound })
        for (registered,phase) in [(false,true),(true,false)] {
            let withheld = Tracking.propose(previous:previous,current:current,registered:registered,compatiblePhase:phase,bothSearchesComplete:true)
            #expect(withheld.count == 6 && withheld.allSatisfy { $0.status == .notAssessable })
        }
        let split = Tracking.propose(previous:previous,current:[observation("a",0),observation("b",2)],
                                     registered:true,compatiblePhase:true,bothSearchesComplete:true)
        #expect(split[0].status == .ambiguous && split[0].alternatives.count == 1)
    }

    private func field(oblique: Bool, descending: Bool = false) throws -> Tracking.Field {
        let c = sqrt(0.5)
        let positions = (0...10).map { SIMD3<Double>(0,0,Double(descending ? 10 - $0 : $0)) }
        return try #require(Tracking.Field(origins:positions,row:oblique ? [c,c,0] : [1,0,0],
            column:oblique ? [-c,c,0] : [0,1,0],pixels:[100,100],spacing:[1,1]))
    }

    private func roi(_ center: SIMD3<Double>) -> Detection {
        .init(key:"lesion",unit:.area,method:"ROI",value:16,center:center,extent:[4,4,1])
    }

    @Test func obliqueCoverage() throws {
        let axial = try field(oblique:false)
        let cases: [(SIMD3<Double>,Bool)] = [
            ([55,15,5],false), ([15,55,5],true), ([95,5,5],false),
            ([15,18,5],false), // Only the far edge is outside.
            ([70,70,5],false)  // The opposite boundary also clips the box.
        ]
        for descending in [true,false] {
            let target = try field(oblique:true,descending:descending)
            for (center,covered) in cases {
                let item = roi(center)
                let result = Tracking.project(item,transform:matrix_identity_double4x4,into:target,controls:[])
                #expect(result.rigid.covered == covered)
                #expect(Tracking.project(item,transform:matrix_identity_double4x4,into:axial,controls:[]).refined.covered)
                let prior = Tracking.propose(previous:[result.refined],current:[],registered:true,
                    compatiblePhase:true,bothSearchesComplete:true,rigidPrevious:[result.rigid])
                let current = Tracking.propose(previous:[],current:[result.refined],registered:true,
                    compatiblePhase:true,bothSearchesComplete:true,rigidPrevious:[])
                #expect(prior.first?.status == (covered ? .notFound : .notAssessable))
                #expect(current.first?.status == (covered ? .possibleNew : .notAssessable))
            }
        }
    }

    @Test func transformedCoverage() throws {
        let c = sqrt(0.5)
        let matrix = simd_double4x4(columns:([c,c,0,0],[-c,c,0,0],[0,0,1,0],[1,1,0,1]))
        let target = try field(oblique:true), axial = try field(oblique:false)
        // Tight fit after rotation. Expanding to an intermediate patient-space box would clip it.
        #expect(Tracking.project(roi([25,2,5]),transform:matrix,into:target,controls:[]).refined.covered)
        #expect(!Tracking.project(roi([25,1,5]),transform:matrix,into:target,controls:[]).refined.covered)
        #expect(!Tracking.project(roi([55,15,5]),transform:matrix.inverse,into:axial,controls:[]).refined.covered)
        #expect(Tracking.project(roi([15,55,5]),transform:matrix.inverse,into:axial,controls:[]).refined.covered)

        let item = roi([15,20,5])
        let controls = [-15.0,15.0].map { position in
            let point = item.center + SIMD3(position,position,0)
            return Tracking.Control(code:String(position),mapped:point,observed:point + [1,-1,0])
        }
        let shifted = Tracking.project(item,transform:matrix_identity_double4x4,into:target,controls:controls)
        #expect(shifted.rigid.covered)
        #expect(shifted.refined.center == [16,19,5])
        #expect(!shifted.refined.covered)
        let rows = Tracking.propose(previous:[shifted.refined],current:[],registered:true,
            compatiblePhase:true,bothSearchesComplete:true,rigidPrevious:[shifted.rigid])
        #expect(rows.first?.status == .notAssessable)
    }

    @Test func irregularCoverage() {
        func stack(_ origins: [SIMD3<Double>], thickness: Double = 1) -> Tracking.Field? {
            Tracking.Field(origins:origins,row:[1,0,0],column:[0,1,0],pixels:[100,100],
                           spacing:[1,1],minimumThickness:thickness)
        }
        #expect(stack([.zero]) == nil)
        #expect(stack([.zero,.zero]) == nil)
        #expect(stack([.zero,[0,0,1],[0,0,3]],thickness:2) == nil)
        #expect(stack([.zero,[0,0,2]]) == nil)
        #expect(stack([.zero,[0.5,0,1],[0,0,2]]) == nil)
        #expect(stack([.zero,[.nan,0,1]]) == nil)
        #expect(Tracking.Field(origins:[.zero,[0,0,1]],row:[1,0,0],column:[1,0,0],
                               pixels:[100,100],spacing:[1,1]) == nil)
        let missing = Tracking.project(roi([15,55,5]),transform:matrix_identity_double4x4,into:nil,controls:[])
        #expect(!missing.refined.covered)
    }

    /// `count` slices as a file holds them, each position with `decimals` places.
    /// `tilt` is the gantry's, about the row direction; `degrees` turns the plane itself.
    private func written(_ count: Int, step: Double, decimals: Int, degrees: Double = 0, tilt: Double = 0,
                         skipping gap: Int? = nil) -> (origins: [SIMD3<Double>], column: SIMD3<Double>) {
        let angle = degrees * .pi / 180, lean = tan(tilt * .pi / 180), scale = pow(10,Double(decimals))
        let along = SIMD3<Double>(0,-sin(angle),cos(angle)), column = SIMD3<Double>(0,cos(angle),sin(angle))
        let origins = (0..<count).map { index -> SIMD3<Double> in
            let depth = Double(index + (gap.map { index >= $0 ? 1 : 0 } ?? 0)) * step
            let exact = SIMD3(-120.25,-98.125,-150.125) + (along + column * lean) * depth
            return (exact * scale).rounded(.toNearestOrEven) / scale
        }
        return (origins,column)
    }

    @Test func roundedPositionsAreOneRegularStack() throws {
        for (step,decimals,degrees) in [(0.625,2,0.0),(0.625,3,0),(0.9766,3,0),(1,3,10)] {
            for descending in [false,true] {
                let series = written(300,step:step,decimals:decimals,degrees:degrees)
                let origins = descending ? series.origins.reversed() : series.origins
                let stack = try Tracking.Stack(origins:origins,row:[1,0,0],column:series.column)
                #expect(abs(abs(stack.step) - step) < 0.01 / 299)
                #expect((stack.step < 0) == descending)
                #expect(Tracking.Field(origins:origins,row:[1,0,0],column:series.column,pixels:[512,512],
                                       spacing:[0.7,0.7],minimumThickness:step) != nil)
                // The step between the first two positions, carried along the series, misses the last.
                let rounded = origins[1] - origins[0]
                #expect(decimals == 3 && degrees == 0 && step == 0.625 ||
                        simd_distance(origins[0] + rounded * 299,origins[299]) > 0.01)
            }
        }
    }

    @Test func irregularStacksSayWhy() {
        func refusal(_ origins: [SIMD3<Double>], _ column: SIMD3<Double> = [0,1,0]) -> Tracking.Stack.Refusal? {
            do { _ = try Tracking.Stack(origins:origins,row:[1,0,0],column:column); return nil }
            catch { return error }
        }
        for decimals in [2,3] {
            for gap in [1,150,299] { // One slice is missing.
                #expect(refusal(written(300,step:0.625,decimals:decimals,skipping:gap).origins) == .uneven)
            }
            #expect(refusal(written(300,step:0.625,decimals:decimals,tilt:1).origins) == .tilted)
        }
        let oblique = written(300,step:1,decimals:3,degrees:10,skipping:150)
        #expect(refusal(oblique.origins,oblique.column) == .uneven)
        let thin = written(300,step:0.625,decimals:3).origins, thick = written(20,step:1.25,decimals:3).origins
        #expect(refusal(thin + thick.map { $0 + thin[299] - thick[0] + [0,0,1.25] }) == .uneven)
        #expect(refusal([.zero,.zero]) == .uneven)
        #expect(refusal([.zero]) == .unplaced)
        #expect(refusal([.zero,[.nan,0,1]]) == .unplaced)
        #expect(refusal([.zero,[0,0,1]],[1,0,0]) == .unplaced)
    }

    @Test func refusedMaskIsNotAnAbsence() {
        let lesion = [observation("lesion",0)], other = [observation("ruled",90)]
        for (before,after) in [(lesion,[]),([],lesion),(lesion,other)] {
            func states(_ refused: Bool) -> [Tracking.Status] {
                Tracking.propose(previous:before,current:after,registered:true,compatiblePhase:true,
                                 bothSearchesComplete:true,masksRefused:refused).map(\.status)
            }
            #expect(states(false).allSatisfy { $0 == .notFound || $0 == .possibleNew })
            #expect(states(true).allSatisfy { $0 == .notAssessable })
        }
        // What was measured on both sides is still compared.
        let pair = Tracking.propose(previous:lesion,current:[observation("same",1)],registered:true,
                                    compatiblePhase:true,bothSearchesComplete:true,masksRefused:true)
        #expect(pair.map(\.status) == [.proposed])
    }

    @Test func historyAfterEdits() throws {
        var h = Tracking.History()
        #expect(h.confirm(previous:["first"],current:["middle"],registration:"r") == true)
        let track = h.links.first?.track
        var other = Tracking.History()
        #expect(other.confirm(previous:["middle"],current:["latest"],registration:"s",track:track) == true)
        let restored = try JSONDecoder().decode(Tracking.History.self,from:JSONEncoder().encode(other))
        #expect(restored.links.first?.track == track)
        #expect(restored.active(previous:["middle"],current:["changed"],registration:"s",compatiblePhase:true).isEmpty)
        #expect(restored.active(previous:["middle"],current:["latest"],registration:"new",compatiblePhase:true).isEmpty)
        #expect(restored.active(previous:["middle"],current:["latest"],registration:"s",compatiblePhase:false).isEmpty)
        #expect(restored.active(previous:["middle"],current:["latest"],registration:"s",compatiblePhase:true).count == 1)
        #expect(h.active(previous:[],current:["middle"],registration:"r",compatiblePhase:true).isEmpty)
        #expect(h.confirm(previous:["first"],current:["middle","third"],registration:"r") == true)
        #expect(h.links.count == 1 && h.links.first?.current.count == 2)
        #expect(h.confirm(previous:["first","second"],current:["third"],registration:"r") == true)
        #expect(h.links.count == 1 && h.links.first?.previous.count == 2)
        h.undoLast()
        #expect(h.links.first?.current == ["middle","third"])
        h.unlink(previous:"first",current:"middle")
        #expect(h.links.isEmpty)
    }

    @Test func savedLayerKeepsItsLinks() throws {
        typealias Revision = Tracking.Revision
        typealias Choice = Tracking.ReportSelection
        // A mask is its own source. Its key names the layer until the layer is
        // written, and the series of the file from then on.
        func mask(_ key: String) -> Revision { Revision(key:key,source:key) }
        let ruler = Revision(key:"ruler",source:"A/1"), prior = mask("prior-seg")
        let layer = mask("layer/liver"), saved = mask("1.2.3/liver")
        let keys = ["layer/liver":"1.2.3/liver","layer/spleen":"1.2.3/spleen"]
        var history = Tracking.History()
        let confirmed = [history.confirm(previous:["ruler"],current:["other"],registration:"r",
                                         revisions:[ruler,Revision(key:"other",source:"B/2")]),
                         history.confirm(previous:["prior-seg"],current:["layer/liver"],registration:"r",
                                         revisions:[prior,layer])]
        let first = try #require(Choice(kind:.volume,category:.target,measurement:observation("prior-seg",0),context:"viewer"))
        let second = try #require(Choice(kind:.volume,category:.target,measurement:observation("layer/liver",0),context:"viewer"))
        let selected = history.select(first,second,for:history.links[1],revisions:[prior,layer])
        #expect(confirmed == [true,true] && selected)
        let before = history.links, untouched = history
        // Without the move the source is gone as soon as the layer is written.
        #expect(Tracking.History.state(of:before[1],previous:[prior],current:[saved],registration:"r") == .unavailable)

        let moved = history.move(keys)
        history = try JSONDecoder().decode(Tracking.History.self,from:JSONEncoder().encode(history))
        #expect(moved)
        let link = history.links[1]
        #expect(Tracking.History.state(of:link,previous:[prior],current:[saved],registration:"r") == .reviewed)
        #expect(link.track == before[1].track && link.registration == "r")
        #expect(abs(link.confirmed.timeIntervalSince(before[1].confirmed)) < 0.001)
        #expect(link.previous == ["prior-seg"] && link.current == ["1.2.3/liver"])
        #expect(link.sources == ["prior-seg":"prior-seg","1.2.3/liver":"1.2.3/liver"])
        #expect(link.priorReport?.revision == "prior-seg" && link.report?.revision == "1.2.3/liver")
        #expect(link.report?.kind == .volume && link.report?.category == .target && link.comparableMeasurements)
        #expect(link.report?.value(in:[observation("1.2.3/liver",0)]) == 10)
        #expect(history.active(previous:["prior-seg"],current:["1.2.3/liver"],registration:"r",compatiblePhase:true) == [link])
        #expect(history.links[0].track == before[0].track && history.links[0].sources == before[0].sources)
        #expect(history.links[0].previous == ["ruler"] && history.links[0].current == ["other"])
        history.undoLast() // The choice of measurements.
        #expect(history.links[1].report == nil && history.links[1].current == ["1.2.3/liver"])
        #expect(Tracking.History.state(of:history.links[1],previous:[prior],current:[saved],registration:"r") == .reviewed)
        // A link of the undo alone follows too.
        history = untouched
        history.unlink(history.links[1])
        let revived = history.move(keys)
        history.undoLast()
        #expect(revived && history.links[1].current == ["1.2.3/liver"])
        // The other visit may hold the layer. A history that names none stays as it was.
        var mirrored = Tracking.History()
        let mirror = mirrored.confirm(previous:["layer/liver"],current:["later"],registration:"r",revisions:[layer,mask("later")])
        let followed = [mirrored.move(keys),mirrored.move(keys),history.move(["unrelated":"1.2.3/x"])]
        #expect(mirror && followed == [true,false,false] && mirrored.links[0].previous == ["1.2.3/liver"])
    }

    /// A pair confirmed under the names each order of a stack gave its masks,
    /// as when its link was not found, is one pair once they have one name.
    @Test func aPairConfirmedUnderTwoNamesIsOneLink() throws {
        func mask(_ key: String) -> Tracking.Revision { .init(key:key,source:key) }
        var history = Tracking.History()
        for names in [["a/turned","b/turned"],["c","d"],["a","b"]] {
            history.confirm(previous:[names[0]],current:[names[1]],registration:"r",revisions:names.map(mask))
        }
        let last = history.links[2].track, other = history.links[1]
        let moved = history.move(["a/turned":"a","b/turned":"b"])
        #expect(moved && history.links.map(\.previous) == [["c"],["a"]] && history.links[0] == other)
        #expect(history.links[1].track == last && history.links[1].sources == ["a":"a","b":"b"])
        #expect(Tracking.History.state(of:history.links[1],previous:[mask("a")],current:[mask("b")],registration:"r") == .reviewed)
    }

    /// A ROI is the same source whatever the patient is called. Its links of
    /// earlier versions, whose source had the patient ID, follow it.
    @Test func correctedPatientKeepsTheLinksOfItsROIs() throws {
        let exams = [FollowUpExam(study:"1.2",series:"1.2.1",phase:0),FollowUpExam(study:"1.3",series:"1.3.1",phase:0)]
        let ids = [UUID(),UUID(),UUID()]
        func revision(_ i: Int, _ patient: String?, edited: Bool = false) -> Tracking.Revision {
            let source = exams[min(i,1)].source(sop:"1.\(i)",frame:1,roi:ids[i],formerPatient:patient)
            return .init(key:lesionFingerprint([source,edited ? "14 mm" : "12 mm"]),source:source)
        }
        #expect(revision(0,"P1").source != revision(0,"P2").source)
        #expect(revision(0,nil).source != exams[0].source(sop:"1.0",frame:2,roi:ids[0]))
        #expect(revision(0,nil).source != exams[1].source(sop:"1.0",frame:1,roi:ids[0]))

        let old = (0..<3).map { revision($0,"P1") }, now = (0..<3).map { revision($0,nil) }
        var history = Tracking.History()
        history.confirm(previous:[old[0].key],current:[old[1].key],registration:"fixed",revisions:old)
        func ruler(_ key: String) throws -> Tracking.ReportSelection {
            let item = Detection(key:key,unit:.mm,method:"ROI",value:12,center:[0,0,0],extent:[1,1,1])
            return try #require(Tracking.ReportSelection(kind:.longAxis,category:.target,measurement:item,context:"viewer"))
        }
        let selected = try history.select(ruler(old[0].key),ruler(old[1].key),for:history.links[0],revisions:old)
        let copy = try #require(Tracking.Derivation(origin:old[0],destination:old[2],matrix:Array(repeating:0,count:16),offsetMM:[0,0,0],algorithm:"rigid"))
        let proposed = history.propose(copy,track:history.links[0].track,originIsEarlier:true,registration:"fixed")
        #expect(selected && proposed)
        let track = history.links[0].track
        let renamed = Dictionary(uniqueKeysWithValues:zip(old,now).flatMap { [($0.key,$1.key),($0.source,$1.source)] })
        let moved = history.move(renamed), again = history.move(renamed)
        #expect(moved && !again)
        history = try JSONDecoder().decode(Tracking.History.self,from:JSONEncoder().encode(history))
        let link = history.links[0]
        #expect(link.track == track && link.report?.category == .target && link.comparableMeasurements)
        #expect(Tracking.History.state(of:link,previous:[now[0]],current:[now[1]],registration:"fixed") == .reviewed)
        #expect(history.links[1].derivation?.origin == now[0] && history.links[1].derivation?.destination == now[2])
        history.discardDerived(destination:now[2].source)
        #expect(history.links == [link])
        history.undoLast()
        #expect(history.links.count == 1 && history.links[0].previous == [now[0].key] && history.links[0].report == nil)

        // Measured again since it was confirmed: still the same ROI, to review.
        var edited = Tracking.History()
        edited.confirm(previous:[old[0].key],current:[old[1].key],registration:"fixed",revisions:old)
        let present = revision(1,"P1",edited:true), later = revision(1,nil,edited:true)
        let followed = edited.move([old[0].key:now[0].key,old[0].source:now[0].source,present.key:later.key,present.source:later.source])
        #expect(followed)
        #expect(Tracking.History.state(of:edited.links[0],previous:[now[0]],current:[later],registration:"fixed") == .pending)
    }

    @Test func nearButIneligible() {
        let baseline = observation("a",0)
        for invalid in [observation("b",0,covered:false),observation("b",0,volume:0)] {
            let rows = Tracking.propose(previous:[baseline],current:[invalid],registered:true,
                                        compatiblePhase:true,bothSearchesComplete:true)
            #expect(rows.last?.status == .notAssessable)
        }
        let opposite = Tracking.propose(previous:[baseline],current:[observation("b",0,side:"R")],
                                      registered:true,compatiblePhase:true,bothSearchesComplete:true)
        #expect(opposite.allSatisfy { $0.before == nil || $0.after == nil })
        let wrongPhase = Tracking.propose(previous:[baseline],current:[observation("b",0)],
                                         registered:true,compatiblePhase:false,bothSearchesComplete:true)
        #expect(wrongPhase.allSatisfy { $0.status == .notAssessable })
    }

    /// A target with nothing measured in the later exam has no link to be
    /// reviewed by. A link that is made later for its measurement ends it.
    @Test func aTargetGoneIsSupportedByItsLastMeasurement() throws {
        typealias Reading = TargetResponse.Reading
        let track = UUID()
        let item = Detection(key:"first",unit:.mm,method:"ROI",value:40,center:.zero,extent:SIMD3(repeating:1))
        let choice = try #require(Tracking.ReportSelection(kind:.longAxis,category:.target,measurement:item,context:"viewer"))
        let last = try #require(Reading(track:track,organ:.liver,selection:choice,item:item,reviewed:true))
        let gone = try #require(Reading(after:last,state:.disappeared)), still = try #require(Reading(after:gone,state:.missing))
        let first = Tracking.Revision(key:"first",source:"A/1"), edited = Tracking.Revision(key:"edited",source:"A/1")
        let second = Tracking.Revision(key:"second",source:"B/1")
        var history = Tracking.History()
        #expect(history.supports(gone,after:last,active:[],earlier:[first],later:[second]))
        #expect(history.supports(still,after:gone,active:[],earlier:[],later:[]))
        #expect(!history.supports(gone,after:last,active:[],earlier:[edited],later:[second]))
        // A measured reading still needs its reviewed link.
        #expect(!history.supports(last,after:last,active:[],earlier:[first],later:[second]))
        let paired = history.confirm(previous:["first"],current:["second"],registration:"r",revisions:[first,second])
        #expect(paired && !history.supports(gone,after:last,active:[],earlier:[first],later:[second]))
        #expect(history.supports(gone,after:last,active:[],earlier:[first],later:[]))
        // The history that is stored has nothing of it, and reads as before.
        let restored = try JSONDecoder().decode(Tracking.History.self,from:JSONEncoder().encode(history))
        #expect(restored.links.map(\.track) == history.links.map(\.track))
    }

    @Test func initialComparisonAlwaysIncludesOrigin() {
        let dates = [1.0,2,3].map { Date(timeIntervalSince1970:$0) }
        #expect(Tracking.initialInterval(dates:dates,originatingIndex:0) == 0)
        #expect(Tracking.initialInterval(dates:dates,originatingIndex:1) == 0)
        #expect(Tracking.initialInterval(dates:dates,originatingIndex:2) == 1)
        #expect(Tracking.initialInterval(dates:dates,originatingIndex:nil) == nil)
        #expect(Tracking.initialInterval(dates:dates,originatingIndex:3) == nil)
        #expect(Tracking.initialInterval(dates:dates.reversed(),originatingIndex:0) == nil)
        #expect(Tracking.initialInterval(dates:[dates[1],dates[1]],originatingIndex:0) == nil)
    }

    /// Two windows of the previous exam are one visit, not two on the same date.
    @Test func eachExamIsOneVisit() {
        func open(_ study: String, _ series: String, phase: Int = 0, measured: Bool = false, origin: Bool = false) -> Tracking.OpenSeries {
            .init(exam:.init(study:study,series:series,phase:phase),measured:measured,originating:origin)
        }
        let origin = open("now","lung",origin:true), day = Date(timeIntervalSince1970:0)
        #expect(Tracking.initialInterval(dates:[day,day,day+86400],originatingIndex:2) == nil)
        // The one with measurements, wherever it is.
        #expect(Tracking.visits(of:[open("prior","soft"),origin,open("prior","lung",measured:true)]) == [[2],[1]])
        #expect(Tracking.visits(of:[open("prior","soft",measured:true),origin,open("prior","lung")]) == [[0],[1]])
        // None or several measured: the reader chooses, and only of that exam.
        let none = [origin,open("prior","soft"),open("prior","lung"),open("older","soft")]
        #expect(Tracking.visits(of:none) == [[0],[1,2],[3]])
        #expect(Tracking.visits(of:none,chosen:[none[2].exam]) == [[0],[2],[3]])
        let both = [origin,open("prior","soft",measured:true),open("prior","bone"),open("prior","lung",measured:true)]
        #expect(Tracking.visits(of:both) == [[0],[1,3]])
        #expect(Tracking.visits(of:both,chosen:[both[3].exam]) == [[0],[3]])
        // The originating series stands for its exam, measured or not.
        #expect(Tracking.visits(of:[open("now","soft",measured:true),origin]) == [[1]])
        // Phases are compared one by one, windows of the same one are not told apart.
        #expect(Tracking.visits(of:[origin,open("prior","soft"),open("prior","soft",phase:1)]) == [[0],[1,2]])
        #expect(Tracking.visits(of:[origin,open("prior","soft"),open("prior","soft",measured:true)]) == [[0],[2]])
        #expect(Tracking.visits(of:[origin]) == [[0]] && Tracking.visits(of:[]).isEmpty)
    }

    /// One lesion in three exams, a → b → c, confirmed in either order.
    @Test func oneTrackWhateverTheOrder() throws {
        func confirm(_ previous: String, _ current: String, _ identity: Tracking.Identity, in history: inout Tracking.History) -> Bool {
            history.confirm(previous:[previous],current:[current],registration:"fixed",track:identity.track,
                            revisions:[previous,current].map { .init(key:$0,source:"at "+$0) })
        }
        for laterFirst in [true,false] {
            var early = Tracking.History(), late = Tracking.History()
            #expect(Tracking.identity(known:[],imported:[]) == .new)
            if laterFirst {
                let opened = confirm("b","c",.new,in:&late)
                let after = late.links.filter { $0.previous == ["b"] }.map(\.track)
                let joined = confirm("a","b",Tracking.identity(known:after,imported:[]),in:&early)
                #expect(opened && joined)
            } else {
                let opened = confirm("a","b",.new,in:&early)
                let before = early.links.filter { $0.current == ["b"] }.map(\.track)
                let joined = confirm("b","c",Tracking.identity(known:before,imported:[]),in:&late)
                #expect(opened && joined)
            }
            #expect(early.links.map(\.track) == late.links.map(\.track) && early.links.count == 1)
        }
    }

    @Test func tracksOfOneLesionAreUnified() throws {
        let first = UUID(), second = UUID(), report = UUID()
        #expect(Tracking.identity(known:[first,first],imported:[report]) == .known(first))
        #expect(Tracking.identity(known:[first,second],imported:[]) == .unified(first,replacing:[second]))
        #expect(Tracking.identity(known:[first,second],imported:[],exported:[second]) == .unified(second,replacing:[first]))
        // The identity of an imported report prevails, and two of them stay apart.
        #expect(Tracking.identity(known:[first,report,second],imported:[report],exported:[first,report]) == .unified(report,replacing:[first,second]))
        #expect(Tracking.identity(known:[first,report],imported:[report,first]) == .conflict)
        #expect(Tracking.Identity.conflict.track == nil)

        var history = Tracking.History()
        let revisions = ["b","c","d","e"].map { Tracking.Revision(key:$0,source:"at "+$0) }
        history.confirm(previous:["b"],current:["c"],registration:"fixed",track:second,revisions:revisions)
        func ruler(_ key: String) throws -> Tracking.ReportSelection {
            let item = Detection(key:key,unit:.mm,method:"ROI",value:12,center:[0,0,0],extent:[1,1,1])
            return try #require(Tracking.ReportSelection(kind:.longAxis,category:.target,measurement:item,context:"viewer"))
        }
        let selected = try history.select(ruler("b"),ruler("c"),for:history.links[0],revisions:revisions)
        let unified = history.unify([second],as:first)
        let again = history.confirm(previous:["b"],current:["c"],registration:"fixed",track:first,revisions:revisions)
        #expect(selected && unified && again)
        #expect(history.links.map(\.track) == [first] && history.links[0].report?.category == .target)
        #expect(history.links[0].priorReport?.kind == .longAxis)
        history.undoLast()
        history.undoLast()
        #expect(history.links.map(\.track) == [first] && history.links[0].report == nil)
        // Here the two tracks are of two lesions.
        history.confirm(previous:["d"],current:["e"],registration:"fixed",track:second,revisions:revisions)
        let links = history.links, mixed = history.unify([second],as:first)
        #expect(!mixed && history.links == links)
    }

    @Test func truncatedNativeSegmentStaysIncompleteInLargerField() {
        let whole = observation("whole",0)
        let clipped = observation("clipped",0,covered:false)
        let moved = clipped.projected(center:whole.center,extent:whole.extent,fits:true)
        #expect(!moved.covered)
        #expect(!whole.projected(center:whole.center,extent:whole.extent,fits:false).covered)
        for (before,after) in [(whole,moved),(moved,whole),(whole,clipped),(clipped,whole)] {
            let rows = Tracking.propose(previous:[before],current:[after],registered:true,
                                        compatiblePhase:true,bothSearchesComplete:true)
            #expect(!rows.contains { $0.status == .proposed || ($0.before != nil && $0.after != nil) })
            #expect(Tracking.Difference(from:before,to:after,earlier:.distantPast,later:.distantFuture) == nil)
        }
    }

    @Test func trackingRequiresIndependentSpatialAgreement() {
        func segment(_ key:String,_ x:Double,_ uid:String) -> Detection {
            .init(key:key,unit:.mL,method:"SEG",value:5,center:[x,0,0],extent:[12,12,12],trackingUID:uid)
        }
        let baseline = segment("a",0,"1.2.3")
        let candidates = [segment("b",0,"1.2.4"),segment("c",2,"1.2.3")]
        let proposals = Tracking.propose(previous:[baseline],current:candidates,
                                         registered:true,compatiblePhase:true,bothSearchesComplete:true)
        #expect(proposals.first?.after == 1)
        let distant = Tracking.propose(previous:[baseline],current:[segment("d",80,"1.2.3")],
                                      registered:true,compatiblePhase:true,bothSearchesComplete:false)
        #expect(distant.allSatisfy { $0.status == .notAssessable })
        // A rejected match still carries identity evidence. A complete
        // search cannot turn the same UID into two absence claims.
        let conflicting = Tracking.propose(previous:[baseline],current:[segment("d",80,"1.2.3")],
                                           registered:true,compatiblePhase:true,bothSearchesComplete:true)
        #expect(conflicting.map(\.status) == [.ambiguous,.ambiguous])
        #expect(conflicting.allSatisfy { $0.before == nil || $0.after == nil })
        let unrelated = Tracking.propose(previous:[baseline],current:[segment("d",80,"1.2.4")],
                                          registered:true,compatiblePhase:true,bothSearchesComplete:true)
        #expect(unrelated.map(\.status) == [.notFound,.possibleNew])
    }

    @Test func mixedSourcesCannotEstablishAbsence() {
        let subset = Detection(key:"subset",unit:.mL,method:"SEG 3D",value:0.3,center:.zero,
                               extent:[8,8,8],organ:"lung",allowsAbsenceInference:false)
        let complete = observation("all",80)
        for (a,b) in [(subset,complete),(complete,subset)] {
            let rows = Tracking.propose(previous:[a],current:[b],registered:true,
                                        compatiblePhase:true,bothSearchesComplete:true)
            #expect(rows.allSatisfy { $0.status == .notAssessable })
        }
    }

    @Test func identityConflictCannotBeBypassedByAnUntaggedNeighbor() {
        func entry(_ key: String, _ x: Double, _ uid: String?) -> Detection {
            .init(key:key,unit:.mL,method:"SEG",value:1,center:[x,0,0],
                  extent:[8,8,8],trackingUID:uid)
        }
        let prior = [entry("a",0,"1.2.3")]
        for x in [3.0, 70] {
            let later = [entry("unknown",0,nil),entry("uid",x,"1.2.3")]
            for (a,b) in [(prior,later),(later,prior)] {
                let rows = Tracking.propose(previous:a,current:b,registered:true,
                                            compatiblePhase:true,bothSearchesComplete:true)
                let matches = rows.filter { $0.status == .proposed }
                #expect(matches.count == (x == 3 ? 1 : 0))
                for row in matches {
                    #expect(row.before.map { a[$0].trackingUID } == "1.2.3")
                    #expect(row.after.map { b[$0].trackingUID } == "1.2.3")
                }
                #expect(!rows.contains { $0.status == .possibleNew || $0.status == .notFound })
            }
        }
        let duplicates = [entry("first",0,"1.2.3"),entry("second",4,"1.2.3")]
        let rows = Tracking.propose(previous:prior,current:duplicates,registered:true,
                                    compatiblePhase:true,bothSearchesComplete:true)
        #expect(rows.allSatisfy { $0.status == .ambiguous })
    }

    @Test func localAdjustmentNeedsIndependentSpatialSupport() {
        let a = observation("target",0)
        func control(_ key: String, _ x: Double, _ y: Double = 0) -> Tracking.Control {
            .init(code:key,mapped:[x,y,0],observed:[x+2,y,0])
        }
        let left = control("left",-30)
        let right = control("right",30)
        #expect(Tracking.refinement(for:a,controls:[left,control("distant",-85)]) == .rigid)
        #expect(Tracking.refinement(for:a,controls:[left,control("near",-12)]) == .rigid)
        #expect(Tracking.refinement(for:a,controls:[left,right,control("bad",.nan)]) == .rejected)
        #expect(Tracking.refinement(for:a,controls:[left,right,control("alias",30)]) == .rejected)
        #expect(Tracking.refinement(for:a,controls:[left,control("other",27,5)]) ==
                .regional(offset:[2,0,0],support:2,worstMM:0))
    }

    @Test func regionalSwitchRequiresExplicitReview() {
        let rigid = [observation("prior",0)]
        let shifted = [observation("prior",3)]
        for candidates in [[observation("rigid",0),observation("other",3)],
                           [observation("other",3),observation("rigid",0)]] {
            let result = Tracking.propose(previous:shifted,current:candidates,registered:true,
                                          compatiblePhase:true,bothSearchesComplete:true,rigidPrevious:rigid)
            #expect(result[0].status == .ambiguous)
            #expect(result[0].after.map { candidates[$0].key } == "other")
            #expect(result[0].alternatives.map { candidates[$0].key } == ["rigid"])
            #expect(result[1].status == .ambiguous)
        }
        let displaced = Tracking.propose(previous:[observation("a",3),observation("b",0)],
                                         current:[observation("only",0)],registered:true,compatiblePhase:true,
                                         bothSearchesComplete:true,rigidPrevious:[observation("a",0),observation("b",3)])
        #expect(displaced.allSatisfy { $0.status == .ambiguous })
        let stale = Tracking.propose(previous:shifted,current:rigid,registered:true,
                                     compatiblePhase:true,bothSearchesComplete:true,
                                     rigidPrevious:[observation("different",0)])
        #expect(stale.allSatisfy { $0.status == .notAssessable })
    }

    @Test func identicalControlMotionIncludesTheLimitInBothDirections() {
        for (x, offset) in [(16.0,3.0), (19.0,-3.0)] {
            let controls = [x,x+64].enumerated().map { index, column in
                Tracking.Control(code:String(index),mapped:[column,0,0],observed:[column+offset,0,0])
            }
            let target = observation("target",48)
            #expect(Tracking.refinement(for:target,controls:controls) ==
                    .regional(offset:[offset,0,0],support:2,worstMM:0))
            let excessive = controls.map {
                Tracking.Control(code:$0.code,mapped:$0.mapped,observed:$0.observed+[offset/10000,0,0])
            }
            #expect(Tracking.refinement(for:target,controls:excessive) == .rejected)
        }
    }

    @Test func incompatibleMethodIsNotACompleteSearch() {
        let baseline = observation("prior",0)
        for other in [observation("later",80,unit:.mm),observation("broken",.nan),
                      observation("missing",80,volume:0)] {
            let result = Tracking.propose(previous:[baseline],current:[other],registered:true,
                                          compatiblePhase:true,bothSearchesComplete:true)
            #expect(result.allSatisfy { $0.status == .notAssessable })
        }
    }

    @Test func lostRigidPairCannotBecomeANewLesion() {
        func wide(_ key: String, _ x: Double) -> Detection {
            .init(key:key,unit:.mL,method:"SEG",value:120,center:[x,0,0],extent:[100,50,50])
        }
        let rigid = [wide("a",0)], later = [wide("b",29)]
        let baseline = Tracking.propose(previous:rigid,current:later,registered:true,
                                        compatiblePhase:true,bothSearchesComplete:true)
        #expect(baseline.map(\.status) == [.proposed])
        let adjusted = Tracking.propose(previous:[wide("a",-2)],current:later,registered:true,
                                        compatiblePhase:true,bothSearchesComplete:true,rigidPrevious:rigid)
        #expect(adjusted.map(\.status) == [.ambiguous,.ambiguous])
    }

    @Test func regionalResidualsAreIndependentAndBounded() throws {
        let a = observation("a",0)
        func control(_ key:String,_ x:Double,_ offset:Double) -> Tracking.Control {
            .init(code:key,mapped:[x,0,0],observed:[x+offset,0,0])
        }
        let left = control("left",-30,2)
        let right = control("right",30,2)
        let local = Tracking.refinement(for:a,controls:[left,right,control("other",180,-4)])
        #expect(local == .regional(offset:[2,0,0],support:2,worstMM:0))
        #expect(Tracking.refinement(for:a,controls:[right,left]) == local)
        #expect(Tracking.refinement(for:a,controls:[left,control("self",1,2)]) == .rigid)
        #expect(Tracking.refinement(for:a,controls:[left,control("near",-31,2)]) == .rigid)
        #expect(Tracking.refinement(for:a,controls:[left,control("weak",30,0)]) == .rigid)
        #expect(Tracking.refinement(for:a,controls:[left,left]) == .rejected)
        #expect(Tracking.refinement(for:a,controls:[left,control("bad",30,-2)]) == .rejected)
        #expect(Tracking.refinement(for:a,controls:[control("l",-30,4),control("r",30,4)]) == .rejected)
        let clipped = observation("a",0,covered:false)
        #expect(Tracking.refinement(for:clipped,controls:[left,right]) == .rejected)
        guard case let .regional(offset,_,_) = local else { Issue.record("Missing translation"); return }
        let mapped = a.projected(center:a.center+offset,extent:a.extent,fits:true)
        let options = [observation("other",-1),observation("match",2)]
        let after = Tracking.propose(previous:[mapped],current:options,registered:true,
                                     compatiblePhase:true,bothSearchesComplete:false)
        #expect(after.first?.after == 1 && after.first?.distanceMM == 0)
        #expect(mapped.value == a.value && a.center.x == 0)
    }

    @Test func contrastCannotBeOverriddenByCheckbox() {
        func finding(_ phase:String?) -> Detection {
            .init(key:"target",unit:.mL,method:"SEG",value:3,center:.zero,extent:[5,5,5],contrast:phase)
        }
        let earlier = finding("arterial")
        for later in [finding("portal"),finding(nil)] {
            let rows = Tracking.propose(previous:[earlier],current:[later],registered:true,
                                        compatiblePhase:true,bothSearchesComplete:true)
            #expect(rows.allSatisfy { $0.status == .notAssessable })
            #expect(Tracking.Difference(from:earlier,to:later,earlier:.distantPast,later:.distantFuture) == nil)
        }
        #expect(earlier.projected(center:.zero,extent:[4,4,4],fits:true).compatible(with:earlier))
    }

    @Test func retainedComponentsAreNotAnExhaustiveSearch() {
        func candidate(_ key:String, _ x:Double) -> Detection {
            .init(key:key,unit:.mL,method:"SEG 3D",value:0.3,center:[x,0,0],extent:[8,8,8],
                  organ:"lung",allowsAbsenceInference:false)
        }
        let first = candidate("first",1), second = candidate("second",65)
        let mapped = first.projected(center:[2,0,0],extent:first.extent,fits:true)
        for (before,after) in [([mapped],[]),([],[mapped]),([mapped],[second])] {
            let missing = Tracking.propose(previous:before,current:after,registered:true,
                                            compatiblePhase:true,bothSearchesComplete:true)
            #expect(missing.allSatisfy { $0.status == .notAssessable })
        }
        let matching = Tracking.propose(previous:[mapped,second],current:[candidate("b",65),candidate("a",3)],
                                        registered:true,compatiblePhase:true,bothSearchesComplete:false)
        #expect(matching.compactMap(\.after) == [1,0])
        #expect(matching.allSatisfy { $0.status == .proposed })
    }
}
