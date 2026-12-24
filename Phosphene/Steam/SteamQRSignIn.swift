import Foundation

/// Signs in to Steam with a QR code approved in the Steam mobile app.
nonisolated struct SteamQRSignIn: Sendable {
    struct Challenge: Sendable, Equatable {
        fileprivate(set) var clientID: UInt64
        let requestID: Data
        fileprivate(set) var url: String
        let pollInterval: Duration
    }

    enum Progress: Sendable, Equatable {
        case waiting(scanned: Bool)
        case renewed(Challenge)
        case approved(SteamRefreshToken)
    }

    /// `k_EAuthTokenPlatformType_SteamClient`
    static let steamClientPlatform: UInt64 = 1
    static let service = "IAuthenticationService"

    private let api: any SteamWebAPI

    init(api: any SteamWebAPI = URLSessionSteamWebAPI()) {
        self.api = api
    }

    func begin(deviceName: String) async throws -> Challenge {
        var request = SteamProto.Writer()
        request.string(1, deviceName)
        request.varint(2, Self.steamClientPlatform)
        let response = try await api.call(Self.service, "BeginAuthSessionViaQR", request: request.data)
        guard let clientID = response.varint(1), let url = response.string(2), let requestID = response.bytes(3) else {
            throw SteamProto.DecodingError(reason: "BeginAuthSessionViaQR without a challenge")
        }
        let interval = Double(response.float(4) ?? 5)
        return Challenge(
            clientID: clientID,
            requestID: requestID,
            url: url,
            pollInterval: .milliseconds(Int((min(max(interval, 1), 30) * 1_000).rounded())),
        )
    }

    func poll(_ challenge: Challenge) async throws -> Progress {
        var request = SteamProto.Writer()
        request.varint(1, challenge.clientID)
        request.bytes(2, challenge.requestID)
        let response = try await api.call(Self.service, "PollAuthSessionStatus", request: request.data)
        if let token = response.string(3), !token.isEmpty {
            return .approved(try SteamRefreshToken(
                token, accountName: response.string(6) ?? "", initialAccessToken: response.string(4),
            ))
        }
        if let url = response.string(2), !url.isEmpty {
            var renewed = challenge
            renewed.clientID = response.varint(1) ?? challenge.clientID
            renewed.url = url
            return .renewed(renewed)
        }
        return .waiting(scanned: response.bool(5) ?? false)
    }
}
