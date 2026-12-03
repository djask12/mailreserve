// AccountsTests.swift — providers, account validation, the config file and app-password helpers.

import Foundation
import Testing
import MailReserveTestSupport
@testable import MailReserveKit

@Suite("Provider")
struct ProviderTests {
    @Test("presets: Gmail, Yahoo's export server, generic IMAP has none")
    func presets() {
        #expect(Provider.gmail.defaultEndpoint == ServerEndpoint(host: "imap.gmail.com", port: 993))
        #expect(Provider.yahoo.defaultEndpoint == ServerEndpoint(host: "export.imap.mail.yahoo.com", port: 993))
        #expect(Provider.imap.defaultEndpoint == nil)
    }

    @Test("Gmail backs up All Mail only; everyone else mirrors folders")
    func strategies() {
        #expect(Provider.gmail.syncStrategy == .allMailOnly)
        #expect(Provider.yahoo.syncStrategy == .folderTree)
        #expect(Provider.imap.syncStrategy == .folderTree)
    }
}

@Suite("AccountConfig")
struct AccountConfigTests {
    @Test("fills the server from the preset and trims the address")
    func preset() throws {
        let account = try AccountConfig(email: "  You@Gmail.com ", provider: .gmail)
        #expect(account.email == "You@Gmail.com")
        #expect(account.id == "you@gmail.com")
        #expect(account.endpoint.host == "imap.gmail.com")
    }

    @Test("generic IMAP needs a server")
    func genericNeedsServer() throws {
        #expect(throws: ConfigError.missingServer("me@example.com")) {
            try AccountConfig(email: "me@example.com", provider: .imap)
        }
        let account = try AccountConfig(email: "me@example.com", provider: .imap, endpoint: ServerEndpoint(host: "mail.example.com", port: 1993))
        #expect(account.endpoint.port == 1993)
    }

    @Test("rejects things that aren't email addresses", arguments: ["", "no-at-sign", "a@b", "@example.com", "a@.com", "a@example.", "a b@example.com"])
    func invalidEmail(_ value: String) {
        #expect(throws: ConfigError.self) { try AccountConfig(email: value, provider: .gmail) }
    }
}

@Suite("AppConfig and ConfigStore")
struct ConfigStoreTests {
    @Test("add rejects duplicates regardless of case; remove needs an existing account")
    func addRemove() throws {
        var config = AppConfig()
        try config.add(AccountConfig(email: "me@gmail.com", provider: .gmail))
        #expect(throws: ConfigError.duplicateAccount("ME@gmail.com")) {
            try config.add(AccountConfig(email: "ME@gmail.com", provider: .gmail))
        }
        #expect(config.account("Me@Gmail.com") != nil)
        #expect(throws: ConfigError.unknownAccount("other@gmail.com")) { try config.remove("other@gmail.com") }
        try config.remove("ME@GMAIL.COM")
        #expect(config.accounts.isEmpty)
    }

    @Test("missing file loads as an empty config; save then load round-trips")
    func roundTrip() throws {
        let directory = try TemporaryDirectory()
        let store = ConfigStore(fileURL: directory.url.appendingPathComponent("nested/config.json"))
        #expect(try store.load() == AppConfig())

        var config = AppConfig(destination: "/Volumes/Mail/MailReserve")
        try config.add(AccountConfig(email: "me@yahoo.com", provider: .yahoo, excludedFolders: ["Bulk"]))
        try store.save(config)
        #expect(try store.load() == config)
    }

    @Test("refuses a config written by a newer version")
    func newerVersion() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appendingPathComponent("config.json")
        try Data(#"{"version": 99, "accounts": []}"#.utf8).write(to: url)
        #expect(throws: ConfigError.unsupportedVersion(99)) { try ConfigStore(fileURL: url).load() }
    }

    @Test("the config never contains a password field")
    func noPasswords() throws {
        var config = AppConfig()
        try config.add(AccountConfig(email: "me@gmail.com", provider: .gmail))
        let json = String(decoding: try JSONEncoder().encode(config), as: UTF8.self)
        #expect(!json.lowercased().contains("password"))
    }
}

@Suite("Credentials")
struct CredentialTests {
    @Test("in-memory store: set, read case-insensitively, replace, remove")
    func inMemory() throws {
        let store = InMemoryCredentialStore()
        #expect(try store.password(for: "me@gmail.com") == nil)
        try store.setPassword("abcdefghijklmnop", for: "Me@Gmail.com")
        #expect(try store.password(for: "me@gmail.com") == "abcdefghijklmnop")
        try store.setPassword("ponmlkjihgfedcba", for: "me@gmail.com")
        #expect(try store.password(for: "ME@GMAIL.COM") == "ponmlkjihgfedcba")
        try store.removePassword(for: "me@gmail.com")
        #expect(try store.password(for: "me@gmail.com") == nil)
    }

    @Test("normalize drops Google's grouping spaces and stray whitespace")
    func normalize() {
        #expect(AppPassword.normalize("abcd efgh ijkl mnop") == "abcdefghijklmnop")
        #expect(AppPassword.normalize(" abcd\tefgh\nijkl mnop \u{00A0}") == "abcdefghijklmnop")
    }

    @Test("Gmail/Yahoo app passwords are 16 lowercase letters; generic IMAP accepts any non-empty")
    func shape() {
        #expect(AppPassword.looksValid("abcdefghijklmnop", for: .gmail))
        #expect(AppPassword.looksValid("abcdefghijklmnop", for: .yahoo))
        #expect(!AppPassword.looksValid("MyNormalPassword1!", for: .gmail))
        #expect(!AppPassword.looksValid("abcdefghijklmnop\u{200B}", for: .yahoo))
        #expect(!AppPassword.looksValid(String(repeating: "a", count: 64), for: .gmail))
        #expect(AppPassword.looksValid("Any thing 1!", for: .imap))
        #expect(!AppPassword.looksValid("", for: .imap))
    }
}

#if canImport(Security)
@Suite("Keychain (macOS)", .serialized)
struct KeychainTests {
    @Test("set, read, replace and remove a password in a throwaway Keychain service")
    func roundTrip() throws {
        let store = KeychainCredentialStore(service: "com.mailreserve.tests.\(UUID().uuidString)")
        defer { try? store.removePassword(for: "me@gmail.com") }
        #expect(try store.password(for: "me@gmail.com") == nil)
        try store.setPassword("abcdefghijklmnop", for: "Me@Gmail.com")
        #expect(try store.password(for: "me@gmail.com") == "abcdefghijklmnop")
        try store.setPassword("ponmlkjihgfedcba", for: "me@gmail.com")
        #expect(try store.password(for: "me@gmail.com") == "ponmlkjihgfedcba")
        try store.removePassword(for: "me@gmail.com")
        #expect(try store.password(for: "me@gmail.com") == nil)
        try store.removePassword(for: "me@gmail.com")  // removing twice is fine
    }

    @Test("the no-dialog store reads a password this program saved, and explains a refusal")
    func nonInteractive() throws {
        let service = "com.mailreserve.tests.\(UUID().uuidString)"
        let store = KeychainCredentialStore(service: service)
        defer { try? store.removePassword(for: "me@gmail.com") }
        try store.setPassword("abcdefghijklmnop", for: "me@gmail.com")
        let quiet = KeychainCredentialStore(service: service, allowUserInteraction: false)
        #expect(!quiet.allowUserInteraction)
        #expect(try quiet.password(for: "me@gmail.com") == "abcdefghijklmnop")
        #expect(try quiet.password(for: "other@gmail.com") == nil)
        #expect(KeychainError(status: errSecInteractionNotAllowed).description.contains("Open MailReserve, click Run now"))
        #expect(KeychainError(status: errSecItemNotFound).description.hasPrefix("Keychain error -25300"))
    }
}
#endif
