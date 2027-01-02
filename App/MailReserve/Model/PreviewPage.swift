// PreviewPage.swift — turns an email into the page shown in the preview pane.
//
// An email's HTML comes from a stranger. The page starts with a Content-Security-Policy that allows
// nothing but pictures inside the email itself and inline styles. Several policies on one page can only
// make it stricter, so nothing in the email can undo this. MessageWebView blocks the network as well.

import Foundation
import MailReserveKit

enum PreviewPage {
    static let policy = "default-src 'none'; img-src cid: data:; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'"

    /// "cid:" is how an email's HTML refers to a picture inside the email.
    static func html(for message: MIMEMessage) -> String {
        if let html = message.html, !html.isEmpty { return htmlPage(html) }
        let text = message.plainText ?? ""
        // Some senders label HTML as plain text.
        if HTMLText.looksLikeHTML(text) { return htmlPage(text) }
        if !text.isEmpty { return textPage(text) }
        return textPage(message.attachments.isEmpty ? "(This email has no text.)" : "(This email has no text, only attachments.)")
    }

    /// No doctype, because old emails count on browsers' old layout rules. Always dark on light: emails
    /// rarely work on a dark background.
    private static func htmlPage(_ html: String) -> String {
        head(scheme: "light", style: "html { background: #fff; color: #000 } body { font: 13px -apple-system; overflow-wrap: break-word }") + html
    }

    private static func textPage(_ text: String) -> String {
        head(scheme: "light dark", style: "pre { font: 13px -apple-system; white-space: pre-wrap; overflow-wrap: break-word; margin: 8px }")
            + "<pre>\(escape(text))</pre>"
    }

    private static func head(scheme: String, style: String) -> String {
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
