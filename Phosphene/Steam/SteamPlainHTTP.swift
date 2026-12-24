import Foundation
import Network

/// One GET over plain HTTP, for Steam's partner CDNs in mainland China that offer no HTTPS.
nonisolated struct SteamPlainHTTP: Sendable {
    struct Response: Equatable, Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    static let responseLimit = 256 << 20
    static let interimLimit = 8

    private let idleTimeout: Duration
    private let watchdog: Watchdog.Start

    init(idleTimeout: Duration = .seconds(60), watchdog: @escaping Watchdog.Start = Watchdog.timer) {
        self.idleTimeout = idleTimeout
        self.watchdog = watchdog
    }

    func get(_ url: URL) async throws -> Response {
        guard let host = url.host(percentEncoded: false), !host.isEmpty,
              let port = NWEndpoint.Port(rawValue: UInt16(clamping: url.port ?? 80))
        else { throw URLError(.badURL) }
        let exchange = Exchange(
            connection: NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp),
            request: Self.request(for: url),
            idleTimeout: idleTimeout,
            watchdog: watchdog,
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { exchange.start($0) }
        } onCancel: {
            exchange.cancel()
        }
    }

    static func request(for url: URL) -> Data {
        var target = url.path(percentEncoded: true)
        if target.isEmpty { target = "/" }
        if let query = url.query(percentEncoded: true), !query.isEmpty { target += "?" + query }
        var host = url.host(percentEncoded: true) ?? ""
        if let port = url.port, port != 80 { host += ":\(port)" }
        return Data("GET \(target) HTTP/1.1\r\nHost: \(host)\r\nAccept: */*\r\nUser-Agent: DriftWall\r\nConnection: close\r\n\r\n".utf8)
    }

    static func response(in buffer: Data, atEnd: Bool, interimLeft: Int = interimLimit) throws -> Response? {
        let headEnd = buffer.range(of: Data("\r\n\r\n".utf8))
        if headEnd == nil, atEnd || buffer.count >= 64 << 10 { throw URLError(.badServerResponse) }
        guard let headEnd else { return nil }
        let (status, headers) = try head(buffer[..<headEnd.lowerBound])
        if (100 ..< 200).contains(status), status != 101 {
            guard interimLeft > 0 else { throw URLError(.badServerResponse) }
            return try response(in: buffer[headEnd.upperBound...], atEnd: atEnd, interimLeft: interimLeft - 1)
        }
        let body = try body(buffer[headEnd.upperBound...], headers: headers, atEnd: atEnd)
        if body == nil, atEnd { throw URLError(.networkConnectionLost) }
        return body.map { Response(status: status, headers: headers, body: $0) }
    }

    private static func head(_ head: Data) throws -> (status: Int, headers: [String: String]) {
        var lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
        let statusLine = lines.removeFirst().split(separator: " ", maxSplits: 2)
        guard statusLine.count >= 2, statusLine[0].hasPrefix("HTTP/1."), statusLine[1].count == 3,
              let status = Int(statusLine[1])
        else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return (status, headers)
    }

    private static func body(_ rest: Data, headers: [String: String], atEnd: Bool) throws -> Data? {
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            return atEnd || rest.suffix(4).elementsEqual(Data("\r\n\r\n".utf8)) ? try unchunked(rest) : nil
        }
        guard let length = headers["content-length"].flatMap({ Int($0) }) else { return atEnd ? Data(rest) : nil }
        guard (0 ... responseLimit).contains(length) else { throw URLError(.dataLengthExceedsMaximum) }
        return rest.count >= length ? Data(rest.prefix(length)) : nil
    }

    private static func unchunked(_ data: Data) throws -> Data? {
        let lineBreak = Data("\r\n".utf8)
        var body = Data()
        var index = data.startIndex
        while let sizeEnd = data[index...].range(of: lineBreak) {
            let digits = String(decoding: data[index ..< sizeEnd.lowerBound], as: UTF8.self)
                .prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
            guard let size = Int(digits, radix: 16), (0 ... responseLimit).contains(size) else {
                throw URLError(.badServerResponse)
            }
            index = sizeEnd.upperBound
            if size == 0 {
                let tail = data[index...]
                return tail.starts(with: lineBreak) || tail.range(of: Data("\r\n\r\n".utf8)) != nil ? body : nil
            }
            guard data.endIndex - index >= size + lineBreak.count else { return nil }
            body.append(data[index ..< index + size])
            index += size
            guard data[index ..< index + lineBreak.count].elementsEqual(lineBreak) else { throw URLError(.badServerResponse) }
            index += lineBreak.count
        }
        return nil
    }

    struct Watchdog {
        let restart: () -> Void
        let cancel: () -> Void

        typealias Start = @Sendable (_ queue: DispatchQueue, _ timeout: Duration, _ expired: @escaping () -> Void) -> Watchdog

        static func timer(on queue: DispatchQueue, after timeout: Duration, expired: @escaping () -> Void) -> Watchdog {
            let (seconds, attoseconds) = timeout.components
            let interval = DispatchTimeInterval.milliseconds(Int(clamping: seconds * 1_000 + attoseconds / 1_000_000_000_000_000))
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler(handler: expired)
            timer.schedule(deadline: .now() + interval)
            timer.activate()
            return Watchdog(restart: { timer.schedule(deadline: .now() + interval) }, cancel: { timer.cancel() })
        }
    }

    final class Exchange: @unchecked Sendable {
        private let connection: NWConnection
        private let request: Data
        private let idleTimeout: Duration
        private let startWatchdog: Watchdog.Start
        private let queue = DispatchQueue(label: "app.driftwall.steam-plain-http")
        private var continuation: CheckedContinuation<Response, any Error>?
        private var received = Data()
        private var watchdog: Watchdog?
        private var isConnected = false
        private var isFinished = false

        init(
            connection: NWConnection,
            request: Data,
            idleTimeout: Duration,
            watchdog: @escaping Watchdog.Start = Watchdog.timer,
        ) {
            self.connection = connection
            self.request = request
            self.idleTimeout = idleTimeout
            startWatchdog = watchdog
        }

        func start(_ continuation: CheckedContinuation<Response, any Error>) {
            queue.async { [self] in
                guard !isFinished else { return continuation.resume(throwing: CancellationError()) }
                self.continuation = continuation
                connection.stateUpdateHandler = { [self] state in
                    switch state {
                    case .ready:
                        isConnected = true
                        connection.send(content: request, completion: .contentProcessed { [self] error in
                            if let error { finish(.failure(Self.failure(error, connected: true))) }
                        })
                        receive()
                    case let .waiting(error), let .failed(error):
                        finish(.failure(Self.failure(error, connected: isConnected)))
                    default:
                        break
                    }
                }
                restartWatchdog()
                connection.start(queue: queue)
            }
        }

        func cancel() {
            queue.async { [self] in finish(.failure(CancellationError())) }
        }

        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { [self] data, _, isComplete, error in
                guard !isFinished else { return }
                if let data, !data.isEmpty {
                    received.append(data)
                    restartWatchdog()
                }
                do {
                    guard received.count <= SteamPlainHTTP.responseLimit else { throw URLError(.dataLengthExceedsMaximum) }
                    if let response = try SteamPlainHTTP.response(in: received, atEnd: isComplete || error != nil) {
                        finish(.success(response))
                    } else {
                        receive()
                    }
                } catch {
                    finish(.failure(error))
                }
            }
        }

        private func restartWatchdog() {
            if let watchdog { return watchdog.restart() }
            watchdog = startWatchdog(queue, idleTimeout) { [weak self] in self?.finish(.failure(URLError(.timedOut))) }
        }

        private func finish(_ result: Result<Response, any Error>) {
            guard !isFinished else { return }
            isFinished = true
            watchdog?.cancel()
            watchdog = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            continuation?.resume(with: result)
            continuation = nil
        }

        private static func failure(_ error: NWError, connected: Bool) -> URLError {
            if case .dns = error { return URLError(.cannotFindHost) }
            return URLError(connected ? .networkConnectionLost : .cannotConnectToHost)
        }
    }
}
