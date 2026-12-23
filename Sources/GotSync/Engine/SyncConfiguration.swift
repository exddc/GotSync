import Foundation

public struct SyncConfiguration: Sendable {
    public let endpoints: SyncEndpointConfiguration
    public let endpointPolicy: EndpointSecurityPolicy
    public let storageDirectory: URL
    public let invitationURLScheme: String
    /// The profile of groups this engine creates and joins. Groups with any
    /// other profile are refused.
    public let groupProfile: SyncGroupProfile

    public init(
        relayURL: URL,
        mailboxURL: URL,
        storageDirectory: URL,
        invitationURLScheme: String,
        endpointPolicy: EndpointSecurityPolicy = .production,
        groupProfile: SyncGroupProfile = .legacyTaskDemo
    ) throws {
        try Invitation.validateURLScheme(invitationURLScheme)
        self.invitationURLScheme = invitationURLScheme.lowercased()
        self.groupProfile = groupProfile
        endpoints = try SyncEndpointConfiguration(relayURL: relayURL, mailboxURL: mailboxURL, policy: endpointPolicy)
        self.endpointPolicy = endpointPolicy
        self.storageDirectory = storageDirectory
    }
}

enum SyncTiming {
    static let invitationTimeToLive: TimeInterval = 15 * 60
    static let invitationTimeToLiveNanoseconds: UInt64 = 900_000_000_000
    static let approvalTimeoutNanoseconds: UInt64 = 600_000_000_000
    static let provisionalMemberWindow: TimeInterval = invitationTimeToLive
    static let savingNoticeDelay: TimeInterval = 2
    static let linkCompleteCelebrationDuration: TimeInterval = 2.4
}

public enum BackgroundReceiveResult: Equatable, Sendable {
    /// The delivery log held entries this device had not processed.
    case newData
    case noData
    /// A cycle failed, the device is locked, or the run was cancelled.
    case failed
}

@MainActor
public protocol BackgroundMailboxScheduling: AnyObject {
    func register(handler: @escaping @MainActor () async -> Void)
    func scheduleFlushIfNeeded(pendingOperationCount: Int)
    func cancelFlush()
    func registerRefresh(handler: @escaping @MainActor () async -> BackgroundReceiveResult)
    /// Asks the system for one later run of the refresh handler, replacing a
    /// request that is still waiting. The engine calls it when the application
    /// enters the background and at the start of each receive.
    func scheduleRefresh()
}

@MainActor
final class NoopBackgroundMailboxScheduler: BackgroundMailboxScheduling {
    func register(handler: @escaping @MainActor () async -> Void) {}
    func scheduleFlushIfNeeded(pendingOperationCount: Int) {}
    func cancelFlush() {}
    func registerRefresh(handler: @escaping @MainActor () async -> BackgroundReceiveResult) {}
    func scheduleRefresh() {}
}
