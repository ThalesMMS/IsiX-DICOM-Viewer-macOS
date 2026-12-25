#!/usr/bin/env python3
"""Adding studies to an album through the chat takes none out of it.

The chat reads the studies first, in slices, and the albums at the end. An exam
that entered an album meanwhile was a member the chat did not have in its copy,
and the next studies added to that album took the exam out of it: the chat has no
tool that removes a study, yet it sent the difference as a removal.

An exam arrives in the album while the chat reads a database of made-up studies.
"""
import ai_chat_probe

ai_chat_probe.run(r'''
import Foundation

@main struct Probe {
    @MainActor static func main() async throws {
        let host = Host()
        for uid in ["1", "2", "3"] { host.add(uid) }
        host.members = [("Teaching", ["1"])]
        host.afterStudies = {
            host.add("9")
            host.members[0].uids.append("9")
        }
        let database = try MirrorStudyDatabase(source: host)
        try await database.refresh()
        let toolbox = StudyToolbox(database: database)
        func call(_ tool: String, _ arguments: JSONValue) -> ToolOutcome { toolbox.execute(name: tool, arguments: arguments.serialized()) }

        var outcome = call("add_studies_to_album", ["album": "Teaching", "study_uids": ["1", "2"]])
        check(!outcome.isError && outcome.json["studies_added"]?.intValue == 1, "adding a study: \(outcome.summary)")
        check(host.members[0].uids == ["1", "9", "2"], "the album holds \(host.members[0].uids) after study 2 was added to 1 and 9")
        check(host.changes == ["add 2 to Teaching"], "the changes sent are \(host.changes)")

        // The next message: the exam is in the copy too, and is not sent again.
        try await database.refresh()
        host.changes = []
        outcome = call("add_studies_to_album", ["album": "Teaching", "study_uids": ["9", "3"]])
        check(outcome.json["already_in_album"]?.intValue == 1 && host.changes == ["add 3 to Teaching"], "the changes sent then are \(host.changes)")
        check(host.members[0].uids == ["1", "9", "2", "3"], "the album holds \(host.members[0].uids) then")

        // A study the application lost since the copy was read is still not a removal.
        host.exams.removeAll { $0.study.studyInstanceUID == "9" }
        host.changes = []
        try await database.refresh()
        outcome = call("create_album", ["name": "New", "study_uids": ["1", "3"]])
        check(!outcome.isError && host.changes == ["create New", "add 1,3 to New"], "a new album: \(outcome.summary), \(host.changes)")
        outcome = call("add_studies_to_album", ["album": "New", "study_uids": ["2"]])
        check(host.members[1].uids == ["1", "3", "2"] && host.members[0].uids == ["1", "9", "2", "3"], "the albums hold \(host.members)")
        finish()
    }
}
''')
print('PASS: an exam that enters an album while the chat reads the database stays in it when the chat adds others')
