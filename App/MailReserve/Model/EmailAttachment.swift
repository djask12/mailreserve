// EmailAttachment.swift — a file attached to the open email, and writing it to disk.
//
// Attachments come from strangers, and MailReserve never reads what's inside them. Every copy gets the
// same "downloaded" mark (quarantine) as a file from a browser, so macOS checks it before it opens.

import CoreServices
import Foundation
import MailReserveKit

struct EmailAttachment: Identifiable, Sendable {
    /// Its place in the email: two attachments can have the same name.
    let id: Int
    /// Already safe to use as a file name.
    let name: String
    let size: Int64
    /// Programs, scripts and unknown kinds can only be saved.
    let canBeOpened: Bool
    private let part: MIMEPart

    /// Decodes each one to learn its size, so this belongs in the background.
    static func all(in message: MIMEMessage) -> [EmailAttachment] {
        message.attachments.enumerated().map { EmailAttachment(id: $0.offset, part: $0.element) }
    }

    private init(id: Int, part: MIMEPart) {
        self.id = id
        self.part = part
        name = part.safeFileName
        size = Int64(part.decodedData().count)
        canBeOpened = part.canBeOpened
    }

    /// A copy to open, in a folder of its own inside `directory`. Nobody can write to it: changes would be
    /// lost when the temporary copies are removed.
    func temporaryCopy(in directory: URL) throws -> URL {
        let files = FileManager.default
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let copy = folder.appendingPathComponent(name, isDirectory: false)
        try write(to: copy)
        try files.setAttributes([.posixPermissions: 0o400], ofItemAtPath: copy.path)
        return copy
    }

    /// Replaces a file that's already there: the save dialog has asked.
    func write(to file: URL) throws {
        try part.decodedData().write(to: file, options: .atomic)
        do {
            var marked = file
            var values = URLResourceValues()
            values.quarantineProperties = [
                kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment as String,
                kLSQuarantineAgentNameKey as String: "MailReserve",
            ]
            try marked.setResourceValues(values)
        } catch {
            // Without the mark, macOS would trust it like a file made on this Mac.
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }
}
