import Foundation
import Observation

/// Manages the Steam QR sign-in token and shared logged-on CM connection.
@MainActor
@Observable
final class SteamNativeSession {
    enum QRState: Equatable {
        case idle
        case starting
        case waiting(url: String, scanned: Bool)
        case failed(QRFailure)
    }

    enum QRFailure: Equatable {
        case expired
        case unreachable
        case failed
    }

    enum Failure: LocalizedError, Equatable {
        case notSignedIn
        case signInExpired

        var errorDescription: String? {
            switch self {
            case .notSignedIn: String(localized: "Sign in to Steam with a QR code first.")
            case .signInExpired: String(localized: "Steam no longer accepts this QR sign-in. Sign in again with a QR code.")
            }
        }
    }

    static let rejectedTokenResults: Set<Int32> = [5, 15, 26, 27]

    private(set) var token: SteamRefreshToken?
    private(set) var qr = QRState.idle
    var accountName: String? { token?.accountName }
    var isSignedIn: Bool { token != nil }

    @ObservationIgnored private let store: any SteamClientTokenStoring
    @ObservationIgnored private let signIn: SteamQRSignIn
    @ObservationIgnored private let makeConnection: @MainActor () -> SteamCMConnection
    @ObservationIgnored private let makeClient: @MainActor (SteamCMConnection) -> SteamContentClient
    @ObservationIgnored private let deviceName: String
    @ObservationIgnored private var connection: SteamCMConnection?
    @ObservationIgnored private var client: SteamContentClient?
    @ObservationIgnored private var connecting: Task<SteamContentClient, any Error>?
    @ObservationIgnored private var logOnAttempt = 0
    @ObservationIgnored private var signInChanges = 0
    @ObservationIgnored private var qrTask: Task<Void, Never>?
    @ObservationIgnored private var users = 0
    @ObservationIgnored private var idleDisconnect: Task<Void, Never>?
    @ObservationIgnored var onChange: (@MainActor () -> Void)?

    init(
        store: any SteamClientTokenStoring = KeychainSteamClientTokenStore(),
        signIn: SteamQRSignIn = SteamQRSignIn(),
        deviceName: String = "DriftWall on \(Host.current().localizedName ?? "Mac")",
        makeConnection: @escaping @MainActor () -> SteamCMConnection = {
            SteamCMConnection(downloadRegion: { .current })
        },
        makeClient: @escaping @MainActor (SteamCMConnection) -> SteamContentClient = { SteamContentClient(connection: $0) },
    ) {
        self.store = store
        self.signIn = signIn
        self.deviceName = deviceName
        self.makeConnection = makeConnection
        self.makeClient = makeClient
    }

    func restore() async {
        let store = store
        let changes = signInChanges
        let saved = await Task.detached(priority: .utility) { await store.load() }.value
        guard changes == signInChanges, token == nil, let saved else { return }
        if saved.isExpired() {
            try? store.remove()
            return
        }
        token = saved
        onChange?()
    }

    // MARK: - QR sign-in

    func beginQRSignIn() {
        signInChanges += 1
        qrTask?.cancel()
        qr = .starting
        qrTask = Task { [weak self, signIn, deviceName] in
            do {
                var challenge = try await signIn.begin(deviceName: deviceName)
                try Task.checkCancellation()
                self?.qr = .waiting(url: challenge.url, scanned: false)
                while !Task.isCancelled {
                    try await Task.sleep(for: challenge.pollInterval)
                    let progress = try await signIn.poll(challenge)
                    try Task.checkCancellation()
                    switch progress {
                    case let .waiting(scanned):
                        self?.qr = .waiting(url: challenge.url, scanned: scanned)
                    case let .renewed(next):
                        challenge = next
                        self?.qr = .waiting(url: next.url, scanned: false)
                    case let .approved(token):
                        try self?.adopt(token)
                        return
                    }
                }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                SteamLog.warn("Steam QR sign-in failed (\(error.localizedDescription))")
                self?.qr = .failed(Self.qrFailure(for: error))
            }
        }
    }

    func cancelQRSignIn() {
        qrTask?.cancel()
        qrTask = nil
        qr = .idle
    }

    private func adopt(_ newToken: SteamRefreshToken) throws {
        try store.save(newToken)
        signInChanges += 1
        disconnect()
        token = newToken
        qr = .idle
        qrTask = nil
        SteamLog.info("Signed in to Steam with a QR code")
        onChange?()
    }

    func signOut() throws {
        try store.remove()
        signInChanges += 1
        cancelQRSignIn()
        disconnect()
        token = nil
        onChange?()
    }

    // MARK: - Shared connection

    func contentClient() async throws -> SteamContentClient {
        guard let token else { throw Failure.notSignedIn }
        guard !token.isExpired() else {
            forgetRejectedToken()
            throw Failure.signInExpired
        }
        users += 1
        idleDisconnect?.cancel()
        if let client, let connection, await connection.isLoggedOn { return client }
        let logOn = connecting ?? startLogOn(with: token)
        do {
            return try await Self.waitFor(logOn)
        } catch {
            release()
            throw Self.mapped(error)
        }
    }

    func release() {
        users = max(users - 1, 0)
        guard users == 0 else { return }
        scheduleIdleDisconnect()
    }

    private func startLogOn(with token: SteamRefreshToken) -> Task<SteamContentClient, any Error> {
        if connection != nil { disconnect() }
        let connection = makeConnection()
        let client = makeClient(connection)
        let deviceName = deviceName
        logOnAttempt += 1
        let attempt = logOnAttempt
        let generation = signInChanges
        let task = Task { [weak self] () throws -> SteamContentClient in
            do {
                try await connection.logOn(with: token, machineName: deviceName)
            } catch {
                self?.logOnFailed(error, attempt: attempt, generation: generation, token: token)
                throw error
            }
            guard let self, self.adoptLogOn(connection, client, attempt: attempt, generation: generation) else {
                await connection.logOff()
                throw Failure.notSignedIn
            }
            return client
        }
        connecting = task
        return task
    }

    private func isCurrentLogOn(_ attempt: Int, generation: Int) -> Bool {
        logOnAttempt == attempt && signInChanges == generation && token != nil
    }

    private func logOnFailed(_ error: any Error, attempt: Int, generation: Int, token: SteamRefreshToken) {
        guard isCurrentLogOn(attempt, generation: generation) else { return }
        connecting = nil
        if self.token == token, Self.mapped(error) as? Failure == .signInExpired { forgetRejectedToken() }
    }

    private func adoptLogOn(_ connection: SteamCMConnection, _ client: SteamContentClient, attempt: Int, generation: Int) -> Bool {
        guard isCurrentLogOn(attempt, generation: generation) else { return false }
        connecting = nil
        self.connection = connection
        self.client = client
        if users == 0 { scheduleIdleDisconnect() }
        return true
    }

    private static func waitFor(_ logOn: Task<SteamContentClient, any Error>) async throws -> SteamContentClient {
        try Task.checkCancellation()
        let waiter = LogOnWaiter()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter.install(continuation)
                Task { @MainActor in waiter.finish(await logOn.result) }
            }
        } onCancel: {
            Task { @MainActor in waiter.finish(.failure(CancellationError())) }
        }
    }

    @MainActor
    private final class LogOnWaiter {
        private var continuation: CheckedContinuation<SteamContentClient, any Error>?
        private var outcome: Result<SteamContentClient, any Error>?

        func install(_ continuation: CheckedContinuation<SteamContentClient, any Error>) {
            if let outcome { continuation.resume(with: outcome) } else { self.continuation = continuation }
        }

        func finish(_ result: Result<SteamContentClient, any Error>) {
            guard outcome == nil else { return }
            outcome = result
            continuation?.resume(with: result)
            continuation = nil
        }
    }

    private static func mapped(_ error: any Error) -> any Error {
        if case let SteamCMConnection.Failure.logOnRefused(eresult)? = error as? SteamCMConnection.Failure,
           rejectedTokenResults.contains(eresult) {
            return Failure.signInExpired
        }
        return error
    }

    private func scheduleIdleDisconnect() {
        idleDisconnect?.cancel()
        idleDisconnect = Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))
            guard !Task.isCancelled, let self, self.users == 0 else { return }
            self.disconnect()
        }
    }

    private func forgetRejectedToken() {
        SteamLog.warn("Steam no longer accepts the saved QR sign-in; it was removed")
        signInChanges += 1
        disconnect()
        try? store.remove()
        token = nil
        onChange?()
    }

    private func disconnect() {
        idleDisconnect?.cancel()
        idleDisconnect = nil
        logOnAttempt += 1
        connecting = nil
        if let connection { Task { await connection.logOff() } }
        connection = nil
        client = nil
    }

    static func qrFailure(for error: any Error) -> QRFailure {
        if let refused = error as? SteamWebAPIError, refused.eresult == 9 || refused.eresult == 27 { return .expired }
        if error is URLError { return .unreachable }
        return .failed
    }
}
