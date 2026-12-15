// Copyright (c) 2026 Thales Matheus M Santos. LGPL-3.0-only.
import Foundation
import Security

/// The credential never enters preferences, a report, or the plugin's logs.
enum APIKeyStore {
    private static let service = "org.isix.AIReport"
    private static let account = "openai-api-key"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func read() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw failure(status, operation: "ler") }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw AIReportError("A chave salva no Acesso às Chaves do macOS está em um formato inválido. Apague-a e salve novamente.")
        }
        return key
    }

    static func save(_ key: String) throws {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 512,
              value.unicodeScalars.allSatisfy({ $0.value >= 33 && $0.value <= 126 }),
              let data = value.data(using: .utf8) else {
            throw AIReportError("Informe uma chave da API válida, sem espaços ou quebras de linha.")
        }
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "IsiX AI Report — OpenAI"
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw failure(status, operation: "salvar") }
    }

    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw failure(status, operation: "apagar")
        }
    }

    private static func failure(_ status: OSStatus, operation: String) -> AIReportError {
        let detail = SecCopyErrorMessageString(status, nil) as String? ?? "Erro \(status)."
        return AIReportError("Não foi possível \(operation) a chave no Acesso às Chaves do macOS. \(detail)")
    }
}
