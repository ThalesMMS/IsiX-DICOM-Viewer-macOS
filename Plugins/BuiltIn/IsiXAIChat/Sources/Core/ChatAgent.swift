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

enum AgentEvent {
    case assistant(String)
    case toolStarted(id: String, name: String, arguments: String)
    case toolFinished(id: String, name: String, outcome: ToolOutcome)
}

/// The conversation with the model and the loop that runs the tools it asks for.
@MainActor
final class ChatAgent {
    let toolbox: StudyToolbox
    var configuration: LLMConfiguration
    var maxSteps = 12
    var onEvent: ((AgentEvent) -> Void)?
    /// Supplies the client, so tests can swap the transport.
    var makeClient: (LLMConfiguration) -> OpenAIClient = { OpenAIClient(configuration: $0) }

    private(set) var messages: [ChatMessage] = []
    private static let maxToolResultCharacters = 60_000
    /// Conservative: JSON, UIDs and Portuguese text take more tokens per character than English prose.
    static let charactersPerToken = 3
    private static let omittedResult = #"{"omitted":"older tool result removed to fit the context window; call the tool again if you need it"}"#

    init(toolbox: StudyToolbox, configuration: LLMConfiguration) {
        self.toolbox = toolbox
        self.configuration = configuration
        reset()
    }

    func reset() {
        messages = [.system(systemPrompt())]
    }

    /// Replaces everything after the system prompt.
    func replaceHistory(_ turns: [ChatMessage]) {
        messages = [.system(systemPrompt())] + turns.filter { $0.role != .system }
    }

    // MARK: Conversation

    func send(_ text: String) async throws {
        // The date in the prompt must be today's even in a long-lived window.
        messages[0] = .system(systemPrompt())
        messages.append(.user(text))
        let client = makeClient(configuration)
        let tools = toolbox.toolDefinitions
        let budget = historyBudget(tools: tools)
        let resultLimit = max(2_000, min(Self.maxToolResultCharacters, budget / 3))

        do {
            for _ in 0..<maxSteps {
                try Task.checkCancellation()
                makeRoom(target: budget)
                let reply: ChatMessage
                do {
                    reply = try await client.complete(messages: messages, tools: tools)
                } catch {
                    // The estimate of the context was too generous: make room once and try again.
                    guard Self.isContextOverflow(error), makeRoom(target: historySize() * 6 / 10) else { throw error }
                    reply = try await client.complete(messages: messages, tools: tools)
                }
                try Task.checkCancellation()
                messages.append(reply)
                if let content = reply.content, !content.isEmpty { onEvent?(.assistant(content)) }
                if reply.toolCalls.isEmpty { return }

                for call in reply.toolCalls {
                    onEvent?(.toolStarted(id: call.id, name: call.name, arguments: call.arguments))
                    let outcome = toolbox.execute(name: call.name, arguments: call.arguments)
                    messages.append(.tool(id: call.id, content: Self.fitted(outcome.json, limit: resultLimit)))
                    onEvent?(.toolFinished(id: call.id, name: call.name, outcome: outcome))
                }
            }
            // The history keeps it in English, like everything the model reads; the user reads it translated.
            let notice = "Stopped after %ld tool rounds without a final answer."
            messages.append(ChatMessage(role: .assistant, content: L10n.english(notice, maxSteps)))
            onEvent?(.assistant(L10n.format(notice, maxSteps)))
        } catch {
            repairAfterInterruption()
            throw error
        }
    }

    /// A question that got no answer leaves the conversation: the window keeps it for trying again,
    /// and two user messages in a row are refused by the models that want the roles to alternate.
    ///
    /// A request that failed half-way can leave tool calls without results, which every server
    /// rejects on the next turn. Answer them and close the turn so the conversation can go on.
    private func repairAfterInterruption() {
        if messages.last?.role == .user {
            messages.removeLast()
            return
        }
        guard let index = messages.lastIndex(where: { $0.role == .assistant && !$0.toolCalls.isEmpty }) else { return }
        let answered = Set(messages[(index + 1)...].compactMap(\.toolCallID))
        for call in messages[index].toolCalls where !answered.contains(call.id) {
            messages.append(.tool(id: call.id, content: #"{"error":"interrupted before running"}"#))
        }
        if messages.last?.role == .tool {
            messages.append(ChatMessage(role: .assistant, content: "(interrupted)"))
        }
    }

    /// A tool result as JSON of at most `limit` characters. Cutting the text would hand the model
    /// broken JSON, maybe without `total_matches` or `result_id`; instead the longest list keeps
    /// the entries that fit and the result says it was truncated.
    static func fitted(_ json: JSONValue, limit: Int) -> String {
        let full = json.serialized()
        guard full.count > limit, var object = json.objectValue else {
            return full.count <= limit ? full : tooLarge()
        }
        let lists = object.compactMap { key, value in value.arrayValue.map { (key: key, items: $0) } }
        if let longest = lists.max(by: { $0.items.count < $1.items.count }), !longest.items.isEmpty {
            var keep = longest.items.count
            var text = full
            while keep > 0 {
                // Shrink in proportion to the overshoot, by at least one entry.
                keep = max(0, min(keep - 1, Int(Double(keep) * Double(limit) / Double(text.count) * 0.95)))
                object[longest.key] = .array(Array(longest.items.prefix(keep)))
                object["truncated"] = true
                if object["returned"] != nil { object["returned"] = .number(Double(keep)) }
                let covers = object["result_id"] != nil ? "; result_id still covers every match" : ""
                object["note"] = .string("Only \(keep) of the \(longest.items.count) entries in `\(longest.key)` fit in this reply\(covers). Ask for fewer (a smaller limit) or page with offset.")
                text = JSONValue.object(object).serialized()
                if text.count <= limit { return text }
            }
        }
        // Nothing left to cut: keep the plain fields (counts, ids) if they fit on their own.
        var plain = object.filter { $0.value.arrayValue == nil && $0.value.objectValue == nil }
        plain["truncated"] = true
        plain["note"] = "The result was too large to send. Ask for less, e.g. a smaller limit."
        let text = JSONValue.object(plain).serialized()
        return text.count <= limit ? text : tooLarge()
    }

    private static func tooLarge() -> String {
        JSONValue.object(["error": "The result was too large to send.", "hint": "Ask for less, e.g. a smaller limit."]).serialized()
    }

    // MARK: Context window

    /// Characters the conversation may use after the system prompt and the tool definitions,
    /// leaving room for the answer.
    private func historyBudget(tools: [JSONValue]) -> Int {
        let window = configuration.contextWindow
        let reply = min(4_096, window / 4)
        let fixed = (messages.first?.content?.count ?? 0) + JSONValue.array(tools).serialized().count
        return max(4_000, (window - reply) * Self.charactersPerToken - fixed)
    }

    private func historySize() -> Int {
        messages.dropFirst().reduce(0) { $0 + ($1.content?.count ?? 0) + $1.toolCalls.reduce(0) { $0 + $1.arguments.count } }
    }

    /// Brings the conversation after the system prompt down to `target` characters: drops the
    /// oldest turns first, then, inside the current turn, replaces tool results of earlier rounds
    /// and finally shortens the largest result. Returns whether anything changed.
    @discardableResult
    private func makeRoom(target: Int) -> Bool {
        var changed = false
        while historySize() > target {
            let turn = messages.lastIndex { $0.role == .user } ?? 1
            let results = messages.indices.filter { $0 > turn && messages[$0].role == .tool }
            let lastRound = messages.lastIndex { $0.role == .assistant && !$0.toolCalls.isEmpty } ?? turn
            if turn > 1 {
                guard let next = messages.indices.dropFirst(2).first(where: { messages[$0].role == .user }) else { break }
                messages.removeSubrange(1..<next)
            } else if let index = results.first(where: { $0 < lastRound && (messages[$0].content?.count ?? 0) > Self.omittedResult.count }) {
                messages[index].content = Self.omittedResult
            } else if let index = results.max(by: { (messages[$0].content?.count ?? 0) < (messages[$1].content?.count ?? 0) }),
                      let content = messages[index].content, content.count > 1_000, let json = try? JSONValue.parse(content) {
                messages[index].content = Self.fitted(json, limit: content.count / 2)
            } else {
                break
            }
            changed = true
        }
        return changed
    }

    /// Servers word it differently: vLLM, sglang, llama.cpp, OpenAI, Anthropic-style proxies.
    static func isContextOverflow(_ error: Error) -> Bool {
        guard case LLMError.http(let status, let body) = error, [400, 413, 422].contains(status) else { return false }
        let text = body.lowercased()
        return ["context length", "context_length", "context window", "maximum context", "max_model_len",
                "too many tokens", "prompt is too long", "input is too long", "exceeds the available context"]
            .contains { text.contains($0) }
    }

    // MARK: Prompt

    func systemPrompt(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = toolbox.calendar.timeZone
        formatter.dateFormat = "EEEE, yyyy-MM-dd HH:mm"
        let today = formatter.string(from: now)
        let relative = RelativeDate.allCases.map(\.rawValue).joined(separator: ", ")

        return """
        You are the AI assistant inside \(HostApp.name), a DICOM viewer. You help the user find, filter and list \
        studies (exams) in the LOCAL \(HostApp.name) database and organise them into albums.

        Rules:
        - Every fact about studies must come from the tools. Never invent patients, studies, counts or UIDs.
        - Only the local database is searched: you cannot query or retrieve from PACS, and you cannot \
        delete or change studies. Say so if asked.
        - Answer in the user's language, briefly.
        - Now is \(today) (\(toolbox.calendar.timeZone.identifier)). Turn expressions like "last week", \
        "in March" or "yesterday" into dates yourself, or use op=since for rolling periods.
        - In tool arguments write dates as YYYY-MM-DD, YYYY-MM or YYYY. Read dates the user types in the \
        convention of their language (31/01/2026 in Portuguese, 01/31/2026 in US English) and convert them.
        - Patient names are stored as DICOM names (LAST^FIRST^MIDDLE, often upper case) but the tools may show \
        them with spaces and other capitalisation. Search names with op=words and the parts the user gave \
        (case, accents, order and ^ are ignored). Show names with spaces instead of ^.
        - Modality words → DICOM codes: tomografia/TC/CT → CT; ressonância/RM/MRI → MR; raio-X/RX/radiografia → \
        CR and DX (use op=in); ultrassom/ecografia/US → US; mamografia → MG; PET → PT; cintilografia/medicina \
        nuclear → NM; angiografia → XA; fluoroscopia → RF; densitometria → OT/DX.
        - Study descriptions differ between institutions. For a body part or exam type, search studyName with \
        op=contains_any and several short stems, abbreviations and languages (e.g. ["TORAX","THORAX","CHEST"], \
        ["CRANIO","CRANEO","HEAD","BRAIN"]). If unsure how values are written, call distinct_values first.
        - search_studies returns total_matches and a result_id. To make an album from a search, pass that \
        result_id: it covers all matches, not only the rows you saw. Report how many studies went into the album.
        - Before creating or changing an album, make sure the request is clear; if an album name is taken, ask.
        - When listing studies, write a short numbered list: name — date — modality — description, at most 20 \
        lines, and give the total. The chat window shows all matches in a results table, so do not repeat \
        long lists. Do not use markdown tables.

        Fields available for filters, sort_by and distinct_values:
        \(toolbox.catalog.promptDescription)

        Filter operators: equals, not_equals, contains, contains_any (values list), not_contains, begins_with, \
        ends_with, like (* and ? wildcards), words (all words, any order), in / not_in (values list), \
        gt, gte, lt, lte, between (values [from, to], inclusive), since (\(relative)), is_empty, is_not_empty. \
        Text comparisons ignore case and accents. A date given as a day (2026-03-10), month (2026-03) or \
        year (2026) covers that whole period.
        """
    }
}
