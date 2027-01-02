// ImageServer.swift — an https server on this Mac for the remote image tests. It answers everything with a
// tiny picture and a cookie, and writes down what was asked for. Its certificate is made on the spot and
// trusted only by the test that uses it.

import Foundation
import Network
import Security
import WebKit
import XCTest
@testable import MailReserve

final class ImageServer: @unchecked Sendable {
    // @unchecked: `heads` is only touched while holding `lock`.
    private let listener: NWListener
    private let lock = NSLock()
    private var heads: [String] = []

    /// The first line and headers of each request.
    var requests: [String] { lock.withLock { heads } }
    /// "/a.png", ...
    var paths: [String] { requests.compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    private init(identity: SecIdentity) throws {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, try XCTUnwrap(sec_identity_create(identity)))
        let parameters = NWParameters(tls: tls)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    static func start() async throws -> ImageServer {
        let server = try ImageServer(identity: try makeIdentity())
        server.listener.newConnectionHandler = { [weak server] connection in
            connection.start(queue: .global())
            server?.read(connection, Data())
        }
        server.listener.start(queue: .global())
        for _ in 0..<100 where server.port == 0 { try await Task.sleep(for: .milliseconds(50)) }
        guard server.port != 0 else { throw URLError(.cannotConnectToHost) }
        return server
    }

    func stop() { listener.cancel() }

    private func read(_ connection: NWConnection, _ sofar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isDone, error in
            guard let self, let data, error == nil else { return connection.cancel() }
            let all = sofar + data
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                return isDone ? connection.cancel() : self.read(connection, all)
            }
            self.lock.withLock { self.heads.append(String(decoding: all[..<end.lowerBound], as: UTF8.self)) }
            let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
            let head = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(png.count)\r\nSet-Cookie: who=me; Path=/; Max-Age=9999\r\n"
                + "Cache-Control: max-age=9999\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + png, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    /// A new self-signed certificate, kept in memory and never in the keychain.
    private static func makeIdentity() throws -> SecIdentity {
        guard #available(macOS 15, *) else { throw XCTSkip("needs macOS 15 to keep a certificate out of the keychain") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func openssl(_ arguments: String) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            process.arguments = arguments.split(separator: " ").map(String.init)
            process.currentDirectoryURL = folder
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "openssl \(arguments)")
        }
        try openssl("req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 2 -subj /CN=127.0.0.1")
        try openssl("pkcs12 -export -inkey key.pem -in cert.pem -out id.p12 -passout pass:test")
        var items: CFArray?
        let options = [kSecImportExportPassphrase as String: "test", kSecImportToMemoryOnly as String: true] as CFDictionary
        let status = SecPKCS12Import(try Data(contentsOf: folder.appendingPathComponent("id.p12")) as CFData, options, &items)
        XCTAssertEqual(status, errSecSuccess)
        let first = try XCTUnwrap((items as? [[String: Any]])?.first?[kSecImportItemIdentity as String])
        return first as! SecIdentity
    }
}

/// Stands in front of the page's own delegate to accept the test server's certificate. Everything else is
/// still decided by the page.
@MainActor
final class TrustingDelegate: NSObject, WKNavigationDelegate {
    let page: MessagePage

    init(_ page: MessagePage) {
        self.page = page
        super.init()
        page.webView.navigationDelegate = self
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        await page.webView(webView, decidePolicyFor: action)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { page.webView(webView, didFinish: navigation) }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard let trust = challenge.protectionSpace.serverTrust, challenge.protectionSpace.host == "127.0.0.1" else {
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}
