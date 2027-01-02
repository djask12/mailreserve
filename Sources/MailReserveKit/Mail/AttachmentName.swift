// AttachmentName.swift — a safe file name for an attachment, and whether it's a kind of file that may be
// opened straight from an email.
//
// The name comes from a stranger. It may try to leave its folder ("../../x"), hide what it is
// ("invoice<right-to-left mark>fdp.exe" looks like "invoiceexe.pdf") or be far too long.

import Foundation

extension MIMEPart {
    /// Safe to show and to use as a file name. "Attachment.pdf" when the email doesn't give a name.
    public var safeFileName: String {
        // Invisible characters that change how the text around them looks.
        let visible = String((fileName ?? "").unicodeScalars.filter { $0.properties.generalCategory != .format })
        let name = FileNameSanitizer.pathComponent(visible) as NSString
        var stem = name.deletingPathExtension, type = name.pathExtension
        if stem.allSatisfy({ $0 == "_" || $0 == "." }) { stem = "Attachment" }
        if type.isEmpty { type = Self.usualExtensions[contentType] ?? "" }
        // File systems allow 255 bytes. The end matters most: it says what kind of file this is.
        if type.utf8.count > 20 { (stem, type) = ("\(stem).\(type)", "") }
        while stem.utf8.count > 200 { stem.removeLast() }
        return type.isEmpty ? stem : "\(stem).\(type)"
    }

    /// Only kinds of files that are documents, pictures, sound or video. Everything else can only be
    /// saved: programs, scripts, web pages (often fake sign-in pages), zip files, and kinds not known here.
    /// A list of dangerous kinds would always miss some.
    public var canBeOpened: Bool {
        Self.openable.contains((safeFileName as NSString).pathExtension.lowercased())
    }

    private static let openable: Set<String> = [
        "pdf", "txt", "csv", "rtf", "ics", "vcf", "eml",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pps", "ppsx", "odt", "ods", "odp", "pages", "numbers", "key",
        "jpg", "jpeg", "png", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp",
        "mov", "mp4", "m4v", "mp3", "m4a", "wav", "aif", "aiff",
    ]

    /// For attachments whose name doesn't say what they are.
    private static let usualExtensions = [
        "application/pdf": "pdf", "text/plain": "txt", "text/csv": "csv", "text/calendar": "ics", "text/vcard": "vcf",
        "image/jpeg": "jpg", "image/png": "png", "image/gif": "gif", "image/heic": "heic", "message/rfc822": "eml",
    ]
}
