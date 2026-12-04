// AccountEditorModel.swift — the "Add Account" sheet (and "Change Password"): what's typed, the
// connection test, and saving. The checks and saving are AccountSetup's, the same as
// `mailreserve account add`, so the app and the CLI accept exactly the same accounts.
//
// An account is only saved after a successful connection test with exactly what is shown in the
// form: editing anything after a test means testing again.

import Foundation
import MailReserveKit
import Observation

@MainActor
@Observable
final class AccountEditorModel: Identifiable {
    enum Mode: Equatable {
        case add
        /// A new app password for an account that's already set up.
        case changePassword(AccountConfig)
    }

    enum TestState: Equatable {
        case notTested
        case testing
        case succeeded(folderCount: Int)
        case failed(String)
    }

    let mode: Mode
    var email: String
    /// What the user picked in the Provider menu; nil means "work it out from the address".
    var chosenProvider: Provider?
    var host = ""
    var port = "993"
    var password = ""
    private(set) var testState = TestState.notTested
    /// Why saving failed, if it did.
    private(set) var saveError: String?

    /// The form as it was when the connection test succeeded.
    private var testedForm: Form?
    private let environment: AppEnvironment

    init(mode: Mode, environment: AppEnvironment) {
        self.mode = mode
        self.environment = environment
        if case .changePassword(let account) = mode {
            email = account.email
            chosenProvider = account.provider
            host = account.endpoint.host
            port = String(account.endpoint.port)
        } else {
            email = ""
        }
    }

    // MARK: The form

    var provider: Provider {
        chosenProvider ?? Self.suggestedProvider(for: email) ?? .gmail
    }

    /// Gmail and Yahoo from the address; any other domain is "Other (IMAP)". Nil while there's no domain yet.
    static func suggestedProvider(for email: String) -> Provider? {
        guard let at = email.lastIndex(of: "@") else { return nil }
        let domain = email[email.index(after: at)...].trimmingCharacters(in: .whitespaces).lowercased()
        guard domain.contains(".") else { return nil }
        if ["gmail.com", "googlemail.com"].contains(domain) { return .gmail }
        if domain.hasPrefix("yahoo.") || ["ymail.com", "rocketmail.com"].contains(domain) { return .yahoo }
        return .imap
    }

    var title: String {
        switch mode {
        case .add: return "Add Account"
        case .changePassword(let account): return "New App Password for \(account.email)"
        }
    }

    /// Whether the account can be saved now: the current form passed the connection test.
    var canSave: Bool {
        testState != .testing && testedForm != nil && testedForm == currentForm
    }

    /// The result of the last test, or nil if the form changed since.
    var testResult: String? {
        switch testState {
        case .notTested: return nil
        case .testing: return "Connecting..."
        case .succeeded(let count): return testedForm == currentForm ? "Connected: \(count) folders." : nil
        case .failed(let message): return message
        }
    }

    var testSucceeded: Bool {
        if case .succeeded = testState { return testedForm == currentForm }
        return false
    }

    // MARK: Actions

    /// Logs in with what's in the form and lists the folders. Nothing is saved.
    func testConnection() async {
        saveError = nil
        let form = currentForm
        let account: AccountConfig
        let password: String
        do {
            (account, password) = try prepare(form)
        } catch {
            testState = .failed(String(describing: error))
            return
        }
        testState = .testing
        do {
            let folders = try await environment.accountSetup.testConnection(account, password: password)
            testState = .succeeded(folderCount: folders.count)
            testedForm = form
        } catch {
            testState = .failed(String(describing: error))
            testedForm = nil
        }
    }

    /// Saves the tested account (or the new password). Returns false, with `saveError` set, if it can't.
    func save() -> Bool {
        saveError = nil
        guard canSave, let form = testedForm else {
            saveError = "Test the connection first."
            return false
        }
        do {
            let (account, password) = try prepare(form)
            switch mode {
            case .add:
                try environment.accountSetup.save(account, password: password)
            case .changePassword:
                try environment.accountSetup.changePassword(password, for: account.email)
            }
            return true
        } catch {
            saveError = String(describing: error)
            return false
        }
    }

    // MARK: Checking the form

    /// Everything that affects the connection test, so a test only counts for the form it ran on.
    private struct Form: Equatable {
        var provider: Provider
        var email: String
        var host: String
        var port: String
        var password: String
    }

    private var currentForm: Form {
        Form(
            provider: provider, email: email.trimmingCharacters(in: .whitespaces),
            host: host.trimmingCharacters(in: .whitespaces), port: port.trimmingCharacters(in: .whitespaces),
            password: AppPassword.normalize(password)
        )
    }

    private func prepare(_ form: Form) throws -> (AccountConfig, String) {
        let account: AccountConfig
        switch mode {
        case .add:
            var endpoint: ServerEndpoint?
            if form.provider == .imap {
                guard !form.host.isEmpty else { throw EditorError("Enter the IMAP server, for example imap.example.com.") }
                guard let port = Int(form.port), (1...65_535).contains(port) else {
                    throw EditorError("Enter the IMAP server's port (usually 993).")
                }
                endpoint = ServerEndpoint(host: form.host, port: port)
            }
            account = try environment.accountSetup.newAccount(provider: form.provider, email: form.email, endpoint: endpoint)
        case .changePassword(let existing):
            account = existing
        }
        let password = try AccountSetup.appPassword(form.password, for: account.provider)
        return (account, password)
    }
}

/// A problem with what was typed, explained in a sentence.
struct EditorError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
