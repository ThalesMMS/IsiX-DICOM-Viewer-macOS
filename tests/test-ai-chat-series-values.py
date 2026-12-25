#!/usr/bin/env python3
"""The chat lists the values of a series field without stopping the application.

The chat works on a copy of the database in memory, without indexes. It looked
for the series 500 studies at a time, and each slice compared every series of the
database with the 500: 7 seconds of the main thread for 5,000 studies, growing
with the square of their number.

5,000 made-up studies with 20,000 series are listed with and without a filter:
the values and their numbers of studies are those counted from the studies
themselves, series without a description included, and the listing takes less
than half a second of processor time.
"""
import ai_chat_probe

ai_chat_probe.run(r'''
import Foundation

@main struct Probe {
    @MainActor static func main() async throws {
        let host = Host()
        let modalities = ["CT", "MR", "US"]
        for index in 0..<5000 {
            let modality = modalities[index % 3]
            host.add("1.\(index)", sex: index % 2 == 0 ? "F" : "M", series: [
                (modality, "AXIAL \(index % 40)"), (modality, "AXIAL \(index % 40)"),
                (index % 5 == 0 ? "SR" : modality, index % 7 == 0 ? nil : " COR \(index % 11) "), (modality, index % 13 == 0 ? "" : "SAG")])
        }
        host.add("2.1", sex: "F")
        let database = try MirrorStudyDatabase(source: host)
        try await database.refresh()
        let toolbox = StudyToolbox(database: database)

        func list(_ filters: [JSONValue]) -> JSONValue {
            toolbox.execute(name: "distinct_values", arguments: JSONValue.object(
                ["field": "series.seriesDescription", "limit": 500, "filters": .array(filters)]).serialized()).json
        }
        /// The studies of each value, counted from what the host gave.
        func expected(_ keep: (MirrorStudy, [MirrorSeries]) -> Bool) -> (studies: Int, values: [String: Int]) {
            let kept = host.exams.filter { keep($0.study, $0.series) }
            var values: [String: Int] = [:]
            for exam in kept {
                for value in Set(exam.series.map { ($0.seriesDescription ?? "").trimmingCharacters(in: .whitespaces) }) {
                    values[value.isEmpty ? "(empty)" : value, default: 0] += 1
                }
            }
            return (kept.count, values)
        }
        func compare(_ what: String, _ filters: [JSONValue], _ keep: (MirrorStudy, [MirrorSeries]) -> Bool) {
            let json = list(filters), wanted = expected(keep)
            var values: [String: Int] = [:]
            for entry in json["values"]?.arrayValue ?? [] { values[entry["value"]?.stringValue ?? "?"] = entry["studies"]?.intValue }
            check(values == wanted.values, "\(what): \(values.count) values, not the \(wanted.values.count) of the studies, or other numbers")
            check(json["studies_scanned"]?.intValue == wanted.studies, "\(what): \(json["studies_scanned"]?.intValue ?? -1) studies read, not \(wanted.studies)")
        }
        compare("every study", []) { _, _ in true }
        compare("one sex", [["field": "patientSex", "op": "equals", "value": "F"]]) { study, _ in study.patientSex == "F" }
        compare("studies with a report", [["field": "series.modality", "op": "equals", "value": "SR"]]) { _, series in series.contains { $0.modality == "SR" } }
        compare("no study", [["field": "patientSex", "op": "equals", "value": "O"]]) { _, _ in false }

        // Processor time of this thread, so that a busy machine does not count.
        let seconds = (0..<3).map { _ in
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            _ = list([])
            return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
        }.min()!
        check(seconds < 0.5, "listing the values of 20,000 series took \(seconds) s")
        finish()
    }
}
''', '-O')
print('PASS: the values of a series field come with their numbers of studies, in time that does not stop the application')
