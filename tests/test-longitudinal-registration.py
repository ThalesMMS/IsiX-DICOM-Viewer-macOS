#!/usr/bin/env python3
"""Phantoms for the longitudinal registration core.

Known rigid transforms, landmark error, round trip, refusals, quality verdicts,
companion overlays with independent transforms and blend, the explicit
two-patient comparison selection, and the guided ROI copy planner (A237: each
ROI on its own physical slice, never on the active one). Tolerances are fixed
in the driver before any comparison.
"""
import private_tmpdir  # noqa: F401  - its TMPDIR holds the harness preference domains
import harness_defaults
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402  - ROIInterchange.swift writes IsiXROI's ROIInterchangeDocument
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
driver = r'''
import Foundation
import simd
import IsiXROI
func expect(_ ok: Bool, _ reason: String) { if !ok { fatalError(reason) } }
let exact = 1e-9, noisy = 0.6

// A known rigid transform: 10 degrees about z, then 5 degrees about x, then a translation.
let rz = simd_quatd(angle: 10 * .pi / 180, axis: SIMD3(0, 0, 1))
let rx = simd_quatd(angle: 5 * .pi / 180, axis: SIMD3(1, 0, 0))
let rotation = double3x3(rx * rz)
let translation = SIMD3<Double>(5, -3, 2)
var known = double4x4(SIMD4(rotation[0].x, rotation[0].y, rotation[0].z, 0), SIMD4(rotation[1].x, rotation[1].y, rotation[1].z, 0),
                      SIMD4(rotation[2].x, rotation[2].y, rotation[2].z, 0), SIMD4(translation.x, translation.y, translation.z, 1))
let knownTransform = RegistrationTransform(matrix: known)
let names = ["L1", "L2", "L3", "L4", "L5"]
let moving: [[Double]] = [[10, 20, 30], [-40, 15, 12], [25, -30, 60], [0, 0, -20], [33, 44, 5]]
let fixed = moving.map { knownTransform.apply($0) }

// 1. Exact recovery.
let result = LandmarkRegistration.solve(fixedNames: names, fixedPoints: fixed, movingNames: names.reversed(), movingPoints: moving.reversed(),
                                        movingBounds: nil, fixedBounds: nil)
expect(result.refusal == nil && result.transform != nil, "exact landmarks solve: \(result.refusal ?? "")")
let solved = result.transform!
var worst = 0.0
for r in 0..<4 { for c in 0..<4 { worst = max(worst, abs(solved.matrix[c][r] - known[c][r])) } }
expect(worst < exact, "matrix recovered within 1e-9 (worst \(worst))")
expect(result.quality!.rmsMM < exact && result.quality!.maxMM < exact, "zero landmark error")
expect(result.quality!.verdict == .accepted, "exact fit accepted")
expect(result.quality!.landmarkCount == 5, "five landmarks counted")
expect(solved.algorithm.contains("Horn") && !solved.version.isEmpty, "algorithm and version recorded")

// 2. Round trip through the inverse and row-major conversion.
for p in moving {
    let back = solved.inverse.apply(solved.apply(p))
    expect(zip(back, p).allSatisfy { abs($0 - $1) < exact }, "inverse round trip")
}
let rebuilt = RegistrationTransform(rowMajor: solved.rowMajor)!
expect(zip(rebuilt.apply(moving[0]), solved.apply(moving[0])).allSatisfy { abs($0 - $1) < exact }, "row-major round trip")
expect(solved.inverse.concatenated(after: solved).isIdentity, "T^-1 T is the identity")
expect(RegistrationTransform(rowMajor: [1, 2, 3]) == nil, "16 finite numbers required")

// 3. Deterministic noise: RMS bounded, still accepted.
let perturbed = fixed.enumerated().map { i, p in [p[0] + 0.4 * (i % 2 == 0 ? 1 : -1), p[1] - 0.3, p[2] + 0.2 * Double(i - 2)] }
let noisyResult = LandmarkRegistration.solve(fixedNames: names, fixedPoints: perturbed, movingNames: names, movingPoints: moving,
                                             movingBounds: nil, fixedBounds: nil)
expect(noisyResult.quality!.rmsMM > 0 && noisyResult.quality!.rmsMM < noisy, "noisy RMS \(noisyResult.quality!.rmsMM) within 0.6 mm")
expect(noisyResult.quality!.verdict == .accepted, "sub-millimetre noise accepted")

// 4. Refusals, each by reason.
expect(LandmarkRegistration.solve(fixedNames: ["A", "B"], fixedPoints: [fixed[0], fixed[1]], movingNames: ["A", "B"], movingPoints: [moving[0], moving[1]],
                                  movingBounds: nil, fixedBounds: nil).refusal?.contains("at least 3") == true, "two landmarks refused")
let line: [[Double]] = [[0, 0, 0], [1, 0, 0], [2, 0, 0], [3, 0, 0]]
expect(LandmarkRegistration.solve(fixedNames: ["A", "B", "C", "D"], fixedPoints: line, movingNames: ["A", "B", "C", "D"], movingPoints: line,
                                  movingBounds: nil, fixedBounds: nil).refusal?.contains("collinear") == true, "collinear refused")
expect(LandmarkRegistration.solve(fixedNames: names, fixedPoints: fixed, movingNames: ["L1", "L2", "L3", "L4", "X"], movingPoints: moving,
                                  movingBounds: nil, fixedBounds: nil).refusal?.contains("two by two") == true, "unpaired name refused")
expect(LandmarkRegistration.solve(fixedNames: ["L1", "L1", "L3", "L4", "L5"], fixedPoints: fixed, movingNames: names, movingPoints: moving,
                                  movingBounds: nil, fixedBounds: nil).refusal?.contains("repeated") == true, "repeated name refused")
expect(LandmarkRegistration.solve(fixedNames: names, fixedPoints: fixed, movingNames: Array(names.prefix(4)), movingPoints: Array(moving.prefix(4)),
                                  movingBounds: nil, fixedBounds: nil).refusal?.contains("same number") == true, "count mismatch refused")
expect(LandmarkRegistration.solve(fixedNames: names, fixedPoints: fixed, movingNames: names, movingPoints: [[Double.nan, 0, 0]] + Array(moving.dropFirst()),
                                  movingBounds: nil, fixedBounds: nil).refusal?.contains("finite") == true, "NaN refused")

// 5. Quality verdicts: a 30 mm outlier rejects; a volume carried away rejects even with perfect landmarks.
var outlier = fixed; outlier[0][0] += 30
let bad = LandmarkRegistration.solve(fixedNames: names, fixedPoints: outlier, movingNames: names, movingPoints: moving, movingBounds: nil, fixedBounds: nil)
expect(bad.quality!.verdict == .rejected && bad.quality!.reasons.contains { $0.contains("RMS") } && !bad.isUsable, "large landmark error rejected with reason")
expect(bad.quality!.worstLandmark == "L1", "the landmark that is off is named: \(bad.quality!.worstLandmark ?? "none")")
// Two names swapped on one series.
let swapped = LandmarkRegistration.solve(fixedNames: ["L2", "L1", "L3", "L4", "L5"], fixedPoints: fixed, movingNames: names, movingPoints: moving, movingBounds: nil, fixedBounds: nil)
expect(!swapped.isUsable && swapped.quality!.summary.contains("RMS"), "swapped names are rejected, with the RMS: \(swapped.quality!.summary)")
let sentence = "The landmark registration was rejected: " + swapped.rejectionReason
expect(sentence.components(separatedBy: "rejected").count == 2 && swapped.rejectionReason.contains("RMS") && swapped.quality!.reasons.allSatisfy(sentence.contains),
       "the sentence of a rejected fit says rejected once, with the numbers and the reasons: \(sentence)")
expect(swapped.quality!.summary == "rejected: " + swapped.rejectionReason, "the preview says the verdict before the same numbers: \(swapped.quality!.summary)")
let movingBox = VolumeBounds(minimum: [-50, -50, -30], maximum: [50, 50, 70])!
let farBox = VolumeBounds(minimum: [400, 400, 400], maximum: [500, 500, 500])!
let away = LandmarkRegistration.solve(fixedNames: names, fixedPoints: fixed, movingNames: names, movingPoints: moving, movingBounds: movingBox, fixedBounds: farBox)
expect(away.quality!.overlapFraction == 0 && away.quality!.verdict == .rejected && away.quality!.reasons.contains { $0.contains("overlap") },
       "no overlap rejected even with zero landmark error")
let nearBox = VolumeBounds(minimum: [-45, -45, -25], maximum: [55, 55, 75])!
let close = LandmarkRegistration.solve(fixedNames: names, fixedPoints: fixed, movingNames: names, movingPoints: moving, movingBounds: movingBox, fixedBounds: nearBox)
expect(close.quality!.overlapFraction > 0.6 && close.quality!.verdict == .accepted, "overlapping volumes accepted (\(close.quality!.overlapFraction))")
// 5a. The overlap is that of the smaller volume: a focused exam inside a wide one is accepted whichever of them moves.
func centred(_ x: Double, _ y: Double, _ z: Double, at shift: Double = 0) -> VolumeBounds {
    VolumeBounds(minimum: [-x / 2 + shift, -y / 2, -z / 2], maximum: [x / 2 + shift, y / 2, z / 2])!
}
func solvedExactly(_ movingBounds: VolumeBounds, _ fixedBounds: VolumeBounds) -> RegistrationQuality {
    LandmarkRegistration.solve(fixedNames: names, fixedPoints: moving, movingNames: names, movingPoints: moving,
                               movingBounds: movingBounds, fixedBounds: fixedBounds).quality!
}
for (wide, focused) in [(centred(500, 500, 700), centred(380, 300, 240)), (centred(700, 700, 1000), centred(400, 400, 450)),
                        (centred(400, 400, 680), centred(380, 380, 320)), (centred(400, 400, 450), centred(380, 380, 220))] {
    for quality in [solvedExactly(wide, focused), solvedExactly(focused, wide)] {
        expect(quality.verdict == .accepted && abs(quality.overlapFraction - 1) < 1e-9, "a focused exam and a wide one: \(quality.summary)")
    }
}
for (shift, verdict) in [(500.0, RegistrationVerdict.rejected), (350, .rejected), (300, .warning), (200, .accepted)] {
    // 380 mm wide beside 500: the smaller one keeps (440 - shift) / 380 of its width.
    for quality in [solvedExactly(centred(500, 500, 700), centred(380, 300, 240, at: shift)), solvedExactly(centred(380, 300, 240, at: shift), centred(500, 500, 700))] {
        expect(quality.verdict == verdict && (verdict == .accepted || quality.reasons.contains { $0.contains("overlap") }),
               "\(shift) mm aside: \(quality.summary)")
    }
}
expect(solvedExactly(centred(500, 500, 0), centred(500, 500, 700)).verdict == .rejected, "a volume without thickness overlaps nothing")
func anchors(_ positions: [[Double]]) -> [LandmarkRegistration.Anchor] {
    zip(names, positions).map { .init(code: $0, centroid: SIMD3<Double>($1), volume: 25) }
}
let firstAnchors = anchors(moving), nextAnchors = anchors(fixed)
func assessed(_ a: [LandmarkRegistration.Anchor], _ b: [LandmarkRegistration.Anchor]) -> Bool {
    LandmarkRegistration.anatomical(moving: a, fixed: b, movingBounds: movingBox, fixedBounds: nearBox) != nil
}
expect(assessed(firstAnchors, nextAnchors.reversed()), "independent anatomical landmarks recover translation and rotation")
expect(!assessed(Array(firstAnchors.prefix(3)), nextAnchors), "automatic fit needs held-out evidence")
expect(!assessed(firstAnchors, nextAnchors + [nextAnchors[1]]), "ambiguous anatomical structure")
var unreliable = nextAnchors
unreliable[0].centroid.x += 12
expect(!assessed(firstAnchors, unreliable), "anatomical mismatch")
unreliable = nextAnchors
unreliable[3].volume /= 2
expect(!assessed(firstAnchors, unreliable), "partial organ")
var outsideMoving = firstAnchors, outsideFixed = nextAnchors
outsideMoving[0].centroid = SIMD3<Double>(310, 20, 30)
outsideFixed[0].centroid = knownTransform.apply(outsideMoving[0].centroid)
expect(!assessed(outsideMoving, outsideFixed), "even a perfect residual cannot put a landmark outside its volume")
var coincidentMoving = firstAnchors, coincidentFixed = nextAnchors
coincidentMoving[0].centroid = coincidentMoving[1].centroid
coincidentFixed[0].centroid = coincidentFixed[1].centroid
expect(!assessed(coincidentMoving, coincidentFixed), "two codes at one location cannot be independent anchors")
expect(LandmarkRegistration.anatomical(moving: firstAnchors, fixed: nextAnchors, movingBounds: nil, fixedBounds: nearBox) == nil,
       "no automatic alignment without coverage evidence")
// The automatic route still asks each volume to cover the other, though the smaller one lies whole in the larger.
let wideBox = VolumeBounds(minimum: [-150, -150, -130], maximum: [150, 150, 170])!
for (movingField, fixedField) in [(wideBox, nearBox), (movingBox, wideBox)] {
    let fit = LandmarkRegistration.solve(fixedNames: names, fixedPoints: fixed, movingNames: names, movingPoints: moving, movingBounds: movingField, fixedBounds: fixedField)
    expect(fit.quality!.verdict == .accepted, "the landmarks accept it: \(fit.quality!.summary)")
    expect(LandmarkRegistration.anatomical(moving: firstAnchors, fixed: nextAnchors, movingBounds: movingField, fixedBounds: fixedField) == nil,
           "no automatic alignment with partial coverage")
}
// Vertebrae bowed by 5 mm over 105 mm predict each other well whatever the turn about the spine: no automatic alignment.
let vertebrae = [[0.0, 0, -52.5], [0, 4.4, -17.5], [0, 4.4, 17.5], [0, 0, 52.5]]
expect(LandmarkRegistration.anatomical(moving: anchors(vertebrae), fixed: anchors(vertebrae), movingBounds: wideBox, fixedBounds: wideBox) == nil,
       "no automatic alignment by organs nearly in line")
expect(LandmarkRegistration.anatomical(moving: anchors(vertebrae.map { [$0[0], $0[1] * 6, $0[2]] }), fixed: anchors(vertebrae.map { [$0[0], $0[1] * 6, $0[2]] }),
                                       movingBounds: wideBox, fixedBounds: wideBox) != nil, "the same organs away from a line align")
expect(VolumeBounds(minimum: [1, 0, 0], maximum: [0, 1, 1]) == nil, "inverted bounds refused")

// 5b. Landmarks along a spine fit each other well and leave the rotation about it loose. Marked by hand (1 mm in
// the plane and 1.5 mm across the slices, on each series), three or four of them are never accepted for a ROI
// 100 mm from the spine; landmarks spread over the field, with the same hand, are.
struct Marks { // A fixed sequence, so that every run marks alike.
    var state: UInt64 = 20260923
    mutating func uniform() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return (Double(state >> 11) + 0.5) / Double(1 << 53)
    }
    mutating func off() -> SIMD3<Double> {
        func normal() -> Double { (-2 * log(uniform())).squareRoot() * cos(2 * .pi * uniform()) }
        return SIMD3(normal(), normal(), 1.5 * normal())
    }
}
var hand = Marks()
func judged(_ points: [SIMD3<Double>], target: SIMD3<Double>, draws: Int) -> [LandmarkRegistrationResult] {
    let named = Array(names.prefix(points.count))
    return (0..<draws).map { _ in
        let marked = points.map { p -> [Double] in let q = p + hand.off(); return [q.x, q.y, q.z] }
        let seen = points.map { p -> [Double] in let q = knownTransform.apply(p) + hand.off(); return [q.x, q.y, q.z] }
        return LandmarkRegistration.solve(fixedNames: named, fixedPoints: seen, movingNames: named, movingPoints: marked,
                                          movingBounds: nil, fixedBounds: nil, movingTargets: [target], fixedTargets: [])
    }
}
let spines: [[SIMD3<Double>]] = [
    [SIMD3(0, 0, -70), SIMD3(0, 15, 0), SIMD3(0, 0, 70)], [SIMD3(0, 0, -90), SIMD3(0, 18, 0), SIMD3(0, 0, 90)],
    [SIMD3(0, 0, -90), SIMD3(0, 15, -30), SIMD3(0, 15, 30), SIMD3(0, 0, 90)], [SIMD3(0, 0, -35), SIMD3(0, 4, 0), SIMD3(0, 0, 35)]]
for spine in spines {
    for result in judged(spine, target: SIMD3(100, 0, 0), draws: 500) {
        guard let quality = result.quality else { expect(result.refusal!.contains("collinear"), "refused as a line"); continue }
        expect(quality.verdict != .accepted && quality.reasons.contains { $0.contains("nearly in line") },
               "landmarks along a spine are not accepted 100 mm away: \(quality.summary)")
    }
}
// The same landmarks serve a lesion of the spine itself, and a fit that is exact on them still tells the error elsewhere.
func exactly(_ points: [SIMD3<Double>], targets: [SIMD3<Double>]) -> RegistrationQuality {
    let named = Array(names.prefix(points.count))
    return LandmarkRegistration.solve(fixedNames: named, fixedPoints: points.map { [$0.x, $0.y, $0.z] }, movingNames: named, movingPoints: points.map { [$0.x, $0.y, $0.z] },
                                      movingBounds: nil, fixedBounds: nil, movingTargets: targets, fixedTargets: []).quality!
}
expect(exactly(spines[0], targets: [SIMD3(0, 5, 20)]).verdict == .accepted, "a lesion among the landmarks")
let beside = exactly(spines[0], targets: [SIMD3(0, 5, 20), SIMD3(100, 0, 0)])
expect(beside.verdict == .warning && (11.5...14).contains(beside.targetErrorMM!) && beside.summary.contains("error expected at the ROIs up to 1"),
       "the worst position decides, and the summary shows it beside the RMS: \(beside.summary)")
expect(exactly(spines[3], targets: [SIMD3(100, 0, 0)]).verdict == .rejected, "a short spine leaves a ROI 100 mm away nowhere")
expect(exactly(spines[0], targets: []).targetErrorMM == nil, "no position, no error to tell")
let spread: [SIMD3<Double>] = [SIMD3(-110, -20, -60), SIMD3(110, -30, -40), SIMD3(0, 90, 80)]
let spreadResults = judged(spread, target: SIMD3(100, 0, 0), draws: 500).compactMap(\.quality)
let within = spreadResults.filter { $0.rmsMM <= RegistrationQuality.acceptedRMSMM }
expect(spreadResults.count == 500 && within.count > 350 && within.allSatisfy { $0.verdict == .accepted && $0.targetErrorMM! < 5 },
       "spread landmarks are accepted whenever their residual is: \(within.count)")
// The line is measured in millimetres, whatever the order of the points.
func orders<T>(_ items: [T]) -> [[T]] {
    items.count < 2 ? [items] : items.indices.flatMap { i -> [[T]] in
        var rest = items; let first = rest.remove(at: i); return orders(rest).map { [first] + $0 }
    }
}
for (points, line) in [([SIMD3<Double>(0, 0, 0), SIMD3(0, 0, 100), SIMD3(0, 11, 200)], false), ([SIMD3(0, 0, 0), SIMD3(0, 0, 100), SIMD3(0, 2, 200)], true),
                       ([SIMD3(0, 0, 0), SIMD3(0, 0, 10), SIMD3(0, 4, 5)], false), ([SIMD3(5, 5, 5), SIMD3(5, 5, 5), SIMD3(9, 5, 5)], true)] {
    expect(orders(points).allSatisfy { LandmarkRegistration.isCollinear($0) == line }, "the order of \(points) does not matter")
}

// The five landmarks above determine the rigid fit. A separate pair of
// anatomical controls estimates motion. Only the scoring code knows the
// correspondence of the shuffled lesions or their true displacements.
func regionalFollowUp(organ: String, depth: Double, days: Int, motion: Double) {
    typealias FollowUp = LesionFollowUp
    typealias Target = FollowUp.Observation
    typealias Point = SIMD3<Double>
    let controls = [-40.0, 40.0].enumerated().map { n, x in
        let point = Point(x,0,depth)
        return FollowUp.Control(code:"structure-\(n)",mapped:solved.apply(point),
                                observed:knownTransform.apply(point) + Point(0,motion,0))
    }
    func entry(_ key: String, _ center: Point, _ volume: Double, covered: Bool = true) -> Target {
        Target(key:key,unit:.mL,method:"SEG",value:volume,center:center,extent:[10,10,10],
               organ:organ,covered:covered)
    }
    let left = Point(-18,0,depth), right = Point(18,0,depth)
    let prior = [entry("p0",left,10),entry("p1",right,10),entry("p2",Point(0,-34,depth),10)]
    let rigid = prior.map { $0.projected(center:solved.apply($0.center),extent:$0.extent,fits:true) }
    let adjusted = rigid.map { target -> Target in
        switch FollowUp.refinement(for:target,controls:controls) {
        case let .regional(offset,count,worst):
            expect(count == 2 && worst < exact, "both independent controls agree")
            return target.projected(center:target.center+offset,extent:target.extent,fits:true)
        case .rigid: return target
        case .rejected: fatalError("unexpected regional rejection")
        }
    }
    let date = Date(timeIntervalSince1970:0), next = date.addingTimeInterval(86400 * Double(days))
    let visit = [entry("v0",knownTransform.apply(right)+Point(0,motion,0),12),
                 entry("v1",knownTransform.apply(Point(0,33,depth)),10),
                 entry("v2",knownTransform.apply(left)+Point(0,motion,0),12),
                 entry("v3",knownTransform.apply(Point(75,0,depth)),10,covered:false)]
    let truth = [0:2, 1:0]
    for (mode, previous) in [("rigid",rigid),("regional",adjusted)] {
        let proposals = FollowUp.propose(previous:previous,current:visit,registered:true,compatiblePhase:true,
                                         bothSearchesComplete:true,rigidPrevious:rigid)
        let matched = proposals.filter { $0.status == .proposed }
        let correct = matched.filter { row in
            guard let i = row.before, let j = row.after, truth[i] == j else { return false }
            let difference = FollowUp.Difference(from:prior[i],to:visit[j],earlier:date,later:next)
            return difference?.change == 2 && difference?.percent == 20
        }
        let new = proposals.filter { $0.status == .possibleNew }.compactMap(\.after)
        let missing = proposals.filter { $0.status == .notFound }.compactMap(\.before)
        let refusals = proposals.filter { $0.status == .notAssessable }.compactMap(\.after)
        expect(matched.count == 2 && correct.count == 2, "match the independent identities and native volumes")
        expect(new == [1] && missing == [2] && refusals == [3], "distinguish coverage loss from absence")
        let errors = matched.compactMap(\.distanceMM)
        let targetError = mode == "rigid" ? motion : 0
        expect(errors.count == 2 && errors.allSatisfy { abs($0-targetError) < exact }, "expected localization error")
        print("follow-up \(organ) days=\(days) \(mode) correct=\(correct.count)/\(truth.count) " +
              "switches=\(matched.count-correct.count) new=\(new.count) falseNew=\(new.filter { $0 != 1 }.count) " +
              "unassessable=\(refusals.count) meanMM=\(errors.reduce(0,+)/Double(errors.count))")
    }
    let incomplete = FollowUp.propose(previous:adjusted,current:visit,registered:true,compatiblePhase:true,
                                      bothSearchesComplete:false,rigidPrevious:rigid)
    expect(incomplete.filter { $0.status == .notAssessable }.count == 3,
           "withhold new and not found after an incomplete search")
    // Controls can move while the lesions do not. Do not silently switch
    // to a different nearby lesion when this happens.
    let independent = [entry("stable",knownTransform.apply(left),10),entry("neighbor",visit[2].center,10)]
    let conflict = FollowUp.propose(previous:[adjusted[0]],current:independent,registered:true,
                                    compatiblePhase:true,bothSearchesComplete:true,rigidPrevious:[rigid[0]])
    expect(conflict.allSatisfy { $0.status == .ambiguous } && conflict.first?.alternatives == [0],
           "retain the competing rigid hypothesis for review")
}
for (organ,depth) in [("lung",20.0),("liver",-10.0),("node",5.0)] {
    for (days,motion) in [(7,1.0),(14,2.0),(35,2.5)] {
        regionalFollowUp(organ:organ,depth:depth,days:days,motion:motion)
    }
}

// 6. Companion overlays: independent transforms, blend, reject and reset.
let session = RegistrationSession(baseSeriesInstanceUID: "1.2.base", baseFrameOfReferenceUID: "1.2.frame.A")
let shared = session.addCompanion(seriesInstanceUID: "1.2.same", frameOfReferenceUID: "1.2.frame.A", blend: 0.5)
expect(shared.isAligned && shared.transform.isIdentity, "same frame of reference starts aligned with the identity")
let other = session.addCompanion(seriesInstanceUID: "1.2.other", frameOfReferenceUID: "1.2.frame.B", blend: 0.3)
expect(!other.isAligned, "a different frame of reference is not assumed aligned")
let generationBefore = session.generation
expect(session.setRegistration("1.2.other", result: result), "accepted registration attaches to its companion")
expect(other.isAligned && !other.transform.isIdentity && shared.transform.isIdentity, "companions keep independent transforms")
expect(!session.setRegistration("1.2.other", result: bad) && !other.isAligned, "a rejected registration leaves the companion unaligned")
let rejectedGeneration = session.generation
expect(session.companion("1.2.other")?.rejected == true, "a level lookup can see the registration refusal")
expect(session.companion("1.2.absent") == nil && session.generation == rejectedGeneration,
       "checking the level match eligibility cannot create or reset a registration")
session.setBlend("1.2.other", blend: 1.7); expect(other.blend == 1, "blend clamps to 0...1")
session.setBlend("1.2.same", blend: 0.25); expect(shared.blend == 0.25 && other.blend == 1, "blend is per companion")
expect(session.setRegistration("1.2.other", result: result) && other.isAligned, "re-registration restores alignment")
session.reject("1.2.other"); expect(!other.isAligned, "user rejection")
session.reset("1.2.other"); expect(other.transform.isIdentity && !other.isAligned && other.quality == nil, "reset of a foreign frame is identity but unaligned")
session.reset("1.2.same"); expect(shared.isAligned, "reset of a shared frame is aligned identity")
expect(session.generation > generationBefore + 5, "every edit advances the generation panes check")
session.removeCompanion("1.2.other"); expect(session.companions.count == 1, "companion removal")
expect(session.setRegistration("1.2.missing", result: result) == false, "unknown companion ignored")
// What may be placed is decided by the fit, fused or not; only a companion keeps the outcome.
let refusedFit = LandmarkRegistration.solve(fixedNames: ["A"], fixedPoints: [fixed[0]], movingNames: ["A"], movingPoints: [moving[0]], movingBounds: nil, fixedBounds: nil)
let fused = session.addCompanion(seriesInstanceUID: "1.2.fused", frameOfReferenceUID: "1.2.frame.B", blend: 0.5)
for uid in ["1.2.fused", "1.2.dropped"] {
    expect(session.transform(for: uid, result: result)?.rowMajor == solved.rowMajor, "an accepted fit places \(uid)")
    expect(uid == "1.2.dropped" || (fused.isAligned && !fused.transform.isIdentity), "the companion keeps the accepted fit")
    expect(session.transform(for: uid, result: bad) == nil && session.transform(for: uid, result: refusedFit) == nil, "a rejected or refused fit places nothing of \(uid)")
    expect(!fused.isAligned || uid == "1.2.dropped", "the companion is left unaligned by it")
}
expect(session.companion("1.2.dropped") == nil, "a series that is not fused is not made a companion")
// A decision holds for the frame it was taken in: the follow-up and the anatomical synchronization read it with the
// frame the other viewer shows the series in, which is the base's once Registration resampled the series.
expect(session.transform(for: "1.2.fused", result: result) != nil
       && session.decision(for: "1.2.fused", frameOfReferenceUID: "1.2.frame.B") === fused, "the points of the guided copy decide for the series as it was")
expect(session.decision(for: "1.2.fused", frameOfReferenceUID: "1.2.frame.A") == nil, "the series resampled onto the base is not judged by the points of its former frame")
_ = session.transform(for: "1.2.fused", result: refusedFit)
expect(session.decision(for: "1.2.fused", frameOfReferenceUID: "1.2.frame.B")?.rejected == true
       && session.decision(for: "1.2.fused", frameOfReferenceUID: "1.2.frame.A") == nil, "a refusal still holds for the series that was not resampled, and for it alone")
expect(session.decision(for: "1.2.same", frameOfReferenceUID: "1.2.frame.A") == nil
       && session.decision(for: "1.2.absent", frameOfReferenceUID: "1.2.frame.A") == nil, "nothing was decided about a series in the base's frame, or not fused")

// 7. Two-patient comparison: explicit, by study UID, persisted, never by name.
let defaults = UserDefaults(suiteName: harnessDomainName("org.horos.test.comparison.\(UUID().uuidString)"))!
expect(PatientComparisonSelection(firstPatientID: "P1", firstStudyInstanceUID: "1.2.s1", secondPatientID: "P2", secondStudyInstanceUID: "1.2.s1") == nil,
       "the same study cannot be compared with itself")
let selection = PatientComparisonSelection(firstPatientID: "P1", firstStudyInstanceUID: "1.2.s1", secondPatientID: "P2", secondStudyInstanceUID: "1.2.s2")!
selection.store(in: defaults)
expect(PatientComparisonSelection.find(in: defaults, studyA: "1.2.s2", patientA: "P2", studyB: "1.2.s1", patientB: "P1") != nil, "found in either order")
expect(PatientComparisonSelection.find(in: defaults, studyA: "1.2.s1", patientA: "P9", studyB: "1.2.s2", patientB: "P2") == nil, "a different patient ID under the same study UID is not the same choice")
expect(PatientComparisonSelection.find(in: defaults, studyA: "1.2.s1", patientA: "P1", studyB: "1.2.s3", patientB: "P2") == nil, "another study is another comparison")
selection.store(in: defaults); expect(PatientComparisonSelection.stored(in: defaults).count == 1, "re-storing the same pair does not duplicate")
expect(PatientComparisonSelection.requiresExplicitChoice(patientA: "P1", nameA: "DOE^JOHN", patientB: "P1", nameB: "DOE^JANE"), "same ID, different names: ask")
expect(PatientComparisonSelection.requiresExplicitChoice(patientA: "P1", nameA: "DOE^JOHN", patientB: "P2", nameB: "DOE^JOHN"), "same name, different IDs: ask")
expect(!PatientComparisonSelection.requiresExplicitChoice(patientA: "P1", nameA: "DOE^JOHN", patientB: "P1", nameB: "DOE^JOHN"), "same patient: no comparison prompt")

// 8. Guided ROI copy.
func series(uid: String, frame: String, count: Int, spacing: Double, transform: RegistrationTransform?, coronal: Bool = false) -> ROIInterchangeSeries {
    let s = ROIInterchangeSeries(); s.studyInstanceUID = "1.2.study"; s.seriesInstanceUID = uid; s.frameOfReferenceUID = frame
    for i in 0..<count {
        let image = ROIInterchangeImage(); image.index = i; image.sopInstanceUID = uid + ".\(i)"; image.rows = 64; image.columns = 64
        image.pixelSpacingX = 1; image.pixelSpacingY = 1; image.sliceThickness = spacing
        var position = coronal ? SIMD3<Double>(-32, Double(i) * spacing, 32) : SIMD3<Double>(-32, -32, Double(i) * spacing)
        var row = coronal ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(1, 0, 0)
        var col = coronal ? SIMD3<Double>(0, 0, -1) : SIMD3<Double>(0, 1, 0)
        if let t = transform { position = t.apply(position); row = t.rotate(row); col = t.rotate(col) }
        image.imagePosition = [position.x, position.y, position.z]
        image.imageOrientation = [row.x, row.y, row.z, col.x, col.y, col.z]
        s.images.append(image)
    }
    return s
}
func polygon(_ name: String, _ points: [(Double, Double)]) -> ROIInterchangeROI {
    let roi = ROIInterchangeROI(); roi.name = name; roi.typeCode = ROIInterchangeType.closedPolygon.rawValue
    roi.points = points.map { NSValue(point: NSPoint(x: $0.0, y: $0.1)) }; return roi
}
let source = series(uid: "1.2.src", frame: "1.2.frame.A", count: 8, spacing: 2, transform: nil)
source.images[1].rois = [polygon("P1", [(10, 10), (20, 10), (20, 20)])]
source.images[3].rois = [polygon("P3", [(30, 30.5), (40, 30.5), (40, 40.5), (30, 40.5)])]
source.images[5].rois = [polygon("P5", [(5, 50.5), (15, 50.5), (10, 50.5)])] // along the centre of row 50: a line the coronal plane y = 18 contains
let point = ROIInterchangeROI(); point.name = "Pt6"; point.typeCode = ROIInterchangeType.point2D.rawValue; point.hasRect = true
point.rect = NSRect(x: 12, y: 34.5, width: 0, height: 0); source.images[6].rois = [point]
let brush = ROIInterchangeROI(); brush.name = "Brush2"; brush.typeCode = ROIInterchangeType.brush.rawValue
brush.brushWidth = 4; brush.brushHeight = 4; brush.brushOriginX = 20; brush.brushOriginY = 40; brush.brushMask = Data(repeating: 1, count: 16)
source.images[2].rois = [brush]

// 8a. Target = source geometry carried by the known transform; copying through it lands on the same slices and pixels.
let carried = series(uid: "1.2.dst", frame: "1.2.frame.B", count: 8, spacing: 2, transform: knownTransform)
let plan = GuidedROICopy.plan(source: source, target: carried, transform: knownTransform, offsetMM: [0, 0, 0])
expect(plan.placements.count == 5 && plan.refused.isEmpty, "every ROI placed: \(plan.summary)")
for p in plan.placed {
    expect(p.targetImageIndex == p.sourceImageIndex, "\(p.name) lands on its own physical slice, not the active one")
    expect(p.throughPlaneMM < 1e-6, "\(p.name) lies on the target plane")
    expect(p.provenance.contains("1.2.src") && p.provenance.contains("Horn"), "provenance names the source series and algorithm")
}
let p1 = plan.placed.first { $0.name == "P1" }!
expect(zip(p1.points, [[10.0, 10.0], [20, 10], [20, 20]]).allSatisfy { abs($0[0] - $1[0]) < 1e-6 && abs($0[1] - $1[1]) < 1e-6 }, "polygon pixels preserved through the rigid carry")
let pt = plan.placed.first { $0.name == "Pt6" }!
expect(abs(pt.rect.origin.x - 12) < 1e-6 && abs(pt.rect.origin.y - 34.5) < 1e-6, "2D point rect carried")
let br = plan.placed.first { $0.name == "Brush2" }!
expect(abs(br.rect.origin.x - 20) < 1e-6 && abs(br.rect.origin.y - 40) < 1e-6 && br.rect.size.width == 4, "brush origin carried without resampling")
expect(br.mask == Data(repeating: 0xFF, count: 16), "the brush's mask carried whole through the rigid carry")
expect(Set(plan.placed.map(\.targetImageIndex)).count == 5, "five ROIs on five distinct slices (A237)")

// 8b. Same frame, finer target: physical position decides the index.
let finer = series(uid: "1.2.fine", frame: "1.2.frame.A", count: 15, spacing: 1, transform: nil)
let finePlan = GuidedROICopy.plan(source: source, target: finer, transform: .identity, offsetMM: [0, 0, 0])
let fineIndex = Dictionary(uniqueKeysWithValues: finePlan.placed.filter { $0.name != "Brush2" }.map { ($0.name, $0.targetImageIndex) })
expect(fineIndex["P1"] == 2 && fineIndex["P3"] == 6 && fineIndex["P5"] == 10 && fineIndex["Pt6"] == 12, "finer target: 2, 6, 10, 12 (\(fineIndex))")
// A brush is a slab of the volume: every target image whose nearest source image is the brush's takes it,
// the image half way between two taking the one before it.
let fineBrush = finePlan.placed.filter { $0.name == "Brush2" }
expect(fineBrush.map(\.targetImageIndex) == [4, 5], "the brush of the image at 4 mm fills the target images at 4 and 5 mm (\(fineBrush.map(\.targetImageIndex)))")
expect(fineBrush.allSatisfy { $0.rect == NSRect(x: 20, y: 40, width: 4, height: 4) && $0.mask == Data(repeating: 0xFF, count: 16) }, "on the same pixel grid the mask is the same")

// 8c. Manual offset of one slice spacing moves every ROI one slice.
let shifted = GuidedROICopy.plan(source: source, target: series(uid: "1.2.dst2", frame: "1.2.frame.A", count: 8, spacing: 2, transform: nil),
                                 transform: .identity, offsetMM: [0, 0, 2])
expect(shifted.placed.allSatisfy { $0.targetImageIndex == $0.sourceImageIndex + 1 }, "manual +2 mm offset moves one slice")
expect(shifted.offsetMM == [0, 0, 2], "offset recorded in the plan")

// 8c'. A Length and a path keep their points in the patient: the transform carries them whole, across
// images, and the target image nearest their centre anchors them; the ROI beside them is copied as before.
let pathSource = series(uid: "1.2.srcpath", frame: "1.2.frame.A", count: 8, spacing: 2, transform: nil)
let pathRecord = polygon("Path4", [(10, 10), (20, 20), (30, 14)]); pathRecord.typeCode = ROIInterchangeType.openPolygon.rawValue
let vertices: [[Double]] = [[-22, -22, 0], [-12, -12, 6], [-2, -18, 8]]
pathRecord.volumePath = ["version": 1, "id": "path-1", "series": "1.2.srcpath", "frameOfReference": "1.2.frame.A", "temporalIndex": 0,
                         "points": vertices, "smoothed": true]
let lengthRecord = ROIInterchangeROI(); lengthRecord.name = "Length2"; lengthRecord.typeCode = ROIInterchangeType.length.rawValue
lengthRecord.points = [NSValue(point: NSPoint(x: 10, y: 10)), NSValue(point: NSPoint(x: 10, y: 20))]
lengthRecord.volumeLength = ["version": 1, "id": "length-1", "series": "1.2.srcpath", "frameOfReference": "1.2.frame.A", "temporalIndex": 0,
                             "a": [-22.0, -22.0, 2.0], "b": [-22.0, -12.0, 10.0], "referenceA": ["sopInstanceUID": "src"], "referenceB": ["sopInstanceUID": "src"],
                             "storageSOPInstanceUID": "1.2.srcpath.1", "storageFrame": 0]
pathSource.images[4].rois = [polygon("Beside", [(1, 1), (5, 1), (5, 5)]), pathRecord]
pathSource.images[1].rois = [lengthRecord]
let pathTarget = series(uid: "1.2.dstpath", frame: "1.2.frame.B", count: 8, spacing: 2, transform: knownTransform)
let pathPlan = GuidedROICopy.plan(source: pathSource, target: pathTarget, transform: knownTransform, offsetMM: [0, 0, 0])
let pathStatus = Dictionary(uniqueKeysWithValues: pathPlan.placements.map { ($0.name, $0) })
func near(_ a: [[Double]], _ b: [[Double]]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { $0.count == $1.count && zip($0, $1).allSatisfy { abs($0 - $1) < 1e-6 } } }
let path4 = pathStatus["Path4"]!, length2 = pathStatus["Length2"]!
expect(path4.status == .placed && path4.sourceROIIndex == 1, "a path is copied, keeping its index among the records of its image: \(path4.reason)")
expect(near(path4.patientPoints, vertices.map { let p = knownTransform.apply(SIMD3($0[0], $0[1], $0[2])); return [p.x, p.y, p.z] }),
       "the path's vertices are carried by the transform: \(path4.patientPoints)")
expect(path4.targetImageIndex == 2 && near(path4.points, [[10.5, 10.5], [20.5, 20.5], [30.5, 14.5]]),
       "the path is anchored on the image nearest its centre, with its vertices projected there: \(path4.targetImageIndex) \(path4.points)")
expect(length2.status == .placed && length2.targetImageIndex == 3 && near(length2.points, [[10.5, 10.5], [10.5, 20.5]]),
       "a Length whose ends are on images 2 and 6 is copied whole, anchored between them: \(length2.reason) \(length2.targetImageIndex) \(length2.points)")
expect(pathStatus["Beside"]?.status == .placed && pathStatus["Beside"]!.targetImageIndex == 4, "the ROI beside the path is still copied")
// The payloads the copies are registered with: the target's identity, a new id, the carried points.
let pathPayload = GuidedROICopy.copiedPayload(of: pathRecord, placement: path4, series: "1.2.dstpath", frameOfReference: "1.2.frame.B", references: [])
expect(pathPayload != nil && pathPayload!["series"] as? String == "1.2.dstpath" && pathPayload!["frameOfReference"] as? String == "1.2.frame.B"
       && pathPayload!["id"] as? String != "path-1" && pathPayload!["temporalIndex"] as? Int == 0 && pathPayload!["smoothed"] as? Bool == true
       && near(pathPayload!["points"] as? [[Double]] ?? [], path4.patientPoints), "the copied path's payload: \(String(describing: pathPayload))")
let targetReferences: [[AnyHashable: Any]] = [["sopInstanceUID": "1.2.dstpath.1"], ["sopInstanceUID": "1.2.dstpath.5"]]
let lengthPayload = GuidedROICopy.copiedPayload(of: lengthRecord, placement: length2, series: "1.2.dstpath", frameOfReference: "1.2.frame.B", references: targetReferences)
expect(lengthPayload != nil && near([lengthPayload!["a"] as? [Double] ?? [], lengthPayload!["b"] as? [Double] ?? []], length2.patientPoints)
       && (lengthPayload!["referenceB"] as? [AnyHashable: Any])?["sopInstanceUID"] as? String == "1.2.dstpath.5"
       && lengthPayload!["storageSOPInstanceUID"] == nil && lengthPayload!["series"] as? String == "1.2.dstpath",
       "the copied Length's payload: \(String(describing: lengthPayload))")
expect(GuidedROICopy.copiedPayload(of: lengthRecord, placement: length2, series: "s", frameOfReference: "f", references: []) == nil,
       "a Length needs a reference for each end")
expect(GuidedROICopy.copiedPayload(of: polygon("Plain", [(1, 1), (2, 2), (3, 1)]), placement: length2, series: "s", frameOfReference: "f", references: targetReferences) == nil,
       "a ROI drawn on one image has no payload in the patient")
let noFrame = series(uid: "1.2.noframe", frame: "", count: 8, spacing: 2, transform: nil)
let noFramePlan = GuidedROICopy.plan(source: pathSource, target: noFrame, transform: .identity, offsetMM: [0, 0, 0])
expect(noFramePlan.placements.first { $0.name == "Path4" }?.status == .unsupportedGeometry, "a target without a Frame of Reference cannot keep a path")

// 8d. Coronal target: polygons reprojected onto the coronal plane they share; pixel-geometry ROIs refused, by name.
let coronal = series(uid: "1.2.cor", frame: "1.2.frame.A", count: 64, spacing: 1, transform: nil, coronal: true)
let corPlan = GuidedROICopy.plan(source: source, target: coronal, transform: .identity, offsetMM: [0, 0, 0])
let corStatus = Dictionary(uniqueKeysWithValues: corPlan.placements.map { ($0.name, $0) })
expect(corStatus["Brush2"]!.status == .unsupportedGeometry && corStatus["Brush2"]!.reason.contains("not resampled"), "brush not resampled onto another orientation")
expect(corStatus["Pt6"]!.status == .unsupportedGeometry, "2D point keeps pixel geometry")
expect(corStatus["P5"]!.status == .placed && corStatus["P5"]!.targetImageIndex == 18, "a polygon at constant y lands on the coronal plane y = 18: \(corStatus["P5"]!.reason)")
expect(corStatus["P3"]!.status == .noSlice && corStatus["P3"]!.reason.contains("spans"), "a polygon spanning y is refused, not flattened")
expect(corStatus["P1"]!.status == .noSlice && corStatus["P1"]!.reason.contains("No target image"), "a polygon outside the coronal stack is refused")

// 8e. No target plane near: refused, never dropped onto the active slice.
let far = series(uid: "1.2.far", frame: "1.2.frame.A", count: 4, spacing: 2, transform: RegistrationTransform(rowMajor: [1,0,0,0, 0,1,0,0, 0,0,1,100, 0,0,0,1])!)
let farPlan = GuidedROICopy.plan(source: source, target: far, transform: .identity, offsetMM: [0, 0, 0])
expect(farPlan.placed.isEmpty && farPlan.placements.allSatisfy { $0.status == .noSlice }, "no slice within tolerance refuses every ROI")
expect(GuidedROICopy.planeTolerance(for: far) == 1 && GuidedROICopy.planeTolerance(for: finer) == 0.5, "tolerance is half the slice spacing, at least 0.5 mm")

// 8f. Two phases of one examination on different grids: thinner slices, smaller pixels and another origin.
// A source pixel at i is at -32 + i mm; a target pixel at j is at -32.25 + j / 2 mm: pixel i covers the target pixels 2i and 2i + 1.
let phases = series(uid: "1.2.plain", frame: "1.2.frame.A", count: 8, spacing: 2, transform: nil)
let shape = ROIInterchangeROI(); shape.name = "Bone"; shape.typeCode = ROIInterchangeType.brush.rawValue
shape.brushWidth = 2; shape.brushHeight = 2; shape.brushOriginX = 20; shape.brushOriginY = 40; shape.brushMask = Data([1, 0, 0, 1])
phases.images[2].rois = [shape]
let thin = series(uid: "1.2.contrast", frame: "1.2.frame.A", count: 15, spacing: 1, transform: nil)
for image in thin.images {
    image.pixelSpacingX = 0.5; image.pixelSpacingY = 0.5; image.rows = 128; image.columns = 128
    image.imagePosition = [-32.25, -32.25, image.imagePosition[2]]
}
let resampled = GuidedROICopy.plan(source: phases, target: thin, transform: .identity, offsetMM: [0, 0, 0])
expect(resampled.refused.isEmpty && resampled.placed.map(\.targetImageIndex) == [4, 5], "the brush goes to the thin slices at its position: \(resampled.summary)")
let on = UInt8(0xFF)
let expectedMask = Data([on, on, 0, 0,  on, on, 0, 0,  0, 0, on, on,  0, 0, on, on])
for placed in resampled.placed {
    expect(placed.rect == NSRect(x: 40, y: 80, width: 4, height: 4), "each source pixel covers two target pixels a side, from pixel 40, 80 (\(placed.rect))")
    expect(placed.mask == expectedMask, "the shape of the mask is kept on the finer grid")
}
// The other way, onto thicker slices and larger pixels: one target image, the pixels whose centres are inside the mask.
let block = ROIInterchangeROI(); block.name = "Block"; block.typeCode = ROIInterchangeType.brush.rawValue
block.brushWidth = 8; block.brushHeight = 8; block.brushOriginX = 40; block.brushOriginY = 80; block.brushMask = Data(repeating: 1, count: 64)
thin.images[4].rois = [block]; thin.images[5].rois = [block]
let coarse = GuidedROICopy.plan(source: thin, target: phases, transform: .identity, offsetMM: [0, 0, 0])
expect(coarse.placed.count == 1 && coarse.placed[0].targetImageIndex == 2 && coarse.placed[0].sourceImageIndex == 4,
       "a thick target image takes the brush of its nearest thin image, once: \(coarse.summary)")
expect(coarse.placed[0].rect == NSRect(x: 20, y: 40, width: 4, height: 4) && coarse.placed[0].mask == Data(repeating: on, count: 16), "eight small pixels a side are four large ones")
expect(coarse.refused.count == 1 && coarse.refused[0].status == .noSlice, "the brush of the thin image no thick image is nearest to is said, not copied")
// A manual offset of half a millimetre moves the mask one small pixel.
let nudged = GuidedROICopy.plan(source: phases, target: thin, transform: .identity, offsetMM: [0.5, 0, 0])
expect(nudged.placed.allSatisfy { $0.rect.origin.x == 41 && $0.rect.origin.y == 80 }, "the manual offset moves the resampled mask")

// 8f'. Between pixel sizes a ROI keeps its place in millimetres. Its points count from the corner of the first pixel
// and a mask by the centres of its pixels: an outline and a mask of the same pixels cover the same pixels of the target.
func grid(_ uid: String, side: Int, spacing: Double, origin: Double, _ rois: [ROIInterchangeROI] = []) -> ROIInterchangeSeries {
    let s = series(uid: uid, frame: "1.2.frame.A", count: 1, spacing: 3, transform: nil)
    let image = s.images[0]
    image.rows = side; image.columns = side; image.pixelSpacingX = spacing; image.pixelSpacingY = spacing
    image.imagePosition = [origin, origin, 0]; image.rois = rois
    return s
}
func pixels(_ name: String, _ first: Int, _ last: Int) -> [ROIInterchangeROI] {
    let mask = ROIInterchangeROI(); mask.name = name + " mask"; mask.typeCode = ROIInterchangeType.brush.rawValue
    let side = last - first + 1
    mask.brushWidth = side; mask.brushHeight = side; mask.brushOriginX = first; mask.brushOriginY = first; mask.brushMask = Data(repeating: 1, count: side * side)
    let a = Double(first), b = Double(last + 1)
    return [polygon(name, [(a, a), (b, a), (b, b), (a, b)]), mask]
}
func carry(_ rois: [ROIInterchangeROI], from: (Int, Double, Double), to: (Int, Double, Double)) -> (outline: [[Double]], mask: NSRect) {
    let plan = GuidedROICopy.plan(source: grid("1.2.from", side: from.0, spacing: from.1, origin: from.2, rois),
                                  target: grid("1.2.to", side: to.0, spacing: to.1, origin: to.2), transform: .identity, offsetMM: [0, 0, 0])
    expect(plan.placed.count == rois.count, "an outline and a mask are copied: \(plan.summary)")
    return (plan.placed[0].points, plan.placed.last!.rect)
}
let petGrid = (128, 4.07, -260.0), ctGrid = (512, 0.977, -250.0)
for (first, last, from, to) in [(60, 63, petGrid, ctGrid), (238, 254, ctGrid, petGrid), (100, 140, ctGrid, petGrid)] {
    let (outline, mask) = carry(pixels("Lesion", first, last), from: from, to: to)
    let covered = (0..<to.0).filter { (outline[0][0]...outline[2][0]).contains(Double($0) + 0.5) }
    expect(covered.first == Int(mask.minX) && covered.count == Int(mask.width) && mask.minX == mask.minY && mask.width == mask.height
           && near([outline[0], outline[2]], [[outline[0][0], outline[0][0]], [outline[2][0], outline[2][0]]]),
           "the outline of the pixels \(first)...\(last) covers \(covered), their mask \(mask)")
}
let lesion = carry(pixels("Lesion", 60, 63), from: petGrid, to: ctGrid)
expect(abs(lesion.outline[0][0] - 238.131) < 0.001 && lesion.mask == NSRect(x: 238, y: 238, width: 17, height: 17),
       "an outline of PET pixels is on the CT from \(lesion.outline[0][0]), its mask at \(lesion.mask)")
let halved = carry([polygon("Point", [(100.5, 100.5), (101.5, 100.5), (100.5, 101.5)])], from: (256, 0.98, 0), to: (512, 0.49, 0))
expect(near([halved.outline[0]], [[200.5, 200.5]]), "98 mm from the first pixel's centre, on 0.98 and on 0.49 mm: \(halved.outline[0])")

// 8g. The summary stays a few lines however many ROIs there are.
let many = series(uid: "1.2.many", frame: "1.2.frame.A", count: 8, spacing: 2, transform: nil)
for image in many.images {
    image.rois = (0..<30).map { n in
        let roi = ROIInterchangeROI(); roi.name = "Bone \(n)"; roi.typeCode = ROIInterchangeType.brush.rawValue
        roi.brushWidth = 2; roi.brushHeight = 2; roi.brushOriginX = n; roi.brushOriginY = n; roi.brushMask = Data(repeating: 1, count: 4)
        return roi
    }
}
let manyPlaced = GuidedROICopy.plan(source: many, target: series(uid: "1.2.same", frame: "1.2.frame.A", count: 8, spacing: 2, transform: nil), transform: .identity, offsetMM: [0, 0, 0])
expect(manyPlaced.placed.count == 240 && manyPlaced.summary.split(separator: "\n").count <= 6, "240 placements are summed up: \(manyPlaced.summary)")
expect(manyPlaced.summary.hasPrefix("240 ROI(s) placed on 8 target image(s)"), "the summary starts with the counts")
let manyRefused = GuidedROICopy.plan(source: many, target: coronal, transform: .identity, offsetMM: [0, 0, 0])
expect(manyRefused.refused.count == 240 && manyRefused.summary.split(separator: "\n").count == 1 && manyRefused.summary.hasPrefix("240 ROI(s) not copied: is a brush mask"),
       "240 refusals for one reason are one line: \(manyRefused.summary)")

// 8g'. The summary names an image by the number its viewer writes on it, which in a flipped series counts from the
// other end; a series read from a document has no viewer, and its images are numbered in their order.
let one = series(uid: "1.2.one", frame: "1.2.frame.A", count: 8, spacing: 2, transform: nil)
let mark = ROIInterchangeROI(); mark.name = "Mark"; mark.typeCode = ROIInterchangeType.brush.rawValue
mark.brushWidth = 2; mark.brushHeight = 2; mark.brushOriginX = 30; mark.brushOriginY = 30; mark.brushMask = Data(repeating: 1, count: 4)
one.images[2].rois = [mark]
let turned = series(uid: "1.2.turned", frame: "1.2.frame.A", count: 8, spacing: 2, transform: nil)
let inOrder = GuidedROICopy.plan(source: one, target: turned, transform: .identity, offsetMM: [0, 0, 0])
expect(inOrder.summary.contains("Mark (source slice 3) → target slice 3,"), "the images in their order: \(inOrder.summary)")
for image in turned.images { image.shownNumber = turned.images.count - image.index }
let onlyTarget = GuidedROICopy.plan(source: one, target: turned, transform: .identity, offsetMM: [0, 0, 0])
expect(onlyTarget.placed.first?.targetImageIndex == 2 && onlyTarget.summary.contains("Mark (source slice 3) → target slice 6,"),
       "a flipped target alone: \(onlyTarget.summary)")
for image in one.images { image.shownNumber = one.images.count - image.index }
let refusedMark = GuidedROICopy.plan(source: one, target: coronal, transform: .identity, offsetMM: [0, 0, 0])
expect(refusedMark.summary.hasPrefix("Mark (source slice 6): "), "the refusal of a ROI of a flipped source: \(refusedMark.summary)")

// 8g''. A 4D series lists the images of every time point; a ROI of the second goes to an image of the second, named by
// its place there: a ROI on an image, a Length and a path through the volume, and a brush.
func dynamic(_ uid: String) -> ROIInterchangeSeries {
    let s = series(uid: uid, frame: "1.2.frame.A", count: 20, spacing: 2, transform: nil)
    for image in series(uid: uid + ".late", frame: "1.2.frame.A", count: 20, spacing: 2, transform: nil).images {
        image.temporalIndex = 1
        s.images.append(image)
    }
    return s
}
let dynamicSource = dynamic("1.2.4d"), dynamicTarget = dynamic("1.2.4d.target")
for phase in 0..<2 {
    let span = ROIInterchangeROI(); span.name = "Span"; span.typeCode = ROIInterchangeType.length.rawValue
    span.volumeLength = ["a": [-22.0, -22.0, 10.0], "b": [-22.0, -12.0, 10.0]]
    let track = polygon("Track", [(10, 10), (20, 20)]); track.typeCode = ROIInterchangeType.openPolygon.rawValue
    track.volumePath = ["points": [[-22.0, -22.0, 8.0], [-12.0, -12.0, 12.0]]]
    let spot = ROIInterchangeROI(); spot.name = "Spot"; spot.typeCode = ROIInterchangeType.brush.rawValue
    spot.brushWidth = 2; spot.brushHeight = 2; spot.brushOriginX = 20; spot.brushOriginY = 20; spot.brushMask = Data(repeating: 1, count: 4)
    dynamicSource.images[phase * 20 + 5].rois = [polygon("Flat", [(10, 10), (20, 10), (20, 20)]), span, track, spot]
}
let dynamicPlan = GuidedROICopy.plan(source: dynamicSource, target: dynamicTarget, transform: .identity, offsetMM: [0, 0, 0])
expect(dynamicPlan.placed.map(\.name) == ["Flat", "Span", "Track", "Spot", "Flat", "Span", "Track", "Spot"]
       && dynamicPlan.placed.map(\.targetTemporalIndex) == [0, 0, 0, 0, 1, 1, 1, 1] && dynamicPlan.placed.allSatisfy { $0.targetImageIndex == 5 },
       "the slices of two time points: \(dynamicPlan.placed.map { [$0.targetTemporalIndex, $0.targetImageIndex] })")
expect(dynamicPlan.summary.hasPrefix("8 ROI(s) placed on 2 target image(s)")
       && dynamicPlan.summary.contains("Flat (source slice 6 of time point 1) → target slice 6 of time point 1,"), "the summary of two time points: \(dynamicPlan.summary)")
dynamicSource.images[5].rois = []
let latePlan = GuidedROICopy.plan(source: dynamicSource, target: dynamicTarget, transform: .identity, offsetMM: [0, 0, 0])
expect(latePlan.placed.count == 4 && latePlan.placed.allSatisfy { $0.targetTemporalIndex == 1 && $0.targetImageIndex == 5 && $0.targetImageNumber == 6 }, "the second time point alone: \(latePlan.summary)")

// 8h. A registration that leaves the planes tilted by a fraction of a degree about the centre of the field:
// the brush in the middle goes to the image of the polygon around the same pixels, whatever the corner of the
// field does; one so large that its corners leave the image is refused by name.
func field(_ uid: String, _ frame: String) -> ROIInterchangeSeries {
    let s = ROIInterchangeSeries(); s.studyInstanceUID = "1.2.study"; s.seriesInstanceUID = uid; s.frameOfReferenceUID = frame
    for i in 0..<41 {
        let image = ROIInterchangeImage(); image.index = i; image.sopInstanceUID = uid + ".\(i)"; image.rows = 512; image.columns = 512
        image.pixelSpacingX = 1; image.pixelSpacingY = 1; image.sliceThickness = 1
        image.imagePosition = [-255.5, -255.5, Double(i) - 20]; image.imageOrientation = [1, 0, 0, 0, 1, 0]
        s.images.append(image)
    }
    return s
}
func square(_ name: String, side: Int) -> ROIInterchangeROI {
    let roi = ROIInterchangeROI(); roi.name = name; roi.typeCode = ROIInterchangeType.brush.rawValue
    roi.brushWidth = side; roi.brushHeight = side; roi.brushOriginX = 256 - side / 2; roi.brushOriginY = 256 - side / 2
    roi.brushMask = Data(repeating: 1, count: side * side); return roi
}
for degrees in [0.0, 0.2, 0.4, 0.6, 0.8, -0.8] {
    let turn = double3x3(simd_quatd(angle: degrees * .pi / 180, axis: SIMD3<Double>(1, 0, 0)))
    let tilt = RegistrationTransform(matrix: double4x4(SIMD4(turn[0], 0), SIMD4(turn[1], 0), SIMD4(turn[2], 0), SIMD4(0, 0, 0, 1)))
    let tilted = field("1.2.tilted", "1.2.frame.A")
    tilted.images[20].rois = [square("Lesion", side: 10), polygon("Outline", [(251, 251), (260, 251), (260, 260), (251, 260)]), square("Organ", side: 300)]
    let plan = GuidedROICopy.plan(source: tilted, target: field("1.2.level", "1.2.frame.B"), transform: tilt, offsetMM: [0, 0, 0])
    let lesion = plan.placements.filter { $0.name == "Lesion" }, outline = plan.placements.filter { $0.name == "Outline" }
    expect(outline.map(\.targetImageIndex) == [20] && lesion.map(\.targetImageIndex) == [20] && lesion[0].status == .placed,
           "at \(degrees) degrees the brush goes to the image of its polygon: \(plan.summary)")
    let organ = plan.placements.filter { $0.name == "Organ" }
    expect(organ.count == 1 && (degrees == 0 ? organ[0].status == .placed : organ[0].status == .noSlice && organ[0].reason.hasPrefix("Organ ")),
           "a mask whose corners leave the image by more than its reach is refused by name: \(plan.summary)")
}
// A slab filled into thinner slices stays whole under a tilt, the slice half way to the next image included.
let slabTurn = double3x3(simd_quatd(angle: 0.2 * .pi / 180, axis: SIMD3(1, 0, 0)))
let slabTilt = RegistrationTransform(matrix: double4x4(SIMD4(slabTurn[0], 0), SIMD4(slabTurn[1], 0), SIMD4(slabTurn[2], 0), SIMD4(0, 0, 0, 1)))
let slabSource = series(uid: "1.2.slab", frame: "1.2.frame.A", count: 8, spacing: 2, transform: nil)
for image in slabSource.images {
    let slab = square("Slab \(image.index)", side: 8); slab.brushOriginX = 28; slab.brushOriginY = 28; image.rois = [slab]
}
let slabPlan = GuidedROICopy.plan(source: slabSource, target: finer, transform: slabTilt, offsetMM: [0, 0, 0])
expect(slabPlan.refused.isEmpty && Set(slabPlan.placed.map(\.targetImageIndex)) == Set(0..<15), "no hole in the filled volume: \(slabPlan.summary)")

// 8i. Where the ROIs to copy are, for the error expected of the registration there.
let placesROI = GuidedROICopy.positions(of: source), pathsROI = GuidedROICopy.positions(of: pathSource)
func at(_ places: [SIMD3<Double>], _ x: Double, _ y: Double, _ z: Double) -> Bool { places.contains { simd_distance($0, SIMD3(x, y, z)) < 1e-6 } }
expect(placesROI.count == 5 && at(placesROI, 2.5, 3, 6) && at(placesROI, -20.5, 2, 12) && at(placesROI, -10.5, 9.5, 4),
       "a polygon, a point and a brush, each at its middle: \(placesROI)")
expect(pathsROI.count == 3 && at(pathsROI, -22, -17, 6), "a Length is where its ends are in the patient: \(pathsROI)")

print("PASS: rigid landmark registration recovers a known transform to 1e-9 mm, bounds noisy error, refuses degenerate input, rejects poor fits and lost overlap; companions keep independent transforms and blend; comparisons persist by study UID; guided copy places each ROI on its own physical slice and refuses the rest by name")
'''
with tempfile.TemporaryDirectory(prefix='horos-registration-') as folder:
    tmp = Path(folder); (tmp / 'main.swift').write_text(harness_defaults.DOMAINS + driver)
    subprocess.run(['xcrun', 'swiftc', *isix_modules.module_flags('IsiXROI', tmp / 'modules'),
                    *[str(root / 'Horos/Sources' / name) for name in
                    ('LongitudinalRegistration.swift', 'ROIInterchange.swift', 'ROIIntersliceGeometry.swift')],
                    str(tmp / 'main.swift'), '-o', str(tmp / 'test')], check=True)
    subprocess.run([str(tmp / 'test')], check=True)
