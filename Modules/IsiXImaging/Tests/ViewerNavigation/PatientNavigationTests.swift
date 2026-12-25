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
import IsiXImaging

@Suite struct PatientNavigationTests {
    private final class Study {
        let patient: String?, day: Double?, images: Int
        init(_ patient: String?, day: Double?, images: Int = 1) {
            (self.patient, self.day, self.images) = (patient, day, images)
        }
    }

    private func destination(in rows: [Study], _ direction: Int, from current: Study?, shown: [Study]? = nil,
                             opening: ((Study) -> Void)? = nil) -> PatientNavigation.Destination {
        func study(_ row: AnyObject) -> Study? { row as? Study }
        return PatientNavigation.destination(in: rows, direction: direction, current: current, shown: shown ?? [current].compactMap { $0 },
                                             patientUID: { study($0)?.patient },
                                             date: { study($0)?.day.map(Date.init(timeIntervalSinceReferenceDate:)) },
                                             opens: { row in
                                                 study(row).map { opening?($0) }
                                                 return (study(row)?.images ?? 0) > 0
                                             })
    }

    // MARK: One exam on screen

    @Test func theNextAndThePreviousPatientAreTheNeighbours() {
        let rows = [Study("A", day: 9), Study("B", day: 8), Study("C", day: 7)]
        #expect(destination(in: rows, 1, from: rows[1]) == .row(2))
        #expect(destination(in: rows, -1, from: rows[1]) == .row(0))
    }

    @Test func theListEndsAtBothSides() {
        let rows = [Study("A", day: 9), Study("B", day: 8)]
        #expect(destination(in: rows, 1, from: rows[1]) == .endOfList)
        #expect(destination(in: rows, -1, from: rows[0]) == .endOfList)
        #expect(destination(in: rows, 0, from: rows[0]) == .endOfList)
    }

    @Test func aPatientOutOfTheListHasNoNeighbour() {
        let rows = [Study("A", day: 9), Study("B", day: 8)]
        #expect(destination(in: rows, 1, from: Study("Z", day: 9)) == .notListed)
        #expect(destination(in: rows, -1, from: nil) == .notListed)
        #expect(destination(in: [], 1, from: rows[0]) == .notListed)
    }

    @Test func studiesWithoutImagesAndOfTheSamePatientAreSteppedOver() {
        let rows = [Study("A", day: 9), Study("a", day: 8), Study("Á", day: 7), Study("B", day: 6, images: 0), Study(nil, day: 5), Study("C", day: 4)]
        var asked: [String?] = []
        #expect(destination(in: rows, 1, from: rows[0], opening: { asked.append($0.patient) }) == .row(5))
        // The images are counted for the studies of other patients only.
        #expect(asked == ["B", "C"])
        #expect(destination(in: rows, -1, from: rows[2]) == .endOfList)
        // Only studies without images ahead.
        #expect(destination(in: Array(rows[0...4]), 1, from: rows[0]) == .endOfList)
    }

    @Test func aStudyWithoutAPatientStandsForItself() {
        for none in [nil, "", "0"] as [String?] {
            let open = Study(none, day: 1), other = Study(none, day: 9)
            let rows = [other, Study("A", day: 5), open, Study("B", day: 0)]
            #expect(destination(in: rows, 1, from: open, shown: [open, other]) == .row(3))
            #expect(destination(in: [other, rows[1]], 1, from: open, shown: [open, other]) == .notListed)
        }
    }

    // MARK: A prior exam beside the one being read

    @Test func anActivePriorExamDoesNotMoveThePlaceInTheList() {
        let today = Study("B", day: 900), prior = Study("b", day: 10)
        let rows = [Study("A", day: 901), today, Study("C", day: 899), Study("D", day: 11), prior, Study("E", day: 9)]
        for active in [today, prior] {
            for shown in [[today, prior], [prior, today]] {
                #expect(destination(in: rows, 1, from: active, shown: shown) == .row(2))
                #expect(destination(in: rows, -1, from: active, shown: shown) == .row(0))
            }
        }
        // By itself on screen, the prior exam is the one being read.
        #expect(destination(in: rows, 1, from: prior) == .row(5))
        // Beside an exam of another patient, too.
        #expect(destination(in: rows, 1, from: prior, shown: [prior, rows[0]]) == .row(5))
    }

    @Test func aPriorExamOutOfAFilteredListGoesByTheExamThatIsListed() {
        let today = Study("B", day: 900), prior = Study("B", day: 10)
        let rows = [Study("A", day: 901), today, Study("C", day: 899)]
        #expect(destination(in: rows, 1, from: prior, shown: [prior, today]) == .row(2))
        // Listed, though no viewer shows it.
        #expect(destination(in: rows, 1, from: prior) == .row(2))
        #expect(destination(in: rows, -1, from: prior) == .row(0))
    }

    @Test func theMostRecentOfTheExamsShownIsThePlace() {
        let newest = Study("B", day: 900), middle = Study("B", day: 500), undated = Study("B", day: nil)
        let rows = [undated, Study("A", day: 1), middle, Study("C", day: 2), newest, Study("D", day: 3)]
        #expect(destination(in: rows, 1, from: undated, shown: [undated, middle]) == .row(3))
        #expect(destination(in: rows, 1, from: undated, shown: [undated, middle, newest]) == .row(5))
        // None of those shown is listed: the most recent of the patient there.
        #expect(destination(in: rows, 1, from: Study("B", day: 5)) == .row(5))
    }
}
