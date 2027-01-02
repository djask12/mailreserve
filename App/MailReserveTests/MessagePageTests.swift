// MessagePageTests.swift — the preview shows an email and nothing else: no connection to any server, no
// scripts, no other pages, and only harmless links.

import MailReserveKit
import Network
import WebKit
import XCTest
@testable import MailReserve

@MainActor
final class MessagePageTests: XCTestCase {
    /// Tries every way for HTML to reach a server without a click. https, because macOS itself refuses
    /// plain http, which would hide a missing block. The handshake already counts as a connection.
    private func hostileHTML(port: UInt16) -> String {
        let url = "https://127.0.0.1:\(port)"
        return """
            <link rel="preconnect" href="\(url)"><link rel="stylesheet" href="\(url)/a.css"><link rel="preload" as="image" href="\(url)/p.png">
            <link rel="prefetch" href="\(url)/f"><link rel="icon" href="\(url)/favicon.ico">
            <meta http-equiv="Content-Security-Policy" content="default-src *"><base href="\(url)/">
            <style>@import url("\(url)/b.css"); @font-face { font-family: x; src: url("\(url)/x.woff") } p { font-family: x; background: url("\(url)/c.png") }</style>
            <p id="text">Hello</p><img src="\(url)/d.png"><img srcset="\(url)/e.png 2x"><picture><source srcset="\(url)/g.webp"><img></picture>
            <iframe src="\(url)/h"></iframe><object data="\(url)/i"></object><embed src="\(url)/j"><video src="\(url)/k.mp4" poster="\(url)/l.png" autoplay></video>
            <audio src="\(url)/m.mp3" autoplay></audio><svg><image href="\(url)/n.png"/></svg>
            <script>document.title = "script ran"; fetch("\(url)/o")</script><img src="x" onerror="document.title = 'script ran'">
            <meta http-equiv="refresh" content="0; url=\(url)/q">
            """
    }

    private func email(html: String, extra: String = "") -> MIMEMessage {
        MIMEMessage(Data("""
            Subject: Hi
            Content-Type: multipart/related; boundary="b"

            --b
            Content-Type: text/html; charset=utf-8

            \(html)
            \(extra)
            --b--
            """.utf8))
    }

    private func show(_ message: MIMEMessage, in page: MessagePage) async {
        let loaded = expectation(description: "loaded")
        page.onLoaded = { loaded.fulfill() }
        await page.show(PreviewPage.html(for: message), from: message)
        await fulfillment(of: [loaded], timeout: 15)
        page.onLoaded = nil
    }

    func testNothingReachesAServer() async throws {
        let server = try await ConnectionCounter.start()
        defer { server.stop() }
        let html = hostileHTML(port: server.port)

        let page = MessagePage(openLink: { _ in XCTFail("nothing was clicked") })
        page.webView.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
        await show(email(html: html), in: page)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(server.connections, 0)
        XCTAssertEqual(page.webView.title, "", "no script ran")
        let text = try await page.webView.evaluateJavaScript("document.getElementById('text').innerText") as? String
        XCTAssertEqual(text, "Hello", "the email itself is shown")

        // The same HTML in an ordinary web view does connect, so the check above means something.
        let open = WKWebView(frame: page.webView.frame)
        open.loadHTMLString(html, baseURL: nil)
        for _ in 0..<100 where server.connections == 0 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertGreaterThan(server.connections, 0)
    }

    /// Each of the two blocks must hold by itself.
    func testEachBlockIsEnoughForImages() async throws {
        let server = try await ConnectionCounter.start()
        defer { server.stop() }
        let image = "<img src=\"https://127.0.0.1:\(server.port)/a.png\">"

        let policyOnly = WKWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        policyOnly.loadHTMLString(PreviewPage.html(for: email(html: image)), baseURL: nil)
        let rulesOnly = WKWebView(frame: policyOnly.frame)
        let compiled = await NetworkBlock.rules()
        rulesOnly.configuration.userContentController.add(try XCTUnwrap(compiled))
        rulesOnly.loadHTMLString(image, baseURL: nil)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(server.connections, 0)
    }

    func testPicturesInsideTheEmailAreShown() async throws {
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        let message = email(html: "<img id=\"in\" src=\"cid:pic@x\"><img id=\"none\" src=\"cid:other\">", extra: """
            --b
            Content-Type: image/png
            Content-ID: <pic@x>
            Content-Transfer-Encoding: base64

            \(png)
            """)
        let page = MessagePage(openLink: { _ in })
        await show(message, in: page)
        let widths = try await page.webView.evaluateJavaScript("[document.getElementById('in').naturalWidth, document.getElementById('none').naturalWidth]") as? [Int]
        XCTAssertEqual(widths, [1, 0])
    }

    func testOnlyHarmlessLinksOpen() {
        for (link, opens) in [("https://example.com", true), ("HTTP://example.com", true), ("mailto:a@example.com", true),
                              ("file:///Applications/Calculator.app", false), ("javascript:alert(1)", false), ("ssh://x", false), ("x-apple.systempreferences:", false)] {
            XCTAssertEqual(MessagePage.mayOpen(URL(string: link)!), opens, link)
        }
    }

    func testPages() {
        let text = PreviewPage.html(for: MIMEMessage(Data("Subject: x\n\n1 < 2 & <b>3</b>".utf8)))
        XCTAssertTrue(text.contains("<pre>1 &lt; 2 &amp; &lt;b&gt;3&lt;/b&gt;"), text)
        let mislabelled = PreviewPage.html(for: MIMEMessage(Data("Content-Type: text/plain\n\n<div>Hi</div>".utf8)))
        XCTAssertTrue(mislabelled.hasSuffix("<div>Hi</div>"))
        XCTAssertTrue(PreviewPage.html(for: MIMEMessage(Data("Subject: x\n\n".utf8))).contains("has no text"))
        for page in [text, mislabelled] { XCTAssertTrue(page.hasPrefix("<meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\"")) }
    }
}

/// A server on this Mac that only counts who connects.
private final class ConnectionCounter: @unchecked Sendable {
    // @unchecked: `count` is only touched while holding `lock`.
    private let listener: NWListener
    private let lock = NSLock()
    private var count = 0

    var connections: Int { lock.withLock { count } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    static func start() async throws -> ConnectionCounter {
        let counter = try ConnectionCounter()
        counter.listener.newConnectionHandler = { connection in
            counter.lock.withLock { counter.count += 1 }
            connection.cancel()
        }
        counter.listener.start(queue: .global())
        for _ in 0..<100 where counter.port == 0 { try await Task.sleep(for: .milliseconds(50)) }
        guard counter.port != 0 else { throw URLError(.cannotConnectToHost) }
        return counter
    }

    func stop() { listener.cancel() }
}
