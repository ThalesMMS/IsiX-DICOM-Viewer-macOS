import CoreData
import SwiftUI

struct ChatView: View {
    @ObservedObject var model: ChatViewModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                conversation
                    .frame(minWidth: 320, idealWidth: 520, maxWidth: .infinity)
                if model.showResults {
                    ResultsPane(model: model)
                        .frame(minWidth: 300, idealWidth: 520, maxWidth: .infinity)
                }
            }
        }
        .frame(minWidth: model.showResults ? 640 : 380, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(ProductName.current).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button { model.newChat() } label: { Label(L10n.string("New Chat"), systemImage: "square.and.pencil") }
                .help(L10n.string("Start a new conversation"))
            Toggle(isOn: $model.showResults) { Label(L10n.string("Results"), systemImage: "tablecells") }
                .toggleStyle(.button)
                .help(L10n.string("Show or hide the results table"))
            Button { model.openSettings?() } label: { Label(L10n.string("Settings"), systemImage: "gearshape") }
                .help(L10n.string("LLM endpoint settings"))
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var subtitle: String {
        let model = self.model.modelName.isEmpty ? L10n.string("no model configured") : self.model.modelName
        let database = self.model.databaseName.isEmpty ? L10n.string("local database") : self.model.databaseName
        return L10n.format("%@ · %@ · local studies only", model, database)
    }

    // MARK: Conversation

    private var conversation: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if model.items.isEmpty { Suggestions(model: model) }
                        ForEach(model.items) { item in
                            TranscriptRow(item: item, model: model).id(item.id)
                        }
                        if model.isBusy { BusyRow(model: model).id("busy") }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(12)
                }
                .onChange(of: model.items) {
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: model.isBusy) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            Divider()
            InputBar(model: model)
        }
    }
}

// MARK: - Transcript

private struct TranscriptRow: View {
    let item: TranscriptItem
    @ObservedObject var model: ChatViewModel
    @State private var expanded = false

    var body: some View {
        switch item.kind {
        case .user:
            HStack {
                Spacer(minLength: 60)
                Text(item.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
            }
        case .assistant:
            Text(Self.markdown(item.text))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor)))
        case .tool:
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if item.isRunning {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: item.isFailure ? "exclamationmark.triangle" : Self.icon(item.toolName))
                            .foregroundStyle(item.isFailure ? Color.orange : Color.secondary)
                    }
                    Text(item.text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    if let album = item.albumName, model.canSelectInBrowser {
                        Button(L10n.format("Show in %@", HostApp.name)) { model.showAlbum(album) }
                            .buttonStyle(.link).font(.callout)
                    }
                    if item.detail != nil {
                        Button { expanded.toggle() } label: {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        }
                        .buttonStyle(.borderless).foregroundStyle(.tertiary)
                        .help(L10n.string("Show the tool call"))
                    }
                }
                if expanded, let detail = item.detail {
                    Text(verbatim: "\(item.toolName ?? "") \(detail)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        case .error:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "xmark.octagon").foregroundStyle(.red)
                Text(item.text).foregroundStyle(.red).textSelection(.enabled)
                if item.id == model.items.last?.id, !model.isBusy, item.text != ChatViewModel.stoppedText {
                    Button(L10n.string("Retry")) { model.retry() }.buttonStyle(.link)
                }
            }
            .font(.callout)
        }
    }

    static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    static func icon(_ tool: String?) -> String {
        switch tool {
        case "search_studies": return "magnifyingglass"
        case "distinct_values": return "list.number"
        case "list_albums": return "rectangle.stack"
        case "create_album", "add_studies_to_album": return "rectangle.stack.badge.plus"
        case "create_smart_album": return "gearshape.2"
        case "show_in_browser": return "eye"
        case "open_in_viewer": return "photo.on.rectangle"
        default: return "wrench.and.screwdriver"
        }
    }
}

private struct BusyRow: View {
    @ObservedObject var model: ChatViewModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(label(now: context.date)).foregroundStyle(.secondary).font(.callout)
                Button(L10n.string("Stop")) { model.stop() }.buttonStyle(.link).font(.callout)
            }
        }
    }

    private func label(now: Date) -> String {
        guard let since = model.busySince else { return L10n.string("Thinking…") }
        return L10n.format("Thinking… %ld s", Int(now.timeIntervalSince(since)))
    }
}

private struct Suggestions: View {
    @ObservedObject var model: ChatViewModel
    /// Sent as the user's message when clicked, in the user's language like anything typed.
    private let examples = [
        L10n.string("List the CT studies from last week"),
        L10n.string("Which studies does patient Silva have?"),
        L10n.string("How many studies per modality are in the database?"),
        L10n.string("Create an album “Chest CT 2026” with every chest CT from 2026"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.format("Ask about the studies in your local %@ database. The assistant can search any database column, list results and create albums. It never queries PACS.", HostApp.name))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(examples, id: \.self) { example in
                Button { model.submit(example) } label: {
                    Label(example, systemImage: "text.bubble").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .disabled(model.isBusy)
            }
        }
        .padding(.bottom, 6)
    }
}

private struct InputBar: View {
    @ObservedObject var model: ChatViewModel
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(L10n.string("Ask about studies…"), text: $model.input, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .focused($focused)
                .onSubmit { model.send() }
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
            if model.isBusy {
                Button { model.stop() } label: { Image(systemName: "stop.circle.fill").font(.title2) }
                    .buttonStyle(.borderless)
                    .help(L10n.string("Stop"))
            } else {
                Button { model.send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .buttonStyle(.borderless)
                    .disabled(!model.canSend)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help(L10n.string("Send (⌘↩)"))
            }
        }
        .padding(10)
        .onAppear { focused = true }
    }
}

// MARK: - Results

private struct ResultsPane: View {
    @ObservedObject var model: ChatViewModel
    @State private var selection = Set<NSManagedObjectID>()
    @State private var sortOrder = [KeyPathComparator(\StudyRow.sortDate, order: .reverse)]

    private static let dateFormat: Date.FormatStyle = .dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.headline)
                    if !model.resultsTitle.isEmpty {
                        Text(model.resultsTitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            Table(sortedRows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn(L10n.string("Patient"), value: \.displayName) { Text($0.displayName) }
                    .width(min: 120, ideal: 170)
                TableColumn(L10n.string("Patient ID"), value: \.patientID)
                    .width(min: 60, ideal: 90)
                TableColumn(L10n.string("Date"), value: \.sortDate) { row in
                    Text(row.date.map { $0.formatted(Self.dateFormat) } ?? "")
                }
                .width(min: 90, ideal: 125)
                TableColumn(L10n.string("Mod."), value: \.modality)
                    .width(min: 34, ideal: 48)
                TableColumn(L10n.string("Description"), value: \.studyDescription)
                    .width(min: 100, ideal: 200)
                TableColumn(L10n.string("Images"), value: \.numberOfImages) { Text($0.numberOfImages.formatted()) }
                    .width(min: 40, ideal: 55)
            }
            .contextMenu(forSelectionType: NSManagedObjectID.self) { ids in
                if model.canUseBrowser {
                    if model.canSelectInBrowser {
                        Button(L10n.format("Show in %@ Database", HostApp.name)) { model.reveal(ids) }.disabled(ids.isEmpty)
                    }
                    Button(L10n.string("Open in Viewer")) { model.open(ids) }.disabled(ids.isEmpty)
                    Divider()
                }
                Button(L10n.string("Copy Study UID")) { model.copyUIDs(ids) }.disabled(ids.isEmpty)
            } primaryAction: { ids in
                if model.canSelectInBrowser { model.reveal(ids) } else { model.open(ids) }
            }
            .overlay {
                if model.results.isEmpty {
                    Text(L10n.string("Search results appear here.")).foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var title: String {
        if model.results.isEmpty { return L10n.string("Results") }
        let total = model.resultsTotal == 1 ? L10n.string("1 study") : L10n.format("%ld studies", model.resultsTotal)
        guard model.results.count < model.resultsTotal else { return total }
        return L10n.format("%@ (showing %ld)", total, model.results.count)
    }

    private var sortedRows: [StudyRow] { model.results.sorted(using: sortOrder) }
}

extension StudyRow {
    var sortDate: Date { date ?? .distantPast }
}
