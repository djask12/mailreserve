// RetryPolicy.swift — how long to wait before trying an account again after a temporary problem.
//
// Two kinds of temporary problem:
//   - throttled: the provider asked us to slow down (Yahoo: "Please try again later"). Wait minutes.
//   - network: the connection dropped or couldn't be made. Wait seconds.
// Waits double each time (with a little random jitter, so many clients don't retry in lockstep),
// up to a cap. Everything else (wrong password, untrusted certificate, a server refusing a command)
// is never retried: waiting wouldn't fix it.

import Foundation
import NIOCore
import NIOPosix
import NIOSSL

public enum TransientKind: Equatable, Sendable {
    case throttled
    case network
}

public struct RetryPolicy: Sendable {
    /// Retries in a row per account. BackupRunner starts the count again when a connection drops after
    /// saving mail; throttling never restarts it.
    public var maxRetries: Int
    public var throttleDelay: Duration
    public var networkDelay: Duration
    public var maxDelay: Duration
    /// Up to this fraction is added at random to each wait (0 disables jitter).
    public var jitter: Double

    public init(maxRetries: Int, throttleDelay: Duration, networkDelay: Duration, maxDelay: Duration, jitter: Double = 0.2) {
        self.maxRetries = maxRetries
        self.throttleDelay = throttleDelay
        self.networkDelay = networkDelay
        self.maxDelay = maxDelay
        self.jitter = jitter
    }

    /// Throttling: 1, 2, 4, 8, 15, 15 minutes. Network: 10 s doubling to the same 15-minute cap.
    public static let standard = RetryPolicy(
        maxRetries: 6, throttleDelay: .seconds(60), networkDelay: .seconds(10), maxDelay: .seconds(900)
    )

    /// No retries (one attempt only).
    public static let never = RetryPolicy(maxRetries: 0, throttleDelay: .zero, networkDelay: .zero, maxDelay: .zero, jitter: 0)

    /// The wait before retry number `attempt` (1-based).
    public func delay(for kind: TransientKind, attempt: Int, random: Double = Double.random(in: 0...1)) -> Duration {
        let base = kind == .throttled ? throttleDelay : networkDelay
        let doubled = base * Double(1 << min(max(attempt - 1, 0), 20))
        let capped = min(doubled, maxDelay)
        return capped + capped * (jitter * random)
    }
}

public enum TransientError {
    /// Whether `error` is worth retrying later, and how patiently.
    public static func classify(_ error: any Error) -> TransientKind? {
        switch error {
        case IMAPError.throttled:
            return .throttled
        case IMAPError.connectionClosed:
            return .network
        case is ChannelError, is IOError, is NIOConnectionError:
            return .network
        case NIOSSLError.uncleanShutdown:
            return .network
        default:
            // Includes authentication failures, certificate failures (NIOSSLError.handshakeFailed)
            // and refused commands: retrying won't help.
            return nil
        }
    }
}

extension Duration {
    /// "45 seconds", "2 minutes", "15 minutes": for telling people how long a wait is.
    public var spokenLength: String {
        let seconds = Int(components.seconds)
        if seconds < 90 { return "\(seconds) second\(seconds == 1 ? "" : "s")" }
        let minutes = (seconds + 30) / 60
        return "\(minutes) minute\(minutes == 1 ? "" : "s")"
    }
}
