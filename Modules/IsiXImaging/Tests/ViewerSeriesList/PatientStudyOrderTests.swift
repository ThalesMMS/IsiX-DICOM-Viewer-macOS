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
@testable import IsiXImaging

@Suite struct PatientStudyOrderTests {
    typealias Study = PatientStudyOrder.Study
    typealias Patient = PatientStudyOrder.Patient

    private func day(_ text: String) -> Date {
        let parts = text.split(separator: "-").map { Int($0)! }
        var components = DateComponents()
        (components.year, components.month, components.day, components.hour) = (parts[0], parts[1], parts[2], 10)
        return Calendar(identifier: .gregorian).date(from: components)!
    }

    // MARK: The patient

    @Test func aPatientIsFoundByItsIdentifierUnlessItHasNone() {
        #expect(Patient(identifier: "P1", name: "ROSSI^MARIO") == .identifier("P1"))
        // As a study has it: neither trimmed nor folded, the database compares.
        #expect(Patient(identifier: " p1 ", name: nil) == .identifier(" p1 "))
        #expect(Patient(identifier: "", name: "ROSSI^MARIO") == .name("ROSSI^MARIO"))
        #expect(Patient(identifier: "0", name: "ROSSI^MARIO") == .name("ROSSI^MARIO"))
        #expect(Patient(identifier: nil, name: "ROSSI^MARIO") == .name("ROSSI^MARIO"))
        #expect(Patient(identifier: nil, name: nil) == .name(nil))
        // A name is not an identifier, whatever it says.
        #expect(Patient(identifier: "P1", name: nil) != Patient(identifier: nil, name: "P1"))
    }

    @Test func theStudiesOfAPatientAreFoundByTheWholeIdentifier() {
        let studies: [[String: Any]] = [["patientUID": "P1", "name": "ROSSI^MARIO"], ["patientUID": "P10", "name": "BIANCHI^ANNA"],
                                        ["patientUID": "p1", "name": "ROSSI^MARIO"], ["patientUID": "P1 ", "name": "X"],
                                        ["name": "ROSSI^MARIO"], [:]]
        func found(_ patient: Patient) -> [Int] {
            studies.indices.filter { patient.studiesPredicate.evaluate(with: studies[$0]) }
        }
        // Not the studies of an identifier that begins with this one; case apart, the same patient.
        #expect(found(.identifier("P1")) == [0, 2])
        #expect(found(.identifier("P10")) == [1])
        #expect(found(.identifier("É1")) == [] && Patient.identifier("É1").studiesPredicate.evaluate(with: ["patientUID": "e1"]))
        // By the name as it is written, and no name finds the studies without one.
        #expect(found(.name("ROSSI^MARIO")) == [0, 2, 4])
        #expect(found(.name("rossi^mario")) == [])
        #expect(found(.name(nil)) == [5])
    }

    /// The identifiers without a date of birth end in a hyphen, so that of the
    /// ID "12345" begins that of the ID "12345-1".
    @Test func anIdentifierThatBeginsAnotherOneFindsItsOwnStudies() {
        for name in ["", "SILVA ANA", "SÃO JOSÉ"] {
            let mother = "\(name)-12345-", child = "\(name)-12345-1-"
            let studies = [mother, child, mother.lowercased(), "\(name)-12345-01-"].map { ["patientUID": $0, "name": name] }
            func found(_ identifier: String) -> [Int] {
                let patient = Patient(identifier: identifier, name: name)
                return studies.indices.filter { patient.studiesPredicate.evaluate(with: studies[$0]) }
            }
            #expect(found(mother) == [0, 2])
            #expect(found(mother.folding(options: .diacriticInsensitive, locale: nil)) == [0, 2])
            #expect(found(child) == [1])
        }
    }

    // MARK: The order

    @Test func theStudiesGoFromTheNewestToTheOldest() {
        let studies = [Study(uid: "1.2", date: day("2025-03-01")), Study(uid: "1.3", date: day("2026-10-19")),
                       Study(uid: "1.1", date: day("2024-01-01"))]
        #expect(PatientStudyOrder.newestFirst(studies) == ["1.3", "1.2", "1.1"])
        #expect(PatientStudyOrder.newestFirst([]) == [])
    }

    @Test func aStudyWithoutADateIsLastAndOneWithoutAUIDKeepsItsPlace() {
        let studies = [Study(uid: "1.0", date: nil), Study(uid: nil, date: day("2025-03-01")), Study(uid: "1.3", date: day("2026-10-19"))]
        #expect(PatientStudyOrder.newestFirst(studies) == ["1.3", nil, "1.0"])
    }

    // MARK: The marks of the windows

    private typealias Window = PatientStudyOrder.Window
    private typealias Mark = StudyColour.Mark

    /// Two patients with two studies each, newest first.
    private func studies(of patient: Patient) -> [String?] {
        switch patient {
        case .identifier("A"): return ["A.2", "A.1"]
        case .identifier("B"): return ["B.2", "B.1"]
        case .identifier("ONE"): return ["ONE.1"]
        default: return []
        }
    }

    @Test func eachWindowIsRankedAmongTheStudiesOfItsOwnPatient() {
        let windows = [Window(study: "A.2", patient: .identifier("A"), showsSeries: true),
                       Window(study: "B.2", patient: .identifier("B"), showsSeries: true),
                       Window(study: "A.1", patient: .identifier("A"), showsSeries: true),
                       Window(study: "B.1", patient: .identifier("B"), showsSeries: true)]
        let marks = PatientStudyOrder.marks(of: windows, colourCount: 12, order: studies)
        #expect(marks == [Mark(colourIndex: 0, dateIndex: 0), Mark(colourIndex: 0, dateIndex: 0),
                          Mark(colourIndex: 1, dateIndex: 1), Mark(colourIndex: 1, dateIndex: 1)])
        // In whatever order the windows come, each keeps its mark: no window decides for the others.
        let reversed = PatientStudyOrder.marks(of: windows.reversed(), colourCount: 12, order: studies)
        #expect(reversed == marks.reversed())
        // Each patient is asked about once.
        var asked: [Patient] = []
        _ = PatientStudyOrder.marks(of: windows, colourCount: 12) { asked.append($0); return studies(of: $0) }
        #expect(asked == [.identifier("A"), .identifier("B")])
    }

    @Test func oneStudyOrNoSeriesGivesNoMarkToThatPatientAlone() {
        let windows = [Window(study: "ONE.1", patient: .identifier("ONE"), showsSeries: true),
                       Window(study: "A.1", patient: .identifier("A"), showsSeries: true),
                       Window(study: nil, patient: nil, showsSeries: false),
                       Window(study: "B.1", patient: .identifier("B"), showsSeries: false),
                       Window(study: "A.2", patient: .identifier("A"), showsSeries: false),
                       Window(study: "9.9", patient: .identifier("A"), showsSeries: true)]
        let marks = PatientStudyOrder.marks(of: windows, colourCount: 12, order: studies)
        // One study of its patient, no study, and a patient none of whose windows shows a series: no mark.
        #expect(marks[0] == nil && marks[2] == nil && marks[3] == nil)
        // The other patient's windows are marked all the same: the one without
        // a series has its number and no colour, the study that is not among
        // the patient's has neither.
        #expect(marks[1] == Mark(colourIndex: 1, dateIndex: 1))
        #expect(marks[4] == Mark(colourIndex: nil, dateIndex: 0))
        #expect(marks[5] == Mark(colourIndex: nil, dateIndex: nil))
        // A study past the last colour takes the last.
        #expect(PatientStudyOrder.marks(of: [windows[1]], colourCount: 1, order: studies) == [Mark(colourIndex: 0, dateIndex: 1)])
        #expect(PatientStudyOrder.marks(of: [], colourCount: 12, order: studies).isEmpty)
    }

    @Test func oneCombinedPatientIsMarkedAsBefore() {
        // The windows of one patient: what the single ranking gave them.
        let order: [String?] = ["1.3", "1.2", "1.1"]
        let shown: [(String?, Bool)] = [("1.1", true), ("1.3", false), (nil, true), ("9.9", true), ("1.2", true)]
        let windows = shown.map { Window(study: $0.0, patient: .identifier("P"), showsSeries: $0.1) }
        let former = StudyColour.marks(viewerStudies: shown.map(\.0), colouredStudies: shown.filter(\.1).map(\.0),
                                       patientStudies: order, colourCount: 12)
        #expect(PatientStudyOrder.marks(of: windows, colourCount: 12) { _ in order } == former?.map { Optional($0) })
    }

    // MARK: What is kept

    @Test func aDatabaseIsReadOncePerPatientUntilItChanges() {
        var kept = PatientStudyOrder.Kept<String>()
        var reads = 0
        func read() -> [Study] {
            reads += 1
            return [Study(uid: "1.2", date: day("2025-03-01")), Study(uid: "1.3", date: day("2026-10-19"))]
        }
        // Every opening, change of series and window that comes forward asks: one read.
        for _ in 0..<12 {
            #expect(kept.order(of: .identifier("P1"), in: "/a", read: read) == ["1.3", "1.2"])
        }
        #expect(reads == 1 && kept.count == 1)
        // Another patient, the same patient of another database and a patient found by name are read apart.
        #expect(kept.order(of: .identifier("P2"), in: "/a", read: { reads += 1; return [Study(uid: "2.1", date: nil)] }) == ["2.1"])
        #expect(kept.order(of: .identifier("P1"), in: "/b", read: { reads += 1; return [] }) == [])
        #expect(kept.order(of: .name("P1"), in: "/a", read: { reads += 1; return [Study(uid: "3.1", date: nil)] }) == ["3.1"])
        #expect(kept.order(of: .identifier("P1"), in: "/a", read: read) == ["1.3", "1.2"])
        #expect(reads == 4 && kept.count == 4)
        // A patient the database has no study of is kept as such, not read at every asking.
        #expect(kept.order(of: .identifier("P1"), in: "/b", read: read) == [])
        #expect(kept.order(of: .name(nil), in: "/a", read: { reads += 1; return [] }) == [])
        #expect(kept.order(of: .name(nil), in: "/a", read: read) == [])
        #expect(reads == 5)
    }

    @Test func aChangedDatabaseIsReadAgain() {
        var kept = PatientStudyOrder.Kept<String>()
        var reads = 0
        let older = Study(uid: "1.2", date: day("2025-03-01"))
        #expect(kept.order(of: .identifier("P1"), in: "/a", read: { reads += 1; return [older] }) == ["1.2"])
        // A newer study arrived: what was kept is forgotten, and the order has it first.
        kept.forgetAll()
        #expect(kept.count == 0)
        let read = { () -> [Study] in reads += 1; return [older, Study(uid: "1.3", date: self.day("2026-10-19"))] }
        #expect(kept.order(of: .identifier("P1"), in: "/a", read: read) == ["1.3", "1.2"])
        #expect(kept.order(of: .identifier("P1"), in: "/a", read: read) == ["1.3", "1.2"])
        #expect(reads == 2)
    }
}
