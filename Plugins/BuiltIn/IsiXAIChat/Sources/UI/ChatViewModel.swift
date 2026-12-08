import CoreData
import Foundation
import SwiftUI

struct TranscriptItem: Identifiable, Equatable {
    enum Kind: Equatable { case user, assistant, tool, error }

    let id = UUID()
    var kind: Kind
    var text: String
    /// Tool name and raw arguments, shown on demand.
    var toolName: String? = nil
    var detail: String? = nil
    var isFailure = false
    var isRunning = false
    var albumName: String? = nil
    var toolCallID: String? = nil
}

/// Connects the chat window to the agent. Knows nothing about the host: the database and the
/// browser actions come from outside, so the same window runs in the preview harness.
@MainActor
final class ChatViewModel: ObservableObject {
    @Published var items: [TranscriptItem] = []
    @Published var input = ""
    @Published private(set) var isBusy = false
    @Published private(set) var busySince: Date?
    @Published private(set) var results: [StudyRow] = []
    @Published private(set) var resultsTitle = ""
    @Published private(set) var resultsTotal = 0
    @Published var showResults = true
    @Published private(set) var databaseName = ""
    @Published private(set) var modelName = ""
    /// Set while the user is asked whether the endpoint may receive data.
    @Published private(set) var awaitingConsent = false

    /// Returns the database to search, fresh each time a message is sent (the active local database can change).
    private let databaseProvider: () throws -> (StudyDatabase, String)
    private let browserProvider: (StudyDatabase) -> BrowserActions?
    var openSettings: (() -> Void)?
    /// Asks the user whether data may go to an endpoint not agreed to before, and calls back with
    /// the answer. Without it nothing is sent to such an endpoint.
    var requestConsent: ((EndpointConsent.Request, @escaping (Bool) -> Void) -> Void)?

    private var agent: ChatAgent?
    private var currentDatabase: StudyDatabase?
    private var browser: BrowserActions?
    private var task: Task<Void, Never>?
    private var lastPrompt: String?
    /// Bumped by New Chat, so a turn still winding down does not write into the new conversation.
    private var conversation = 0

    init(databaseProvider: @escaping () throws -> (StudyDatabase, String),
         browserProvider: @escaping (StudyDatabase) -> BrowserActions? = { _ in nil }) {
        self.databaseProvider = databaseProvider
        self.browserProvider = browserProvider
        modelName = AIChatSettings.load().model
    }

    /// The transcript's line when the user stops a turn.
    static var stoppedText: String { L10n.string("Stopped.") }

    var canSend: Bool {
        !isBusy && !awaitingConsent && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Agent

    private func preparedAgent() throws -> ChatAgent {
        let settings = AIChatSettings.load()
        modelName = settings.model
        guard settings.configuration.isComplete else { throw LLMError.notConfigured }
        let (database, name) = try databaseProvider()
        databaseName = name
        if let agent, currentDatabase === database {
            agent.configuration = settings.configuration
            return agent
        }
        // New or different database: keep the conversation, rebuild the tools.
        let browser = browserProvider(database)
        let toolbox = StudyToolbox(database: database, browser: browser)
        let fresh = ChatAgent(toolbox: toolbox, configuration: settings.configuration)
        if let previous = agent {
            fresh.adoptHistory(from: previous)
        }
        fresh.onEvent = { [weak self] event in self?.handle(event) }
        agent = fresh
        currentDatabase = database
        self.browser = browser
        return fresh
    }

    func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isBusy, !awaitingConsent else { return }
        input = ""
        submit(text)
    }

    func submit(_ text: String) {
        guard !isBusy, !awaitingConsent else { return }
        items.append(TranscriptItem(kind: .user, text: text))
        lastPrompt = text
        let agent: ChatAgent
        let request: EndpointConsent.Request?
        do {
            agent = try preparedAgent()
            // Refuses a plain-HTTP endpoint on another computer before anything is sent.
            let base = agent.configuration.baseURL
            request = EndpointConsent.isGiven(for: base) ? nil : try EndpointConsent.request(for: base)
        } catch {
            items.append(TranscriptItem(kind: .error, text: error.localizedDescription))
            return
        }
        guard let request else {
            run(text, agent: agent)
            return
        }
        guard let requestConsent else {
            items.append(TranscriptItem(kind: .error, text: EndpointConsent.declined))
            return
        }
        awaitingConsent = true
        requestConsent(request) { [weak self] agreed in
            guard let self else { return }
            self.awaitingConsent = false
            do {
                guard agreed else { throw ToolError(EndpointConsent.declined) }
                try EndpointConsent.give(for: request.endpoint)
                self.run(text, agent: agent)
            } catch {
                self.items.append(TranscriptItem(kind: .error, text: error.localizedDescription))
            }
        }
    }

    private func run(_ text: String, agent: ChatAgent) {
        isBusy = true
        busySince = Date()
        let conversation = self.conversation
        let database = currentDatabase
        task = Task { [weak self] in
            var failure: String?
            do {
                // A mirrored database (IsiX) reads what changed since the last message.
                try await database?.refresh()
                try Task.checkCancellation()
                try await agent.send(text)
            } catch is CancellationError {
                failure = Self.stoppedText
            } catch let error as URLError where error.code == .cancelled {
                failure = Self.stoppedText
            } catch {
                failure = Self.describe(error)
            }
            if let failure, self?.conversation == conversation {
                self?.items.append(TranscriptItem(kind: .error, text: failure))
            }
            self?.finishRunningTools()
            self?.isBusy = false
            self?.busySince = nil
            self?.task = nil
        }
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? URLError {
            switch error.code {
            case .timedOut:
                return L10n.format("The LLM endpoint did not answer in time (%@). Increase the timeout in Settings or try again.",
                                   error.localizedDescription)
            case .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet:
                return L10n.format("Cannot reach the LLM endpoint: %@", error.localizedDescription)
            default: break
            }
        }
        return error.localizedDescription
    }

    func retry() {
        guard let lastPrompt else { return }
        submit(lastPrompt)
    }

    func stop() {
        task?.cancel()
    }

    func newChat() {
        stop()
        conversation += 1
        agent?.reset()
        items = []
        results = []
        resultsTitle = ""
        resultsTotal = 0
        lastPrompt = nil
    }

    private func handle(_ event: AgentEvent) {
        switch event {
        case .assistant(let text):
            items.append(TranscriptItem(kind: .assistant, text: text))
        case .toolStarted(let id, let name, let arguments):
            items.append(TranscriptItem(kind: .tool, text: Self.runningText(name), toolName: name,
                                        detail: Self.pretty(arguments), isRunning: true, toolCallID: id))
        case .toolFinished(let id, _, let outcome):
            if let index = items.lastIndex(where: { $0.toolCallID == id }) {
                items[index].text = outcome.summary
                items[index].isFailure = outcome.isError
                items[index].isRunning = false
                items[index].albumName = outcome.albumName
            }
            if let rows = outcome.rows {
                results = rows
                resultsTitle = outcome.resultTitle ?? ""
                resultsTotal = outcome.totalMatches ?? rows.count
            }
        }
    }

    private func finishRunningTools() {
        for index in items.indices where items[index].isRunning {
            items[index].isRunning = false
        }
    }

    private static func runningText(_ tool: String) -> String {
        switch tool {
        case "search_studies": return L10n.string("Searching studies…")
        case "distinct_values": return L10n.string("Listing values…")
        case "list_albums": return L10n.string("Listing albums…")
        case "create_album", "create_smart_album": return L10n.string("Creating album…")
        case "add_studies_to_album": return L10n.string("Adding studies to album…")
        case "show_in_browser": return L10n.format("Showing in %@…", HostApp.name)
        case "open_in_viewer": return L10n.format("Opening in %@…", HostApp.name)
        default: return L10n.format("Running %@…", tool)
        }
    }

    private static func pretty(_ arguments: String) -> String {
        (try? JSONValue.parse(arguments).serialized(pretty: true)) ?? arguments
    }

    // MARK: Browser actions from the window

    var canUseBrowser: Bool { browser != nil }
    var canSelectInBrowser: Bool { browser?.canSelectInBrowser ?? false }

    private func study(_ id: NSManagedObjectID) -> NSManagedObject? {
        guard let database = currentDatabase else { return nil }
        return try? database.context.existingObject(with: id)
    }

    func reveal(_ ids: Set<NSManagedObjectID>) {
        guard let id = ids.first, let study = study(id), let browser else { return }
        if !browser.revealStudy(study) {
            items.append(TranscriptItem(kind: .error, text: L10n.format("%@ could not select that study in the database window.", HostApp.name)))
        }
    }

    func open(_ ids: Set<NSManagedObjectID>) {
        guard let id = ids.first, let study = study(id), let browser else { return }
        if !browser.openStudy(study) {
            items.append(TranscriptItem(kind: .error, text: L10n.format("%@ could not open that study.", HostApp.name)))
        }
    }

    func showAlbum(_ name: String) {
        guard let browser else { return }
        if !browser.showAlbum(named: name) {
            items.append(TranscriptItem(kind: .error, text: L10n.format("%@ could not select the album “%@”.", HostApp.name, name)))
        }
    }

    func copyUIDs(_ ids: Set<NSManagedObjectID>) {
        let uids = results.filter { ids.contains($0.id) }.map(\.studyInstanceUID)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(uids.joined(separator: "\n"), forType: .string)
    }
}

extension ChatAgent {
    /// Carries the conversation over to an agent for another database. Result sets do not
    /// carry over; the model gets an error if it reuses an old result_id and searches again.
    func adoptHistory(from other: ChatAgent) {
        replaceHistory(Array(other.messages.dropFirst()))
    }
}
