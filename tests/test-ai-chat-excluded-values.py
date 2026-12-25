#!/usr/bin/env python3
"""The chat leaves out every exam that has one of the values it was told to exclude.

A CT with a dose report is stored with the modality CT\\SR. A search for exams
whose modality is not in a list compared the list with that text and let the
exam pass, while "not equal" looked at the modality of its series. The names had
the same difference: a patient stored as A^UM was not left out by "A UM".

The search tool of the bundled chat runs over a database of made-up studies.
"""
import ai_chat_probe

ai_chat_probe.run(r'''
import Foundation

@main struct Probe {
    @MainActor static func main() async throws {
        let host = Host()
        host.add("A", name: "A^UM", sex: "F", series: [("CT", "AXIAL"), ("SR", "DOSE")])
        host.add("B", name: "B DOIS", sex: "M", series: [("CT", "Axial")])
        host.add("C", name: "C^TRES", series: [("MR", "SAG T1"), ("MR", nil)])
        host.add("D", name: nil, sex: "F", series: [("US", nil)])
        host.add("E", name: "É^CINCO")
        host.members = [("Teaching", ["A", "C"])]
        let database = try MirrorStudyDatabase(source: host)
        try await database.refresh()
        let toolbox = StudyToolbox(database: database)

        func found(_ field: String, _ op: String, _ values: [String]) -> String {
            let filter: JSONValue = op.hasSuffix("in") ? ["field": .string(field), "op": .string(op), "values": .array(values.map { .string($0) })]
                : ["field": .string(field), "op": .string(op), "value": .string(values[0])]
            let outcome = toolbox.execute(name: "search_studies", arguments: JSONValue.object(["filters": [filter]]).serialized())
            guard let studies = outcome.json["studies"]?.arrayValue else { return outcome.summary }
            return studies.compactMap { $0["uid"]?.stringValue }.sorted().joined()
        }
        func expect(_ field: String, _ op: String, _ values: [String], _ uids: String) {
            let got = found(field, op, values)
            check(got == uids, "\(field) \(op) \(values) finds \(got), not \(uids)")
        }
        expect("modality", "not_in", ["CT"], "CDE")
        expect("modality", "not_in", ["CT", "MR"], "DE")
        expect("modality", "not_in", ["SR"], "BCDE")
        expect("name", "not_in", ["A UM"], "BCDE")
        expect("name", "not_in", ["a um", "e cinco"], "BCD")
        expect("patientSex", "not_in", ["F"], "BCE")
        expect("modality", "in", ["CT", "MR"], "ABC")

        // One value to leave out is the same as "not equal", whatever the field.
        for field in toolbox.catalog.fields where field.kind == .string {
            for value in ["CT", "sr", "A UM", "A^UM", "b dois", "F", "axial", "Teaching", "E", "nowhere"] {
                let one = found(field.name, "not_in", [value]), other = found(field.name, "not_equals", [value])
                check(one == other, "\(field.name) not_in [\(value)] finds \(one), not_equals finds \(other)")
            }
        }
        finish()
    }
}
''')
print('PASS: a list of modalities or of names to exclude leaves out the exams that have one of them, reports and all')
