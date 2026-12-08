import Foundation
import Security

/// The application hosting the plugin, for user-facing text. The `.isixplugin` runs in IsiX DICOM
/// Viewer; the legacy `.osirixplugin` build runs in Horos and in OsiriX.
enum HostApp {
    static let name: String = name(bundleIdentifier: Bundle.main.bundleIdentifier, bundleName: Bundle.main.infoDictionary?["CFBundleName"] as? String)

    static func name(bundleIdentifier: String?, bundleName: String?) -> String {
        let identifier = (bundleIdentifier ?? "").lowercased()
        if identifier.contains("isix") || (bundleName ?? "").lowercased().contains("isix") { return "IsiX" }
        return identifier.contains("osirix") ? "OsiriX" : "Horos"
    }
}

/// The plugin's name in its window titles. The IsiX plugin sets its own when it activates; the
/// legacy build keeps this one.
enum ProductName {
    nonisolated(unsafe) static var current = "AI Chat"
}

/// Endpoint settings. URL and model live in `AIChatSettings.store`, the API key in the
/// login keychain. Environment variables fill in whatever was never set, which is handy for a
/// development launch (`LLM_URL_HTTPS`, `LLM_MODEL`, `LLM_API_KEY`).
struct AIChatSettings: Equatable {
    var baseURL: String
    var model: String
    var apiKey: String
    var temperature: Double?
    var disableThinking: Bool
    var timeout: TimeInterval
    var contextWindow: Int = LLMConfiguration.defaultContextWindow
    /// Environment variable the API key came from, when the keychain holds none. Such a key is
    /// used, but never copied into the keychain: it stops applying when the variable goes away.
    var apiKeyEnvironmentVariable: String? = nil

    private enum Key {
        static let prefix = "IsiXAIChat."
        /// What the keys started with before the plugin was renamed. A value still stored under
        /// it is read while the new key holds none, and removed by the next save.
        static let formerPrefix = "HorosAIChat."
        static let baseURL = prefix + "baseURL"
        static let model = prefix + "model"
        static let temperature = prefix + "temperature"
        static let disableThinking = prefix + "disableThinking"
        static let timeout = prefix + "timeout"
        static let contextWindow = prefix + "contextWindow"
        static let all = [baseURL, model, temperature, disableThinking, timeout, contextWindow]

        static func former(_ key: String) -> String { formerPrefix + key.dropFirst(prefix.count) }
    }

    /// Where URL, model and the other values are kept. The legacy build keeps the host's user
    /// defaults; the IsiX plugin sets a defaults file of its own when it activates, because an IsiX
    /// plugin keeps its settings apart from the application's preferences.
    nonisolated(unsafe) static var store: UserDefaults = .standard

    static let keychainService = "IsiXAIChat LLM API key"
    /// The service the key was kept under before the rename: read while the new one holds no key,
    /// removed when a key is saved or cleared.
    static let formerKeychainService = "HorosAIChat LLM API key"
    static let keychainAccount = "default"
    static let apiKeyEnvironmentVariables = ["LLM_API_KEY", "OPENAI_API_KEY"]

    /// Request timeouts offered in Settings. Stored values outside it are clamped on load and save.
    static let timeoutRange: ClosedRange<TimeInterval> = 30...1_800
    static let defaultTimeout: TimeInterval = 300

    static func clampedTimeout(_ value: TimeInterval) -> TimeInterval {
        min(max(value, timeoutRange.lowerBound), timeoutRange.upperBound)
    }

    static let contextWindowRange: ClosedRange<Int> = 2_048...10_000_000

    static func clampedContextWindow(_ value: Int) -> Int {
        min(max(value, contextWindowRange.lowerBound), contextWindowRange.upperBound)
    }

    var configuration: LLMConfiguration {
        LLMConfiguration(baseURL: baseURL, model: model, apiKey: apiKey, temperature: temperature,
                         disableThinking: disableThinking, timeout: timeout, contextWindow: contextWindow)
    }

    static func load(defaults: UserDefaults = AIChatSettings.store,
                     environment: [String: String] = ProcessInfo.processInfo.environment) -> AIChatSettings {
        func env(_ names: String...) -> String? {
            names.lazy.compactMap { environment[$0] }.first { !$0.isEmpty }
        }
        func stored(_ key: String) -> Any? {
            defaults.object(forKey: key) ?? defaults.object(forKey: Key.former(key))
        }
        let storedKey = Keychain.read(service: keychainService, account: keychainAccount)
            ?? Keychain.read(service: formerKeychainService, account: keychainAccount)
        let keyVariable = storedKey == nil ? apiKeyEnvironmentVariables.first { !(environment[$0] ?? "").isEmpty } : nil
        return AIChatSettings(
            baseURL: stored(Key.baseURL) as? String ?? env("LLM_URL_HTTPS", "LLM_URL", "OPENAI_BASE_URL") ?? "",
            model: stored(Key.model) as? String ?? env("LLM_MODEL", "OPENAI_MODEL") ?? "",
            apiKey: storedKey ?? keyVariable.flatMap { environment[$0] } ?? "",
            temperature: stored(Key.temperature) as? Double,
            disableThinking: stored(Key.disableThinking) as? Bool ?? false,
            timeout: (stored(Key.timeout) as? Double).map(clampedTimeout) ?? defaultTimeout,
            contextWindow: ((stored(Key.contextWindow) as? Int) ?? env("LLM_CONTEXT_WINDOW").flatMap { Int($0) })
                .map(clampedContextWindow) ?? LLMConfiguration.defaultContextWindow,
            apiKeyEnvironmentVariable: keyVariable)
    }

    func save(defaults: UserDefaults = AIChatSettings.store,
              environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        defaults.set(baseURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Key.baseURL)
        defaults.set(model.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Key.model)
        if let temperature { defaults.set(temperature, forKey: Key.temperature) } else { defaults.removeObject(forKey: Key.temperature) }
        defaults.set(disableThinking, forKey: Key.disableThinking)
        defaults.set(Self.clampedTimeout(timeout), forKey: Key.timeout)
        defaults.set(Self.clampedContextWindow(contextWindow), forKey: Key.contextWindow)
        Key.all.forEach { defaults.removeObject(forKey: Key.former($0)) }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if let variable = apiKeyEnvironmentVariable,
           key == environment[variable]?.trimmingCharacters(in: .whitespacesAndNewlines) {
            return // Still the environment's key: leave the keychain alone.
        }
        if key.isEmpty {
            Keychain.delete(service: Self.keychainService, account: Self.keychainAccount)
        } else {
            try Keychain.write(key, service: Self.keychainService, account: Self.keychainAccount)
        }
        Keychain.delete(service: Self.formerKeychainService, account: Self.keychainAccount)
    }
}

enum Keychain {
    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return L10n.format("Keychain: %@", message)
        }
    }

    private static func query(service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func read(service: String, account: String) -> String? {
        var query = query(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String, service: String, account: String) throws {
        let data = Data(value.utf8)
        let base = query(service: service, account: account)
        var status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = service
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    static func delete(service: String, account: String) {
        SecItemDelete(query(service: service, account: account) as CFDictionary)
    }
}

/// The user's consent to send data to an endpoint. The chat asks before its first message to each
/// endpoint, because the messages and the study data the tools read leave the application for that
/// server; the answer is kept in `AIChatSettings.store` and withdrawn from Settings.
enum EndpointConsent {
    static let key = "IsiXAIChat.consentedEndpoints"

    /// The question shown before the first message to an endpoint.
    struct Request: Equatable {
        var endpoint: String
        var title: String
        var message: String
    }

    /// What names an endpoint for consent: scheme, host, port and path of its API, as the requests
    /// use them, so `https://Host:443/v1/` and `https://host/v1/chat/completions` are one endpoint.
    /// Throws what the requests would throw: an invalid URL, or plain HTTP to another computer.
    static func identity(of base: String) throws -> String {
        let url = try OpenAIClient.endpoint(base: base, path: "")
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), let host = components.host?.lowercased() else {
            throw LLMError.invalidURL(base)
        }
        let defaultPort = scheme == "https" ? 443 : 80
        let port = components.port.flatMap { $0 == defaultPort ? nil : ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)\(components.percentEncodedPath)"
    }

    /// The endpoints the user agreed to send data to.
    static func endpoints(defaults: UserDefaults = AIChatSettings.store) -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    static func isGiven(for base: String, defaults: UserDefaults = AIChatSettings.store) -> Bool {
        guard let identity = try? identity(of: base) else { return false }
        return endpoints(defaults: defaults).contains(identity)
    }

    static func give(for base: String, defaults: UserDefaults = AIChatSettings.store) throws {
        let identity = try identity(of: base)
        var list = endpoints(defaults: defaults)
        if !list.contains(identity) { list.append(identity) }
        defaults.set(list, forKey: key)
    }

    /// Forgets every endpoint: the chat asks again before its next message.
    static func withdrawAll(defaults: UserDefaults = AIChatSettings.store) {
        defaults.removeObject(forKey: key)
    }

    static func request(for base: String) throws -> Request {
        let identity = try identity(of: base)
        let url = try OpenAIClient.endpoint(base: base, path: "")
        let host = (url.host ?? identity).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let destination = OpenAIClient.isLoopback(host: host)
            ? L10n.string("That server runs on this Mac: the data leave this Mac only if the server passes them on.")
            : L10n.format("The data leave this Mac and go to %@ over an encrypted (HTTPS) connection.", host)
        let message = [
            L10n.format("%@ sends what you type to the assistant at %@.", ProductName.current, identity) + " " + destination,
            L10n.format("To answer, the assistant searches your local %@ database and sends what it finds to the same server: patient name, patient ID, birth date and sex; study date, modality, description, accession number, institution, referring physician, comment, number of images and Study Instance UID; the values of the database fields it counts or lists, such as series descriptions; and album names.", HostApp.name),
            L10n.format("Whoever runs that server receives these data. Use only a server you run or trust, and follow your institution's rules for patient data. You are asked once for each endpoint; you can withdraw your consent in %@ Settings.", ProductName.current),
        ].joined(separator: "\n\n")
        return Request(endpoint: identity, title: L10n.format("Send your messages and study data to %@?", host), message: message)
    }

    static var declined: String {
        L10n.string("Nothing was sent. The chat asks again before your next message; Settings can change the endpoint.")
    }
}
