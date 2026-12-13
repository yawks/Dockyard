import Foundation
import Security

/// Stores API tokens in the login keychain rather than the plain-text config file.
/// In Sandbox mode they go to a private (0600) file in the sandbox folder instead,
/// so deleting that folder removes every trace.
enum Keychain {
    private static let service = "Dockyard"

    enum Account: String {
        case github, ticktick, tickTickSecret, opentodo, jira, youtrack
    }

    static func get(_ account: Account) -> String? {
        if Sandbox.isOn { return SandboxSecrets.load()[account.rawValue] }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        let s = String(data: data, encoding: .utf8)
        return (s?.isEmpty ?? true) ? nil : s
    }

    static func set(_ value: String?, for account: Account) {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        if Sandbox.isOn {
            var all = SandboxSecrets.load()
            all[account.rawValue] = (trimmed?.isEmpty ?? true) ? nil : trimmed
            SandboxSecrets.save(all)
            return
        }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
        ]
        SecItemDelete(base as CFDictionary)
        guard let trimmed, !trimmed.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

private enum SandboxSecrets {
    static var url: URL { Sandbox.dataDirectory.appendingPathComponent("secrets.json") }

    static func load() -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return dict
    }

    static func save(_ dict: [String: String]) {
        guard let data = try? JSONEncoder().encode(dict) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
