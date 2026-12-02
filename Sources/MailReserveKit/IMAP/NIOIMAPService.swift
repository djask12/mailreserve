// NIOIMAPService.swift — the real IMAP connection, built on swift-nio-imap (proven in the M0 spike).
//
// Channel pipeline:  socket -> [idle timeout] -> [TLS] -> IMAPClientHandler -> async channel
// One command is in flight at a time: `run` sends a tagged command and feeds every untagged
// response to a handler until the matching tagged OK/NO/BAD arrives.

import Foundation
import NIOCore
import NIOIMAP
import NIOPosix
import NIOSSL

public struct NIOIMAPService: IMAPService {
    public let settings: IMAPConnectionSettings

    public init(settings: IMAPConnectionSettings) {
        self.settings = settings
    }

    @discardableResult
    public func withSession<T>(_ body: (any IMAPSession) async throws -> T) async throws -> T {
        let channel = try await Self.connect(settings)
        return try await channel.executeThenClose { inbound, outbound in
            let session = NIOIMAPSession(inbound: inbound, outbound: outbound)
            try await session.open(username: settings.username, password: settings.password)
            let result = try await body(session)
            try? await session.logout()
            return result
        }
    }

    private typealias Channel = NIOAsyncChannel<Response, IMAPClientHandler.Message>

    private static func connect(_ settings: IMAPConnectionSettings) async throws -> Channel {
        let host = settings.endpoint.host
        // Default configuration verifies the certificate against the system trust store.
        let sslContext = settings.tls == .tls ? try NIOSSLContext(configuration: .makeClientConfiguration()) : nil
        let idleTimeout = TimeAmount.nanoseconds(Int64(settings.idleTimeout.components.seconds) * 1_000_000_000)
        return try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(.seconds(30))
            .connect(host: host, port: settings.endpoint.port) { channel in
                channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    try pipeline.addHandler(IdleStateHandler(readTimeout: idleTimeout))
                    try pipeline.addHandler(CloseOnIdleHandler())
                    if let sslContext {
                        try pipeline.addHandler(NIOSSLClientHandler(context: sslContext, serverHostname: host))
                    }
                    try pipeline.addHandler(IMAPClientHandler())
                    return try Channel(wrappingChannelSynchronously: channel)
                }
            }
    }
}

/// Closes the connection when the idle timer fires, so a silent server can't hang a backup. The
/// session then sees the stream end and throws `IMAPError.connectionClosed`.
private final class CloseOnIdleHandler: ChannelInboundHandler, Sendable {
    typealias InboundIn = NIOAny

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let idle = event as? IdleStateHandler.IdleStateEvent, idle == .read {
            context.close(promise: nil)
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }
}

final class NIOIMAPSession: IMAPSession {
    private var responses: NIOAsyncChannelInboundStream<Response>.AsyncIterator
    private let outbound: NIOAsyncChannelOutboundWriter<IMAPClientHandler.Message>
    private var nextTag = 1
    /// Set by a server BYE, to explain why the connection ended.
    private var byeText: String?
    private(set) var capabilities: Set<String> = []

    /// Messages per command when the server doesn't say otherwise.
    static let defaultBatchSize = 500

    init(inbound: NIOAsyncChannelInboundStream<Response>, outbound: NIOAsyncChannelOutboundWriter<IMAPClientHandler.Message>) {
        self.responses = inbound.makeAsyncIterator()
        self.outbound = outbound
    }

    private var batchSize: Int { min(messageLimit ?? Self.defaultBatchSize, Self.defaultBatchSize) }

    // MARK: Session setup

    /// Reads the greeting, logs in, learns the capabilities and identifies the client.
    func open(username: String, password: String) async throws {
        switch try await nextResponse() {
        case .untagged(.conditionalState(.ok)), .untagged(.conditionalState(.preauth)):
            break
        case let other:
            throw IMAPError.unexpectedGreeting(String(describing: other))
        }
        try await run("LOGIN", .login(username: username, password: password))
        try await run("CAPABILITY", .capability) { response in
            if case .untagged(.capabilityData(let list)) = response {
                self.capabilities = Set(list.map { String($0).uppercased() })
            }
        }
        if capabilities.contains("ID") {
            // Some providers expect clients to identify themselves.
            try await run("ID", .id(["name": "MailReserve", "version": MailReserveKit.version]))
        }
    }

    func logout() async throws {
        try await run("LOGOUT", .logout)
    }

    // MARK: IMAPSession

    func listFolders() async throws -> [IMAPFolder] {
        var folders: [IMAPFolder] = []
        try await run("LIST", .list(nil, reference: MailboxName(ByteBuffer(string: "")), .mailbox(ByteBuffer(string: "*")))) { response in
            if case .untagged(.mailboxData(.list(let info))) = response {
                folders.append(IMAPFolder(info))
            }
        }
        return folders
    }

    func examine(_ folder: IMAPFolder) async throws -> FolderStatus {
        var status = FolderStatus(exists: 0, uidValidity: nil, uidNext: nil)
        let command = Self.examineCommand(folder, condStore: capabilities.contains("CONDSTORE"))
        try await run("EXAMINE", command) { response in Self.applyExamine(response, to: &status) }
        return status
    }

    /// EXAMINE, with the CONDSTORE parameter when the server supports it. The parameter turns
    /// CONDSTORE on for the session (RFC 7162 3.1.8), so the server reports HIGHESTMODSEQ and
    /// accepts CHANGEDSINCE, without a separate ENABLE command.
    static func examineCommand(_ folder: IMAPFolder, condStore: Bool) -> Command {
        .examine(MailboxName(ByteBuffer(bytes: folder.encodedName)), condStore ? [.condStore] : [])
    }

    static func applyExamine(_ response: Response, to status: inout FolderStatus) {
        switch response {
        case .untagged(.mailboxData(.exists(let count))):
            status.exists = count
        case .untagged(.conditionalState(.ok(let text))):
            switch text.code {
            case .uidValidity(let value): status.uidValidity = UInt32(value)
            case .uidNext(let uid): status.uidNext = uid.rawValue
            case .highestModificationSequence(let modSeq): status.highestModSeq = UInt64(modSeq)
            default: break
            }
        default:
            break
        }
    }

    func uids(inSequenceRange range: ClosedRange<Int>) async throws -> [UInt32] {
        guard range.lowerBound >= 1 else { return [] }
        var uids: [UInt32] = []
        for low in stride(from: range.lowerBound, through: range.upperBound, by: batchSize) {
            let high = min(low + batchSize - 1, range.upperBound)
            let sequence = MessageIdentifierRange(SequenceNumber(rawValue: UInt32(low))...SequenceNumber(rawValue: UInt32(high)))
            try await run("FETCH", .fetch(.range(sequence), [.uid], [])) { response in
                if case .fetch(.simpleAttribute(.uid(let uid))) = response { uids.append(uid.rawValue) }
            }
        }
        return uids.sorted()
    }

    func metadata(forUIDs uids: [UInt32]) async throws -> [MessageMetadata] {
        // The whole header block, not HEADER.FIELDS (MESSAGE-ID SUBJECT FROM): swift-nio-imap always
        // quotes the field names, and GreenMail answers quoted names with an empty section. Nor
        // ENVELOPE: it puts every To/Cc address on one line, and a big recipient list would hit the
        // 8 KB line limit. A header arrives as a literal (immune to that limit) and is a few KB,
        // small next to the body we're about to download anyway.
        var attributes: [FetchAttribute] = [.uid, .internalDate, .rfc822Size, .bodySection(peek: true, .header, nil)]
        if isGmail { attributes += [.gmailMessageID, .gmailLabels] }

        var results: [MessageMetadata] = []
        for batch in Self.batches(uids, size: batchSize) {
            guard let set = Self.uidSet(batch) else { continue }
            var current = PartialMetadata()
            try await run("UID FETCH", .uidFetch(set, attributes, [])) { response in
                guard case .fetch(let event) = response else { return }
                switch event {
                case .start, .startUID:
                    current = PartialMetadata()
                    if case .startUID(let uid) = event { current.uid = uid.rawValue }
                case .simpleAttribute(let attribute):
                    current.apply(attribute)
                case .streamingBegin:
                    current.header = Data()
                case .streamingBytes(let bytes):
                    current.header.append(contentsOf: bytes.readableBytesView)
                case .streamingEnd:
                    break
                case .finish:
                    if let metadata = current.build() { results.append(metadata) }
                }
            }
        }
        return results.sorted { $0.uid < $1.uid }
    }

    func labels(inUIDRange range: ClosedRange<UInt32>, changedSince: UInt64?) async throws -> [LabelUpdate] {
        var collector = LabelCollector()
        try await run("UID FETCH", Self.labelsCommand(range, changedSince: changedSince)) { collector.handle($0) }
        return collector.updates
    }

    /// UID FETCH low:high (UID X-GM-LABELS), plus (CHANGEDSINCE n) for an incremental refresh. One
    /// short response line per message, so the 8 KB line limit isn't a concern.
    static func labelsCommand(_ range: ClosedRange<UInt32>, changedSince: UInt64?) -> Command {
        let set = LastCommandSet<UID>.set(MessageIdentifierSetNonEmpty(
            range: MessageIdentifierRange(UID(rawValue: range.lowerBound)...UID(rawValue: range.upperBound))
        ))
        let modifiers: [FetchModifier] = changedSince.map {
            [.changedSince(ChangedSinceModifier(modificationSequence: ModificationSequenceValue($0)))]
        } ?? []
        return .uidFetch(set, [.uid, .gmailLabels], modifiers)
    }

    func fetchBodies(uids: [UInt32], into receiver: any MessageBodyReceiver) async throws {
        for batch in Self.batches(uids, size: batchSize) {
            guard let set = Self.uidSet(batch) else { continue }
            var currentUID: UInt32?
            try await run("UID FETCH", .uidFetch(set, [.uid, .bodySection(peek: true, .complete, nil)], [])) { response in
                guard case .fetch(let event) = response else { return }
                switch event {
                case .start:
                    currentUID = nil
                case .startUID(let uid):
                    currentUID = uid.rawValue
                case .simpleAttribute(.uid(let uid)):
                    currentUID = uid.rawValue
                case .simpleAttribute:
                    break
                case .streamingBegin(_, let byteCount):
                    try receiver.beginBody(byteCount: byteCount)
                case .streamingBytes(let bytes):
                    try receiver.appendBody(Data(bytes.readableBytesView))
                case .streamingEnd:
                    break
                case .finish:
                    try receiver.finishMessage(uid: currentUID)
                }
            }
        }
    }

    // MARK: Command plumbing

    @discardableResult
    private func run(_ label: String, _ command: Command, handle: (Response) throws -> Void = { _ in }) async throws -> String {
        let tag = "A\(nextTag)"
        nextTag += 1
        try await outbound.write(.part(.tagged(TaggedCommand(tag: tag, command: command))))
        while true {
            let response = try await nextResponse()
            switch response {
            case .tagged(let tagged) where tagged.tag == tag:
                switch tagged.state {
                case .ok(let text):
                    return text.text
                case .no(let text), .bad(let text):
                    throw IMAPError.fromRejection(command: label, text: text.text, code: text.code.map(Self.codeName))
                }
            case .untagged(.conditionalState(.bye(let text))):
                byeText = text.text
            case .fatal(let text):
                throw IMAPError.connectionClosed(text.text)
            default:
                try handle(response)
            }
        }
    }

    private func nextResponse() async throws -> Response {
        guard let response = try await responses.next() else { throw IMAPError.connectionClosed(byeText) }
        return response
    }

    private static func codeName(_ code: ResponseTextCode) -> String {
        switch code {
        case .unavailable: return "UNAVAILABLE"
        case .other(let name, _): return name.uppercased()
        default: return String(describing: code).uppercased()
        }
    }

    static func batches(_ uids: [UInt32], size: Int) -> [[UInt32]] {
        let sorted = Array(Set(uids)).sorted()
        return stride(from: 0, to: sorted.count, by: size).map { Array(sorted[$0..<min($0 + size, sorted.count)]) }
    }

    /// A compact UID set ("1:5,9,12:14") for a batch of UIDs.
    static func uidSet(_ uids: [UInt32]) -> LastCommandSet<UID>? {
        let ranges = uids.map { MessageIdentifierRange<UID>(UID(rawValue: $0)) }
        return MessageIdentifierSetNonEmpty(set: MessageIdentifierSet(ranges)).map { .set($0) }
    }
}

/// Collects UID + X-GM-LABELS pairs from a label refresh's FETCH responses.
struct LabelCollector {
    private(set) var updates: [LabelUpdate] = []
    private var uid: UInt32?
    private var labels: [String]?

    mutating func handle(_ response: Response) {
        guard case .fetch(let event) = response else { return }
        switch event {
        case .start:
            uid = nil
            labels = nil
        case .startUID(let start):
            uid = start.rawValue
            labels = nil
        case .simpleAttribute(.uid(let value)):
            uid = value.rawValue
        case .simpleAttribute(.gmailLabels(let values)):
            labels = values.map { $0.makeDisplayString() }
        case .finish:
            // A response without X-GM-LABELS (say, an unsolicited flags update) tells us nothing.
            if let uid, let labels { updates.append(LabelUpdate(uid: uid, labels: labels)) }
        default:
            break
        }
    }
}

/// Collects one message's FETCH attributes until the response finishes.
private struct PartialMetadata {
    var uid: UInt32?
    var internalDate: Date?
    var size: Int?
    var gmailMessageID: UInt64?
    var gmailLabels: [String] = []
    var header = Data()

    mutating func apply(_ attribute: MessageAttribute) {
        switch attribute {
        case .uid(let uid): self.uid = uid.rawValue
        case .internalDate(let date): internalDate = Date(serverDate: date)
        case .rfc822Size(let size): self.size = size
        case .gmailMessageID(let id): gmailMessageID = id
        case .gmailLabels(let labels): gmailLabels = labels.map { $0.makeDisplayString() }
        default: break
        }
    }

    func build() -> MessageMetadata? {
        guard let uid, let internalDate, let size else { return nil }
        let fields = HeaderFields.parse(header)
        return MessageMetadata(
            uid: uid, internalDate: internalDate, size: size,
            gmailMessageID: gmailMessageID, gmailLabels: gmailLabels,
            messageIDHeader: fields["message-id"],
            subject: fields["subject"].map(EncodedWords.decode),
            from: fields["from"].map(EncodedWords.decode)
        )
    }
}

extension IMAPFolder {
    init(_ info: MailboxInfo) {
        let components = info.path.displayStringComponents()
        let separator = info.path.pathSeparator.map(String.init) ?? "/"
        self.init(
            name: components.joined(separator: separator),
            pathComponents: components,
            attributes: info.attributes.map { String($0) },
            encodedName: Array(info.path.name.bytes)
        )
    }
}

extension Date {
    /// INTERNALDATE ("02-Jan-2025 14:03:09 -0800") as an absolute moment.
    init?(serverDate: ServerMessageDate) {
        let parts = serverDate.components
        var components = DateComponents()
        components.year = parts.year
        components.month = parts.month
        components.day = parts.day
        components.hour = parts.hour
        components.minute = parts.minute
        components.second = parts.second
        components.timeZone = TimeZone(secondsFromGMT: parts.zoneMinutes * 60)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: components) else { return nil }
        self = date
    }
}
