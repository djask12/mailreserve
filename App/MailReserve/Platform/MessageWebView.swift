// MessageWebView.swift — shows an email's page (see PreviewPage) in a web view that can't do anything
// else: no JavaScript, no network, nothing saved, and no way to go to another page. A clicked link opens
// in the browser.

import MailReserveKit
import SwiftUI
import WebKit

struct MessageWebView: NSViewRepresentable {
    let email: BrowserModel.OpenEmail
    let openLink: @MainActor (URL) -> Void

    func makeCoordinator() -> MessagePage { MessagePage(openLink: openLink) }
    func makeNSView(context: Context) -> WKWebView { context.coordinator.webView }

    func updateNSView(_ view: WKWebView, context: Context) {
        let page = context.coordinator
        guard page.shownID != email.record.id else { return }
        page.shownID = email.record.id
        Task { await page.show(email.page, from: email.message) }
    }
}

@MainActor
final class MessagePage: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    /// The email the view was last asked to show.
    var shownID: Int64?
    /// For tests: called when a page has finished loading.
    var onLoaded: (() -> Void)?

    private let openLink: @MainActor (URL) -> Void
    private var message: MIMEMessage?
    /// True from our own load until the web view asks about it. Every other navigation is refused.
    private var isExpectingLoad = false
    private var latest = 0

    init(openLink: @escaping @MainActor (URL) -> Void) {
        self.openLink = openLink
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let scheme = SchemeHandler()
        configuration.setURLSchemeHandler(scheme, forURLScheme: "cid")
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        scheme.page = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false
    }

    func show(_ page: String, from message: MIMEMessage) async {
        latest += 1
        let mine = latest
        // Without the network block, nothing from a stranger is shown.
        let rules = await NetworkBlock.rules()
        guard mine == latest else { return }
        self.message = message
        isExpectingLoad = true
        guard let rules else {
            webView.loadHTMLString("<pre>This email can't be shown safely: blocking network access failed.</pre>", baseURL: nil)
            return
        }
        let content = webView.configuration.userContentController
        content.removeAllContentRuleLists()
        content.add(rules)
        webView.loadHTMLString(page, baseURL: nil)
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if isExpectingLoad, action.navigationType == .other, action.targetFrame?.isMainFrame == true {
            isExpectingLoad = false
            return .allow
        }
        if action.navigationType == .linkActivated, let url = action.request.url, Self.mayOpen(url) { openLink(url) }
        return .cancel
    }

    /// Only kinds of link that just open a web page or a new email. Others could start programs.
    static func mayOpen(_ url: URL) -> Bool {
        ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onLoaded?() }

    // MARK: Pictures inside the email

    fileprivate func answer(_ task: any WKURLSchemeTask) {
        guard let url = task.request.url, let id = String(url.absoluteString.dropFirst("cid:".count)).removingPercentEncoding,
              let part = message?.part(contentID: id), part.contentType.hasPrefix("image/") else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let data = part.decodedData()
        task.didReceive(URLResponse(url: url, mimeType: part.contentType, expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }
}

/// Passes requests on to the page. The web view keeps its scheme handler alive, and the page keeps the
/// web view alive, so a direct link between them would never be freed.
@MainActor
private final class SchemeHandler: NSObject, WKURLSchemeHandler {
    weak var page: MessagePage?

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let page else { return task.didFailWithError(URLError(.cancelled)) }
        page.answer(task)
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// Refuses every request except for what's inside the email.
@MainActor
enum NetworkBlock {
    static let json = """
        [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
         {"trigger": {"url-filter": "^cid:"}, "action": {"type": "ignore-previous-rules"}},
         {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}},
         {"trigger": {"url-filter": "^about:"}, "action": {"type": "ignore-previous-rules"}}]
        """
    private static var compiled: WKContentRuleList?

    static func rules() async -> WKContentRuleList? {
        if let compiled { return compiled }
        compiled = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "block-network", encodedContentRuleList: json)
        return compiled
    }
}
