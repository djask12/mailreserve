// KeychainCredentialStore.swift — stores app passwords in the macOS Keychain as generic passwords
// (service "com.mailreserve.account", account = lowercased email). macOS only: Linux builds of the
// engine (CI) leave this file out.
//
// macOS asks "MailReserve wants to use your confidential information" the first time a program
// other than the one that saved a password reads it (the app reading a password the CLI saved, or a
// rebuilt copy of either). Unattended scheduled backups must never wait on that dialog in the middle
// of the night, so they use `allowUserInteraction: false`: the read fails at once with a message
// saying how to allow access, instead of hanging.

#if canImport(Security)
import Foundation
import Security

public struct KeychainError: Error, CustomStringConvertible {
    public let status: OSStatus
    public var description: String {
        if status == errSecInteractionNotAllowed {
            return "macOS needs your OK to read the app password. Open MailReserve, click Run now and choose Always Allow."
        }
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
        return "Keychain error \(status): \(message)"
    }
}

public struct KeychainCredentialStore: CredentialStore {
    public static let defaultService = "com.mailreserve.account"
    public let service: String
    /// False: never show a Keychain dialog; fail with errSecInteractionNotAllowed instead.
    public let allowUserInteraction: Bool

    /// `service` is overridable so tests can use a throwaway name.
    public init(service: String = KeychainCredentialStore.defaultService, allowUserInteraction: Bool = true) {
        self.service = service
        self.allowUserInteraction = allowUserInteraction
    }

    private func baseQuery(_ email: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: email.lowercased(),
        ]
    }

    public func password(for email: String) throws -> String? {
        var query = baseQuery(email)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if !allowUserInteraction {
            // Deprecated in macOS 11 in favour of an LAContext with interactionNotAllowed, which is
            // aimed at items protected by Touch ID or a passcode. Whether this flag also suppresses
            // the access dialog for passwords saved by another program is checked by hand (M2 plan,
            // "Risks"); the compiler warning is expected.
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        }
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    public func setPassword(_ password: String, for email: String) throws {
        let data = Data(password.utf8)
        let status = SecItemUpdate(baseQuery(email) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var query = baseQuery(email)
            query[kSecValueData as String] = data
            let addStatus = SecItemAdd(query as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    public func removePassword(for email: String) throws {
        let status = SecItemDelete(baseQuery(email) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}
#endif
