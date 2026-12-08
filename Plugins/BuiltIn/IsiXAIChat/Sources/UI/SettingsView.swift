import SwiftUI

@MainActor
final class SettingsModel: ObservableObject {
    @Published var baseURL: String
    @Published var model: String
    @Published var apiKey: String
    @Published var useTemperature: Bool
    @Published var temperature: Double
    @Published var disableThinking: Bool
    @Published var timeout: Double
    @Published var contextWindow: Int
    @Published var availableModels: [String] = []
    /// Context lengths the server reported in its model list.
    private var reportedContextWindows: [String: Int] = [:]
    @Published var status: String?
    @Published var statusIsError = false
    @Published var testing = false
    /// The endpoints the user agreed to send data to, from the chat's consent question.
    @Published private(set) var consentedEndpoints = EndpointConsent.endpoints()
    /// Set when the key comes from the environment; the field then stays empty and nothing is saved.
    let apiKeyEnvironmentVariable: String?

    var onClose: (() -> Void)?
    var onSaved: (() -> Void)?

    init() {
        let settings = AIChatSettings.load()
        baseURL = settings.baseURL
        model = settings.model
        apiKeyEnvironmentVariable = settings.apiKeyEnvironmentVariable
        apiKey = settings.apiKeyEnvironmentVariable == nil ? settings.apiKey : ""
        useTemperature = settings.temperature != nil
        temperature = settings.temperature ?? 0.2
        disableThinking = settings.disableThinking
        timeout = settings.timeout
        contextWindow = settings.contextWindow
    }

    var settings: AIChatSettings {
        var key = apiKey
        if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let variable = apiKeyEnvironmentVariable {
            key = ProcessInfo.processInfo.environment[variable] ?? ""
        }
        return AIChatSettings(baseURL: baseURL, model: model, apiKey: key,
                              temperature: useTemperature ? temperature : nil,
                              disableThinking: disableThinking, timeout: timeout, contextWindow: contextWindow,
                              apiKeyEnvironmentVariable: apiKeyEnvironmentVariable)
    }

    func testConnection() {
        testing = true
        status = nil
        let configuration = settings.configuration
        Task {
            defer { testing = false }
            do {
                let models = try await OpenAIClient(configuration: configuration).listModels()
                availableModels = models.map(\.id)
                reportedContextWindows = Dictionary(models.compactMap { info in info.contextWindow.map { (info.id, $0) } },
                                                    uniquingKeysWith: { first, _ in first })
                if model.isEmpty, let first = models.first { model = first.id }
                let known = availableModels.contains(model)
                let connected: String
                switch (models.count == 1, model.isEmpty || known) {
                case (true, true): connected = L10n.string("Connected. 1 model available.")
                case (false, true): connected = L10n.format("Connected. %ld models available.", models.count)
                case (true, false): connected = L10n.format("Connected. 1 model available; “%@” is not among them.", model)
                case (false, false): connected = L10n.format("Connected. %ld models available; “%@” is not among them.", models.count, model)
                }
                let window = adoptReportedContextWindow() ? L10n.format("Context window: %ld tokens.", contextWindow) : nil
                status = [connected, window].compactMap { $0 }.joined(separator: " ")
                statusIsError = !known && !model.isEmpty
            } catch {
                status = error.localizedDescription
                statusIsError = true
            }
        }
    }

    func choose(_ name: String) {
        model = name
        adoptReportedContextWindow()
    }

    /// Uses the context length the server reported for the chosen model, when it reported one.
    @discardableResult
    private func adoptReportedContextWindow() -> Bool {
        guard let window = reportedContextWindows[model] else { return false }
        contextWindow = AIChatSettings.clampedContextWindow(window)
        return true
    }

    /// Takes effect at once, without Save: the chat asks again before its next message.
    func withdrawConsent() {
        EndpointConsent.withdrawAll()
        consentedEndpoints = EndpointConsent.endpoints()
        status = L10n.string("Consent withdrawn. The chat asks again before it sends anything.")
        statusIsError = false
    }

    func save() {
        do {
            _ = try OpenAIClient.endpoint(base: baseURL, path: "/chat/completions")
            try settings.save()
            onSaved?()
            onClose?()
        } catch {
            status = error.localizedDescription
            statusIsError = true
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Form {
                Section {
                    TextField(L10n.string("Endpoint URL"), text: $model.baseURL, prompt: Text(verbatim: "http://localhost:8000/v1"))
                    HStack {
                        TextField(L10n.string("Model"), text: $model.model, prompt: Text(L10n.string("model id")))
                        if !model.availableModels.isEmpty {
                            Menu(L10n.string("Choose")) {
                                ForEach(model.availableModels, id: \.self) { name in
                                    Button(name) { model.choose(name) }
                                }
                            }
                            .fixedSize()
                        }
                    }
                    SecureField(L10n.string("API key"), text: $model.apiKey,
                                prompt: Text(model.apiKeyEnvironmentVariable.map { L10n.format("using $%@ from the environment", $0) }
                                             ?? L10n.string("optional")))
                } header: {
                    Text(L10n.string("OpenAI-compatible endpoint")).font(.headline)
                }

                Section {
                    Toggle(L10n.string("Set temperature"), isOn: $model.useTemperature)
                    if model.useTemperature {
                        HStack {
                            Slider(value: $model.temperature, in: 0...1.5, step: 0.05)
                            Text(model.temperature.formatted(.number.precision(.fractionLength(2)))).monospacedDigit()
                        }
                    }
                    Toggle(L10n.string("Disable model reasoning (enable_thinking = false; Qwen on sglang/vLLM)"), isOn: $model.disableThinking)
                    Stepper(value: $model.timeout, in: AIChatSettings.timeoutRange, step: 30) {
                        Text(L10n.format("Request timeout: %ld s", Int(model.timeout)))
                    }
                    TextField(L10n.string("Context window (tokens)"), value: $model.contextWindow, format: .number)
                        .help(L10n.string("How many tokens the model accepts per request. Older turns are dropped to stay within it. Test Connection fills it in when the server reports it."))
                }
            }
            .formStyle(.grouped)

            Label {
                Text(L10n.string("Your messages, and the patient names, IDs and other columns of the local database the assistant finds, are sent to this endpoint. The chat asks before it first sends anything to an endpoint. Only https:// is accepted, or http:// for a server on this Mac (localhost). Use a server you run or trust. The API key is kept in the keychain."))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "lock.shield")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20)

            HStack(alignment: .firstTextBaseline) {
                Text(model.consentedEndpoints.isEmpty
                     ? L10n.string("No endpoint has your consent yet.")
                     : L10n.format("You agreed to send data to: %@", model.consentedEndpoints.joined(separator: ", ")))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(L10n.string("Withdraw Consent")) { model.withdrawConsent() }
                    .disabled(model.consentedEndpoints.isEmpty)
            }
            .padding(.horizontal, 20)

            if let status = model.status {
                Text(status)
                    .font(.callout)
                    .foregroundStyle(model.statusIsError ? Color.red : Color.green)
                    .textSelection(.enabled)
                    .padding(.horizontal, 20)
            }

            HStack {
                Button(L10n.string("Test Connection")) { model.testConnection() }
                    .disabled(model.testing || model.baseURL.isEmpty)
                if model.testing { ProgressView().controlSize(.small) }
                Spacer()
                Button(L10n.string("Cancel")) { model.onClose?() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.string("Save")) { model.save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.baseURL.isEmpty || model.model.isEmpty)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 540)
    }
}
