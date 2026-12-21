import Darwin
import Foundation
import Network
import StatCore

public enum LocalAPIServerError: LocalizedError, Sendable {
    case socketPathTooLong(String)
    case listenerFailed(String)
    case listenerTimedOut(String)

    public var errorDescription: String? {
        switch self {
        case .socketPathTooLong(let path):
            return "Unix socket path exceeds macOS sockaddr_un limit (103 UTF-8 bytes): \(path)"
        case .listenerFailed(let reason):
            return "API listener failed: \(reason)"
        case .listenerTimedOut(let reason):
            return "API listener startup timed out: \(reason)"
        }
    }
}

private final class StartupSignal: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var completed = false
    private var result: Result<Void, Error>?

    func resolve(_ outcome: Result<Void, Error>) {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        completed = true
        result = outcome
        lock.unlock()
        semaphore.signal()
    }

    func wait(timeout: TimeInterval, label: String) throws {
        let waitResult = semaphore.wait(timeout: .now() + timeout)
        if waitResult == .timedOut {
            throw LocalAPIServerError.listenerTimedOut(label)
        }
        lock.lock()
        let outcome = result
        lock.unlock()
        if case .failure(let error) = outcome {
            throw error
        }
    }
}

private struct HTTPRequest {
    let method: String
    let path: String
    let queryItems: [URLQueryItem]
    let headers: [String: String]

    func queryValue(_ name: String) -> String? {
        queryItems.first(where: { $0.name == name })?.value
    }
}

private struct HTTPResponse {
    let statusCode: Int
    let reasonPhrase: String
    let contentType: String
    let body: Data
    var extraHeaders: [(String, String)] = []

    static func json(_ status: Int, reason: String = "OK", data: Data, extraHeaders: [(String, String)] = []) -> HTTPResponse {
        HTTPResponse(
            statusCode: status,
            reasonPhrase: reason,
            contentType: "application/json; charset=utf-8",
            body: data,
            extraHeaders: extraHeaders
        )
    }

    static func jsonError(_ status: Int, reason: String, message: String, extraHeaders: [(String, String)] = []) -> HTTPResponse {
        let payload = (try? JSONSerialization.data(withJSONObject: ["error": message], options: [.sortedKeys]))
            ?? Data("{\"error\":\"error\"}".utf8)
        return .json(status, reason: reason, data: payload, extraHeaders: extraHeaders)
    }

    func serialize(includeBody: Bool) -> Data {
        var header = "HTTP/1.1 \(statusCode) \(reasonPhrase)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "X-Content-Type-Options: nosniff\r\n"
        for (name, value) in extraHeaders {
            header += "\(name): \(value)\r\n"
        }
        header += "\r\n"

        var data = Data(header.utf8)
        if includeBody {
            data.append(body)
        }
        return data
    }
}

/// Zero-dependency local HTTP/1.1 observability server backed by `Network.framework`.
/// Supports a `0600` Unix domain socket and an optional loopback TCP listener (`127.0.0.1`).
public final class LocalAPIServer: @unchecked Sendable {
    private static let apiVersion = "1.0.0"
    private static let maxHeaderBytes = 64 * 1024
    private static let maxConnections = 64
    private static let maxSSEClients = 16
    private static let maxSocketPathBytes = 103
    private static let startupTimeoutSeconds: TimeInterval = 3.0

    private let snapshotStore: TelemetrySnapshotStore
    private let historyStore: HistoryStore
    private let onDemandChange: @Sendable (Bool) -> Void

    private let listenerQueue = DispatchQueue(label: "eu.exelban.StatNext.api.listener", qos: .utility)
    private let connectionQueue = DispatchQueue(label: "eu.exelban.StatNext.api.connection", qos: .utility)
    private let demandQueue = DispatchQueue(label: "eu.exelban.StatNext.api.demand", qos: .utility)
    private let stateLock = NSLock()
    private let demandLock = NSLock()

    private var httpListener: NWListener?
    private var unixListener: NWListener?
    private var httpBearerToken: String = ""
    private var unixBearerToken: String = ""
    private var _activeHTTPPort: UInt16?
    private var _activeSocketPath: String?
    private var configuredHTTPPort: UInt16?
    private var configuredSocketPath: String?

    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    private var sseClients: [UUID: NWConnection] = [:]
    private var snapshotListenerID: UUID?
    private var demandSignaled = false

    private let jsonEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    public init(
        snapshotStore: TelemetrySnapshotStore,
        historyStore: HistoryStore,
        onDemandChange: @escaping @Sendable (Bool) -> Void = { _ in }
    ) {
        self.snapshotStore = snapshotStore
        self.historyStore = historyStore
        self.onDemandChange = onDemandChange
    }

    deinit {
        stop()
    }

    public var isHTTPRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return httpListener != nil
    }

    public var isUnixSocketRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return unixListener != nil
    }

    public var activeHTTPPort: UInt16? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _activeHTTPPort
    }

    public var activeSocketPath: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _activeSocketPath
    }

    public func apply(config: APIConfig, socketPath: String? = nil) {
        if !config.httpEnabled && !config.unixSocketEnabled {
            stop()
            return
        }

        if config.httpEnabled {
            stateLock.lock()
            let needsRestart = httpListener == nil
                || configuredHTTPPort != config.httpPort
                || httpBearerToken != config.bearerToken
            stateLock.unlock()
            if needsRestart {
                stopHTTP()
                try? startHTTP(port: config.httpPort, bearerToken: config.bearerToken)
            }
        } else {
            stopHTTP()
        }

        if config.unixSocketEnabled {
            let targetPath = socketPath ?? AppConfigStore.defaultSocketPath()
            stateLock.lock()
            let needsRestart = unixListener == nil || configuredSocketPath != targetPath
            stateLock.unlock()
            if needsRestart {
                stopUnixSocket()
                try? startUnixSocket(path: targetPath, bearerToken: "")
            }
        } else {
            stopUnixSocket()
        }
    }

    public func startHTTP(port: UInt16, bearerToken: String = "") throws {
        stopHTTP()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = (port == 0) ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)

        let listener = try NWListener(using: params)
        let signal = StartupSignal()

        stateLock.lock()
        httpListener = listener
        httpBearerToken = bearerToken
        configuredHTTPPort = port
        _activeHTTPPort = nil
        stateLock.unlock()

        listener.newConnectionHandler = { [weak self] connection in
            self?.handleNewConnection(connection, bearerTokenProvider: { server in
                server.currentHTTPBearerToken()
            })
        }

        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener else { return }
            switch state {
            case .ready:
                let boundPort = listener.port?.rawValue
                self.stateLock.lock()
                if self.httpListener === listener {
                    self._activeHTTPPort = boundPort
                }
                self.stateLock.unlock()
                signal.resolve(.success(()))
            case .failed(let error):
                self.stateLock.lock()
                if self.httpListener === listener {
                    self.httpListener = nil
                    self._activeHTTPPort = nil
                }
                self.stateLock.unlock()
                listener.cancel()
                signal.resolve(.failure(LocalAPIServerError.listenerFailed(error.localizedDescription)))
            case .cancelled:
                self.stateLock.lock()
                if self.httpListener === listener {
                    self.httpListener = nil
                    self._activeHTTPPort = nil
                }
                self.stateLock.unlock()
            default:
                break
            }
        }

        listener.start(queue: listenerQueue)
        do {
            try signal.wait(timeout: Self.startupTimeoutSeconds, label: "127.0.0.1:\(port)")
        } catch {
            stopHTTP()
            throw error
        }
    }

    public func startUnixSocket(path: String, bearerToken: String = "") throws {
        stopUnixSocket()

        guard path.utf8.count <= Self.maxSocketPathBytes else {
            throw LocalAPIServerError.socketPathTooLong(path)
        }

        let parentURL = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)

        // Remove any stale socket file before binding.
        unlink(path)

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.unix(path: path)

        let listener = try NWListener(using: params)
        let signal = StartupSignal()

        stateLock.lock()
        unixListener = listener
        unixBearerToken = bearerToken
        configuredSocketPath = path
        _activeSocketPath = nil
        stateLock.unlock()

        listener.newConnectionHandler = { [weak self] connection in
            self?.handleNewConnection(connection, bearerTokenProvider: { server in
                server.currentUnixBearerToken()
            })
        }

        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener else { return }
            switch state {
            case .ready:
                chmod(path, 0o600)
                self.stateLock.lock()
                if self.unixListener === listener {
                    self._activeSocketPath = path
                }
                self.stateLock.unlock()
                signal.resolve(.success(()))
            case .failed(let error):
                self.stateLock.lock()
                let isOwner = self.unixListener === listener
                if isOwner {
                    self.unixListener = nil
                    self._activeSocketPath = nil
                }
                self.stateLock.unlock()
                if isOwner {
                    unlink(path)
                }
                listener.cancel()
                signal.resolve(.failure(LocalAPIServerError.listenerFailed(error.localizedDescription)))
            case .cancelled:
                self.stateLock.lock()
                let isOwner = self.unixListener === listener
                if isOwner {
                    self.unixListener = nil
                    self._activeSocketPath = nil
                }
                self.stateLock.unlock()
                if isOwner {
                    unlink(path)
                }
            default:
                break
            }
        }

        listener.start(queue: listenerQueue)
        do {
            try signal.wait(timeout: Self.startupTimeoutSeconds, label: path)
        } catch {
            stopUnixSocket()
            throw error
        }
    }

    public func stop() {
        stateLock.lock()
        let oldHTTP = httpListener
        httpListener = nil
        _activeHTTPPort = nil
        configuredHTTPPort = nil
        httpBearerToken = ""

        let oldUnix = unixListener
        unixListener = nil
        let oldSocketPath = _activeSocketPath ?? configuredSocketPath
        _activeSocketPath = nil
        configuredSocketPath = nil
        unixBearerToken = ""

        let connections = Array(activeConnections.values)
        activeConnections.removeAll()

        let sse = Array(sseClients.values)
        sseClients.removeAll()
        stateLock.unlock()

        syncDemandAndSnapshotListener()
        oldHTTP?.cancel()
        oldUnix?.cancel()
        for conn in connections {
            conn.cancel()
        }
        for conn in sse {
            conn.cancel()
        }
        if let oldSocketPath {
            unlink(oldSocketPath)
        }
    }

    // MARK: - Listener Teardown Helpers

    private func stopHTTP() {
        stateLock.lock()
        let old = httpListener
        httpListener = nil
        _activeHTTPPort = nil
        configuredHTTPPort = nil
        httpBearerToken = ""
        stateLock.unlock()
        old?.cancel()
    }

    private func stopUnixSocket() {
        stateLock.lock()
        let old = unixListener
        unixListener = nil
        let pathToUnlink = _activeSocketPath ?? configuredSocketPath
        _activeSocketPath = nil
        configuredSocketPath = nil
        unixBearerToken = ""
        stateLock.unlock()
        old?.cancel()
        if let pathToUnlink {
            unlink(pathToUnlink)
        }
    }

    private func currentHTTPBearerToken() -> String {
        stateLock.lock()
        defer { stateLock.unlock() }
        return httpBearerToken
    }

    private func currentUnixBearerToken() -> String {
        stateLock.lock()
        defer { stateLock.unlock() }
        return unixBearerToken
    }

    // MARK: - Connection Handling

    private func handleNewConnection(
        _ connection: NWConnection,
        bearerTokenProvider: @escaping @Sendable (LocalAPIServer) -> String
    ) {
        let key = ObjectIdentifier(connection)
        stateLock.lock()
        if activeConnections.count >= Self.maxConnections {
            stateLock.unlock()
            connection.cancel()
            return
        }
        activeConnections[key] = connection
        stateLock.unlock()

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .failed, .cancelled:
                self.unregisterConnection(connection)
            default:
                break
            }
        }

        connection.start(queue: connectionQueue)
        receiveRequest(on: connection, buffer: Data(), bearerTokenProvider: bearerTokenProvider)
    }

    private func unregisterConnection(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        stateLock.lock()
        activeConnections.removeValue(forKey: key)
        stateLock.unlock()
    }

    private func receiveRequest(
        on connection: NWConnection,
        buffer: Data,
        bearerTokenProvider: @escaping @Sendable (LocalAPIServer) -> String
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }

            if let error {
                _ = error
                self.closeConnection(connection)
                return
            }

            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }

            if let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                if headerEnd.upperBound > Self.maxHeaderBytes {
                    self.sendResponse(
                        .jsonError(431, reason: "Request Header Fields Too Large", message: "headers_too_large"),
                        includeBody: true,
                        on: connection
                    )
                    return
                }
                let headerData = accumulated[..<headerEnd.lowerBound]
                guard let request = Self.parseRequest(headerData) else {
                    self.sendResponse(
                        .jsonError(400, reason: "Bad Request", message: "invalid_http_request"),
                        includeBody: true,
                        on: connection
                    )
                    return
                }
                self.dispatch(request: request, on: connection, expectedToken: bearerTokenProvider(self))
                return
            }

            if accumulated.count > Self.maxHeaderBytes {
                self.sendResponse(
                    .jsonError(431, reason: "Request Header Fields Too Large", message: "headers_too_large"),
                    includeBody: true,
                    on: connection
                )
                return
            }

            if isComplete {
                self.closeConnection(connection)
                return
            }

            self.receiveRequest(on: connection, buffer: accumulated, bearerTokenProvider: bearerTokenProvider)
        }
    }

    private func closeConnection(_ connection: NWConnection) {
        unregisterConnection(connection)
        connection.cancel()
    }

    private func sendResponse(_ response: HTTPResponse, includeBody: Bool, on connection: NWConnection) {
        let payload = response.serialize(includeBody: includeBody)
        connection.send(content: payload, completion: .contentProcessed { [weak self] _ in
            self?.closeConnection(connection)
        })
    }

    // MARK: - HTTP Parsing & Auth

    private static func parseRequest(_ headerData: Data.SubSequence) -> HTTPRequest? {
        guard let raw = String(data: headerData, encoding: .utf8) ?? String(data: headerData, encoding: .isoLatin1) else {
            return nil
        }
        let lines = raw.split(separator: "\r\n", omittingEmptySubsequences: false)
        guard let requestLine = lines.first else { return nil }

        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let version = String(parts[2])
        guard !method.isEmpty, target.hasPrefix("/"), version.hasPrefix("HTTP/1.") else {
            return nil
        }

        guard let components = URLComponents(string: "http://127.0.0.1" + target) else {
            return nil
        }

        var headers: [String: String] = [:]
        headers.reserveCapacity(max(0, lines.count - 1))
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            if let existing = headers[key] {
                headers[key] = "\(existing), \(val)"
            } else {
                headers[key] = val
            }
        }

        return HTTPRequest(
            method: method,
            path: components.path,
            queryItems: components.queryItems ?? [],
            headers: headers
        )
    }

    private static func isAuthorized(request: HTTPRequest, expectedToken: String) -> Bool {
        guard !expectedToken.isEmpty else { return true }
        guard let auth = request.headers["authorization"] else { return false }
        let parts = auth.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
        return timingSafeEquals(String(parts[1]), expectedToken)
    }

    private static func timingSafeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        let maxCount = max(a.count, b.count)
        var diff: UInt8 = a.count == b.count ? 0 : 1
        for i in 0..<maxCount {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            diff |= x ^ y
        }
        return diff == 0
    }

    // MARK: - Routing

    private func dispatch(request: HTTPRequest, on connection: NWConnection, expectedToken: String) {
        guard request.method == "GET" || request.method == "HEAD" else {
            sendResponse(
                .jsonError(405, reason: "Method Not Allowed", message: "method_not_allowed", extraHeaders: [("Allow", "GET, HEAD")]),
                includeBody: true,
                on: connection
            )
            return
        }

        let includeBody = (request.method == "GET")

        // Liveness endpoint is always public for readiness probes.
        if request.path == "/v1/health" {
            let health: [String: Any] = [
                "status": "ok",
                "version": Self.apiVersion,
                "timestamp": Date().timeIntervalSince1970,
            ]
            let data = (try? JSONSerialization.data(withJSONObject: health, options: [.sortedKeys]))
                ?? Data("{\"status\":\"ok\"}".utf8)
            sendResponse(.json(200, data: data), includeBody: includeBody, on: connection)
            return
        }

        guard Self.isAuthorized(request: request, expectedToken: expectedToken) else {
            sendResponse(
                .jsonError(401, reason: "Unauthorized", message: "unauthorized", extraHeaders: [("WWW-Authenticate", "Bearer")]),
                includeBody: includeBody,
                on: connection
            )
            return
        }

        switch request.path {
        case "/metrics":
            let accept = request.headers["accept"]?.lowercased() ?? ""
            let queryFlag = request.queryValue("openmetrics")?.lowercased()
            let openMetrics = accept.contains("application/openmetrics-text")
                || queryFlag == "1"
                || queryFlag == "true"
            let body = Data(PrometheusExporter.render(snapshot: snapshotStore.snapshot, openMetrics: openMetrics).utf8)
            let contentType = openMetrics
                ? "application/openmetrics-text; version=1.0.0; charset=utf-8"
                : "text/plain; version=0.0.4; charset=utf-8"
            sendResponse(
                HTTPResponse(statusCode: 200, reasonPhrase: "OK", contentType: contentType, body: body),
                includeBody: includeBody,
                on: connection
            )

        case "/v1/otlp/metrics":
            let data = OTLPExporter.encodeMetricsJSON(snapshot: snapshotStore.snapshot)
            sendResponse(.json(200, data: data), includeBody: includeBody, on: connection)

        case "/openapi.json":
            sendResponse(.json(200, data: OpenAPISpec.jsonData()), includeBody: includeBody, on: connection)

        case "/v1/snapshot":
            let data = (try? jsonEncoder.encode(snapshotStore.snapshot)) ?? Data("{}".utf8)
            sendResponse(.json(200, data: data), includeBody: includeBody, on: connection)

        case "/v1/history":
            handleHistory(request: request, includeBody: includeBody, on: connection)

        case "/v1/history/series":
            let module = request.queryValue("module")
            let series = historyStore.availableSeries(module: (module?.isEmpty == false) ? module : nil)
            let data = (try? jsonEncoder.encode(series)) ?? Data("[]".utf8)
            sendResponse(.json(200, data: data), includeBody: includeBody, on: connection)

        case "/v1/stream":
            if !includeBody {
                let header = Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\nCache-Control: no-cache\r\nConnection: close\r\nX-Content-Type-Options: nosniff\r\n\r\n".utf8)
                connection.send(content: header, completion: .contentProcessed { [weak self] _ in
                    self?.closeConnection(connection)
                })
                return
            }
            openSSEStream(on: connection)

        default:
            if request.path.hasPrefix("/v1/modules/") {
                let rawID = String(request.path.dropFirst("/v1/modules/".count))
                guard !rawID.contains("/"),
                      let moduleID = ModuleID(rawValue: rawID),
                      let data = snapshotStore.encodeModuleJSON(moduleID, encoder: jsonEncoder) else {
                    sendResponse(.jsonError(404, reason: "Not Found", message: "module_not_found"), includeBody: includeBody, on: connection)
                    return
                }
                sendResponse(.json(200, data: data), includeBody: includeBody, on: connection)
                return
            }
            sendResponse(.jsonError(404, reason: "Not Found", message: "not_found"), includeBody: includeBody, on: connection)
        }
    }

    private func handleHistory(request: HTTPRequest, includeBody: Bool, on connection: NWConnection) {
        guard let module = request.queryValue("module"), !module.isEmpty,
              let metric = request.queryValue("metric"), !metric.isEmpty else {
            sendResponse(
                .jsonError(400, reason: "Bad Request", message: "missing_module_or_metric"),
                includeBody: includeBody,
                on: connection
            )
            return
        }

        let range: TimeInterval
        if let rawRange = request.queryValue("range"), !rawRange.isEmpty {
            guard let parsed = Double(rawRange), parsed.isFinite, parsed > 0 else {
                sendResponse(
                    .jsonError(400, reason: "Bad Request", message: "invalid_range"),
                    includeBody: includeBody,
                    on: connection
                )
                return
            }
            range = min(parsed, 86_400 * 30)
        } else {
            range = 3600
        }

        let buckets = historyStore.samples(module: module, metric: metric, range: range)
        let data = (try? jsonEncoder.encode(buckets)) ?? Data("[]".utf8)
        sendResponse(.json(200, data: data), includeBody: includeBody, on: connection)
    }

    // MARK: - Server-Sent Events (/v1/stream)

    private func openSSEStream(on connection: NWConnection) {
        let clientID = UUID()
        let key = ObjectIdentifier(connection)

        stateLock.lock()
        if sseClients.count >= Self.maxSSEClients {
            stateLock.unlock()
            sendResponse(
                .jsonError(503, reason: "Service Unavailable", message: "too_many_stream_clients"),
                includeBody: true,
                on: connection
            )
            return
        }
        activeConnections.removeValue(forKey: key)
        sseClients[clientID] = connection
        stateLock.unlock()

        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed, .cancelled:
                self.removeSSEClient(id: clientID)
            default:
                break
            }
        }

        syncDemandAndSnapshotListener()

        var prelude = "HTTP/1.1 200 OK\r\n"
        prelude += "Content-Type: text/event-stream; charset=utf-8\r\n"
        prelude += "Cache-Control: no-cache\r\n"
        prelude += "Connection: keep-alive\r\n"
        prelude += "X-Accel-Buffering: no\r\n"
        prelude += "X-Content-Type-Options: nosniff\r\n\r\n"
        prelude += encodeSSEEvent(snapshot: snapshotStore.snapshot)

        connection.send(content: Data(prelude.utf8), completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.removeSSEClient(id: clientID)
                return
            }
            self?.monitorSSEDisconnect(connection: connection, clientID: clientID)
        })
    }

    private func monitorSSEDisconnect(connection: NWConnection, clientID: UUID) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if isComplete || error != nil {
                self.removeSSEClient(id: clientID)
                return
            }
            self.monitorSSEDisconnect(connection: connection, clientID: clientID)
        }
    }

    private func broadcastSSE(snapshot: TelemetrySnapshot) {
        stateLock.lock()
        let clients = Array(sseClients)
        stateLock.unlock()
        guard !clients.isEmpty else { return }

        let frame = Data(encodeSSEEvent(snapshot: snapshot).utf8)
        for (clientID, connection) in clients {
            connection.send(content: frame, completion: .contentProcessed { [weak self] error in
                if error != nil {
                    self?.removeSSEClient(id: clientID)
                }
            })
        }
    }

    private func removeSSEClient(id: UUID) {
        stateLock.lock()
        guard let connection = sseClients.removeValue(forKey: id) else {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        syncDemandAndSnapshotListener()
        connection.cancel()
    }

    private func syncDemandAndSnapshotListener() {
        demandLock.lock()
        stateLock.lock()
        let shouldBeActive = !sseClients.isEmpty
        let wasActive = demandSignaled
        let currentListenerID = snapshotListenerID
        stateLock.unlock()

        if shouldBeActive && !wasActive {
            let newID = snapshotStore.addListener { [weak self] snapshot in
                self?.broadcastSSE(snapshot: snapshot)
            }
            stateLock.lock()
            snapshotListenerID = newID
            demandSignaled = true
            stateLock.unlock()
            let callback = onDemandChange
            demandQueue.async { callback(true) }
        } else if !shouldBeActive && wasActive {
            stateLock.lock()
            snapshotListenerID = nil
            demandSignaled = false
            stateLock.unlock()
            if let currentListenerID {
                snapshotStore.removeListener(currentListenerID)
            }
            let callback = onDemandChange
            demandQueue.async { callback(false) }
        }
        demandLock.unlock()
    }

    private func encodeSSEEvent(snapshot: TelemetrySnapshot) -> String {
        guard let data = try? jsonEncoder.encode(snapshot),
              let json = String(data: data, encoding: .utf8) else {
            return ": ping\n\n"
        }
        return "event: snapshot\ndata: \(json)\n\n"
    }
}
