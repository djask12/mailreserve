// PreviewPage.swift — turns an email into the page shown in the preview pane.
//
// An email's HTML comes from a stranger. The page starts with a Content-Security-Policy that allows
// nothing but pictures inside the email itself and inline styles, plus pictures from the internet once the
// user asks for them. Several policies on one page can only
// make it stricter, so nothing in the email can undo this. MessageWebView blocks the network as well.

import Foundation
import MailReserveKit

enum PreviewPage {
    static let policy = "default-src 'none'; img-src cid: data:; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'"
    /// Old emails often say http:// for pictures; `upgrade-insecure-requests` asks for them with https.
    static let policyWithImages = policy.replacingOccurrences(of: "data:;", with: "data: https:;") + "; upgrade-insecure-requests"

    /// "cid:" is how an email's HTML refers to a picture inside the email.
    static func html(for message: MIMEMessage, remoteImages: Bool = false) -> String {
        if let html = ownHTML(message) { return htmlPage(html, policy: remoteImages ? policyWithImages : policy) }
        let text = message.plainText ?? ""
        if !text.isEmpty { return textPage(text) }
        return textPage(message.attachments.isEmpty ? "(This email has no text.)" : "(This email has no text, only attachments.)")
    }

    private static func ownHTML(_ message: MIMEMessage) -> String? {
        if let html = message.html, !html.isEmpty { return html }
        // Some senders label HTML as plain text.
        return message.plainText.flatMap { HTMLText.looksLikeHTML($0) ? $0 : nil }
    }

    /// Whether the email has pictures on a server, to know when to offer loading them. This is a quick look at
    /// the HTML and can be wrong in odd cases. That's harmless: pictures stay blocked either way.
    static func hasRemoteImages(_ message: MIMEMessage) -> Bool {
        ownHTML(message)?.range(of: remoteImage, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// src="https://...", background="http://..." or url('https://...'). "*+" never looks back, so a page
    /// made to be slow to search isn't.
    private static let remoteImage = #"(?:\b(?:src|srcset|background|poster)\s*+=|\burl\()\s*+(?:["']|&quot;|&#39;)?+\s*+https?://"#

    /// No doctype, because old emails count on browsers' old layout rules. Always dark on light: emails
    /// rarely work on a dark background.
    private static func htmlPage(_ html: String, policy: String) -> String {
        head(policy: policy, scheme: "light", style: "html { background: #fff; color: #000 } body { font: 13px -apple-system; overflow-wrap: break-word }") + html
    }

    private static func textPage(_ text: String) -> String {
        head(policy: policy, scheme: "light dark", style: "pre { font: 13px -apple-system; white-space: pre-wrap; overflow-wrap: break-word; margin: 8px }")
            + "<pre>\(escape(text))</pre>"
    }

    private static func head(policy: String, scheme: String, style: String) -> String {
        """
        <meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="\(policy)">\
        <meta http-equiv="x-dns-prefetch-control" content="off"><meta name="color-scheme" content="\(scheme)">\
        <style>\(style)</style>
        """
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
