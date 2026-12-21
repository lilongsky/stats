import Darwin
import Foundation

// MARK: - CLI Options

private enum CLIError: LocalizedError {
    case usage(String)
    case transport(String)
    case httpStatus(Int, String)

    var errorDescription: String? {
        switch self {
        case .usage(let msg): return msg
        case .transport(let msg): return msg
        case .httpStatus(let code, let body):
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "HTTP \(code)" : "HTTP \(code): \(trimmed)"
        }
    }
}

private enum Transport {
    case unixSocket(path: String)
    case http(baseURL: URL)
}

private struct ParsedCLI {
    let command: String
    let transport: Transport
    let token: String?
    let module: String?
    let metric: String?
    let range: Double?
    let interval: Double?
    let openMetrics: Bool
}

private func printUsage(to stream: UnsafeMutablePointer<FILE> = stderr) {
    let text = """
    statctl - CLI client for StatNext local telemetry API

    USAGE:
      statctl [global options] <command> [command options]

    COMMANDS:
      health                                 Check server health (/v1/health)
      snapshot [--module <id>]               Fetch full snapshot or single module JSON
      metrics [--openmetrics]                Scrape Prometheus or OpenMetrics 1.0 text
      otlp                                   Fetch OpenTelemetry OTLP/HTTP JSON metrics
      openapi                                Fetch OpenAPI 3.1.0 specification JSON
      history --module <id> --metric <key> [--range <sec>]
                                             Query historical metric buckets
      watch [--interval <sec>]               Stream live SSE snapshots (or poll if --interval set)
      help                                   Show this help message

    GLOBAL OPTIONS:
      --url <http://127.0.0.1:9108>          Use HTTP base URL instead of Unix socket
      --socket <path>                        Use explicit Unix domain socket path
      --token <bearer>                       Send Authorization: Bearer <token> header
      -h, --help                             Show help

    Default transport uses ~/Library/Application Support/StatNext/stat.sock if present
    and --url is not specified; otherwise falls back to http://127.0.0.1:9108.

    """
    fputs(text, stream)
}

private func defaultSocketPath() -> String {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    return base.appendingPathComponent("StatNext/stat.sock").path
}

private func parseArguments(_ args: [String]) throws -> ParsedCLI? {
    var command: String?
    var urlString: String?
    var socketPath: String?
    var token: String?
    var module: String?
    var metric: String?
    var range: Double?
    var interval: Double?
    var openMetrics = false

    func requireValue(_ flag: String, index: inout Int) throws -> String {
        index += 1
        guard index < args.count else {
            throw CLIError.usage("Missing value for \(flag)")
        }
        return args[index]
    }

    var i = 1
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "-h", "--help":
            printUsage(to: stdout)
            return nil
        case "--url":
            urlString = try requireValue(arg, index: &i)
        case "--socket":
            socketPath = try requireValue(arg, index: &i)
        case "--token":
            token = try requireValue(arg, index: &i)
        case "--module":
            module = try requireValue(arg, index: &i)
        case "--metric":
            metric = try requireValue(arg, index: &i)
        case "--range":
            let raw = try requireValue(arg, index: &i)
            guard let value = Double(raw), value.isFinite, value > 0 else {
                throw CLIError.usage("Invalid --range value: \(raw)")
            }
            range = value
        case "--interval":
            let raw = try requireValue(arg, index: &i)
            guard let value = Double(raw), value.isFinite, value > 0 else {
                throw CLIError.usage("Invalid --interval value: \(raw)")
            }
            interval = value
        case "--openmetrics":
            openMetrics = true
        default:
            if arg.hasPrefix("-") {
                throw CLIError.usage("Unknown option: \(arg)")
            }
            if command == nil {
                command = arg
            } else {
                throw CLIError.usage("Unexpected argument: \(arg)")
            }
        }
        i += 1
    }

    guard let cmd = command else {
        printUsage(to: stderr)
        throw CLIError.usage("Missing command")
    }

    if cmd == "help" {
        printUsage(to: stdout)
        return nil
    }

    let transport: Transport
    if let urlString {
        guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw CLIError.usage("Invalid --url value: \(urlString)")
        }
        transport = .http(baseURL: url)
    } else if let socketPath {
        transport = .unixSocket(path: socketPath)
    } else {
        let candidate = defaultSocketPath()
        if FileManager.default.fileExists(atPath: candidate) {
            transport = .unixSocket(path: candidate)
        } else {
            transport = .http(baseURL: URL(string: "http://127.0.0.1:9108")!)
        }
    }

    return ParsedCLI(
        command: cmd,
        transport: transport,
        token: token,
        module: module,
        metric: metric,
        range: range,
        interval: interval,
        openMetrics: openMetrics
    )
}

// MARK: - POSIX Unix Socket HTTP/1.1 Client

private struct HTTPResponseData {
    let statusCode: Int
    let headers: [String: String]
    let body: Data
}

private enum UnixHTTPClient {
    static func connectSocket(path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw CLIError.transport("socket() failed: \(String(cString: strerror(errno)))")
        }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8CString)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= capacity else {
            close(fd)
            throw CLIError.transport("Socket path too long: \(path)")
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: capacity) { dest in
                pathBytes.withUnsafeBufferPointer { src in
                    if let base = src.baseAddress {
                        memcpy(dest, base, pathBytes.count)
                    }
                }
            }
        }

        let pathOffset = MemoryLayout<sockaddr_un>.offset(of: \sockaddr_un.sun_path) ?? 2
        let addrLen = socklen_t(pathOffset + pathBytes.count)
        addr.sun_len = UInt8(addrLen)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }
        if rc != 0 {
            let err = String(cString: strerror(errno))
            close(fd)
            throw CLIError.transport("Failed to connect to \(path): \(err)")
        }
        return fd
    }

    static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.write(fd, base.advanced(by: sent), raw.count - sent)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw CLIError.transport("write() failed: \(String(cString: strerror(errno)))")
                }
                if n == 0 {
                    throw CLIError.transport("Socket closed during write")
                }
                sent += n
            }
        }
    }

    static func readHeaders(fd: Int32) throws -> (statusCode: Int, headers: [String: String], leftover: Data) {
        var buffer = Data()
        var temp = [UInt8](repeating: 0, count: 4096)
        let delimiter = Data("\r\n\r\n".utf8)

        while true {
            if let range = buffer.range(of: delimiter) {
                let headerBytes = buffer[..<range.lowerBound]
                let leftover = Data(buffer[range.upperBound...])
                guard let headerText = String(data: headerBytes, encoding: .utf8) ?? String(data: headerBytes, encoding: .isoLatin1) else {
                    throw CLIError.transport("Invalid HTTP response headers")
                }
                let lines = headerText.split(separator: "\r\n", omittingEmptySubsequences: false)
                guard let statusLine = lines.first else {
                    throw CLIError.transport("Empty HTTP status line")
                }
                let statusParts = statusLine.split(separator: " ", omittingEmptySubsequences: true)
                guard statusParts.count >= 2, let code = Int(statusParts[1]) else {
                    throw CLIError.transport("Malformed HTTP status line: \(statusLine)")
                }
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    headers[key] = val
                }
                return (code, headers, leftover)
            }

            let n = temp.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!, raw.count)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw CLIError.transport("read() failed: \(String(cString: strerror(errno)))")
            }
            if n == 0 {
                throw CLIError.transport("Unexpected EOF while reading HTTP response headers")
            }
            buffer.append(temp, count: n)
            if buffer.count > 128 * 1024 {
                throw CLIError.transport("HTTP response headers exceeded 128 KiB")
            }
        }
    }

    static func readBody(fd: Int32, headers: [String: String], initial: Data) throws -> Data {
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            return try readChunkedBody(fd: fd, initial: initial)
        }
        if let rawLength = headers["content-length"], let expected = Int(rawLength), expected >= 0 {
            var out = initial
            var temp = [UInt8](repeating: 0, count: 8192)
            while out.count < expected {
                let remaining = expected - out.count
                let n = temp.withUnsafeMutableBytes { raw in
                    Darwin.read(fd, raw.baseAddress!, min(raw.count, remaining))
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    throw CLIError.transport("read() failed: \(String(cString: strerror(errno)))")
                }
                if n == 0 { break }
                out.append(temp, count: n)
            }
            return Data(out.prefix(expected))
        }

        var out = initial
        var temp = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = temp.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!, raw.count)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw CLIError.transport("read() failed: \(String(cString: strerror(errno)))")
            }
            if n == 0 { break }
            out.append(temp, count: n)
        }
        return out
    }

    private static func readChunkedBody(fd: Int32, initial: Data) throws -> Data {
        var buf = initial
        var decoded = Data()
        var temp = [UInt8](repeating: 0, count: 8192)
        let crlf = Data("\r\n".utf8)

        func fillMore() throws -> Bool {
            let n = temp.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!, raw.count)
            }
            if n < 0 {
                if errno == EINTR { return true }
                throw CLIError.transport("read() failed: \(String(cString: strerror(errno)))")
            }
            if n == 0 { return false }
            buf.append(temp, count: n)
            return true
        }

        while true {
            var lineRange = buf.range(of: crlf)
            while lineRange == nil {
                guard try fillMore() else { return decoded }
                lineRange = buf.range(of: crlf)
            }
            let sizeLineData = buf[..<lineRange!.lowerBound]
            buf.removeSubrange(..<lineRange!.upperBound)
            guard let sizeLine = String(data: sizeLineData, encoding: .ascii)?
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespaces),
                  let chunkSize = Int(sizeLine, radix: 16) else {
                throw CLIError.transport("Invalid chunk size in chunked HTTP response")
            }
            if chunkSize == 0 {
                return decoded
            }
            while buf.count < chunkSize + 2 {
                guard try fillMore() else {
                    throw CLIError.transport("Unexpected EOF in chunked HTTP body")
                }
            }
            decoded.append(buf.prefix(chunkSize))
            buf.removeSubrange(..<(chunkSize + 2))
        }
    }

    static func buildRequest(target: String, accept: String?, token: String?, keepAlive: Bool) -> Data {
        var req = "GET \(target) HTTP/1.1\r\n"
        req += "Host: localhost\r\n"
        if let accept {
            req += "Accept: \(accept)\r\n"
        }
        if let token, !token.isEmpty {
            req += "Authorization: Bearer \(token)\r\n"
        }
        req += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n"
        req += "\r\n"
        return Data(req.utf8)
    }

    static func get(path: String, target: String, accept: String?, token: String?) throws -> HTTPResponseData {
        let fd = try connectSocket(path: path)
        defer { close(fd) }
        try writeAll(fd: fd, data: buildRequest(target: target, accept: accept, token: token, keepAlive: false))
        let (status, headers, leftover) = try readHeaders(fd: fd)
        let body = try readBody(fd: fd, headers: headers, initial: leftover)
        return HTTPResponseData(statusCode: status, headers: headers, body: body)
    }

    static func streamSSE(path: String, target: String, token: String?) throws {
        let fd = try connectSocket(path: path)
        defer { close(fd) }
        try writeAll(fd: fd, data: buildRequest(target: target, accept: "text/event-stream", token: token, keepAlive: true))
        let (status, headers, leftover) = try readHeaders(fd: fd)
        guard (200...299).contains(status) else {
            let body = (try? readBody(fd: fd, headers: headers, initial: leftover)) ?? Data()
            throw CLIError.httpStatus(status, String(data: body, encoding: .utf8) ?? "")
        }

        var buffer = leftover
        var temp = [UInt8](repeating: 0, count: 4096)

        func drainLines() {
            while let nl = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[..<nl]
                buffer.removeSubrange(...nl)
                if var line = String(data: lineData, encoding: .utf8) {
                    if line.hasSuffix("\r") { line.removeLast() }
                    if line.hasPrefix("data:") {
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        print(payload)
                        fflush(stdout)
                    }
                }
            }
        }

        drainLines()
        while true {
            let n = temp.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!, raw.count)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw CLIError.transport("read() failed: \(String(cString: strerror(errno)))")
            }
            if n == 0 { break }
            buffer.append(temp, count: n)
            drainLines()
        }
    }
}

// MARK: - TCP HTTP Client (URLSession)

private enum TCPHTTPClient {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    private static let streamSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3600
        config.timeoutIntervalForResource = 0
        return URLSession(configuration: config)
    }()

    static func resolveURL(baseURL: URL, target: String) throws -> URL {
        var base = baseURL.absoluteString
        while base.hasSuffix("/") {
            base.removeLast()
        }
        guard let url = URL(string: base + target) else {
            throw CLIError.usage("Could not construct request URL from \(base)\(target)")
        }
        return url
    }

    static func get(baseURL: URL, target: String, accept: String?, token: String?) throws -> HTTPResponseData {
        let url = try resolveURL(baseURL: baseURL, target: target)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if let accept {
            request.setValue(accept, forHTTPHeaderField: "Accept")
        }
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        final class ResultBox: @unchecked Sendable {
            var data: Data?
            var response: URLResponse?
            var error: Error?
        }

        let box = ResultBox()
        let sem = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, response, error in
            box.data = data
            box.response = response
            box.error = error
            sem.signal()
        }.resume()
        sem.wait()

        if let error = box.error {
            throw CLIError.transport(error.localizedDescription)
        }
        guard let http = box.response as? HTTPURLResponse else {
            throw CLIError.transport("Non-HTTP response received")
        }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            headers[String(describing: k).lowercased()] = String(describing: v)
        }
        return HTTPResponseData(statusCode: http.statusCode, headers: headers, body: box.data ?? Data())
    }

    static func streamSSE(baseURL: URL, target: String, token: String?) throws {
        let url = try resolveURL(baseURL: baseURL, target: target)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        final class ErrorBox: @unchecked Sendable {
            var error: Error?
        }

        let box = ErrorBox()
        let sem = DispatchSemaphore(value: 0)
        Task {
            do {
                let (bytes, response) = try await streamSession.bytes(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw CLIError.transport("Non-HTTP response received")
                }
                guard (200...299).contains(http.statusCode) else {
                    var errorBody = Data()
                    for try await byte in bytes {
                        errorBody.append(byte)
                        if errorBody.count > 4096 { break }
                    }
                    throw CLIError.httpStatus(http.statusCode, String(data: errorBody, encoding: .utf8) ?? "")
                }
                for try await line in bytes.lines {
                    if line.hasPrefix("data:") {
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        print(payload)
                        fflush(stdout)
                    }
                }
            } catch {
                box.error = error
            }
            sem.signal()
        }
        sem.wait()

        if let error = box.error {
            throw error
        }
    }
}

// MARK: - Helpers & Command Dispatch

private func performGET(cli: ParsedCLI, target: String, accept: String? = nil) throws -> Data {
    let response: HTTPResponseData
    switch cli.transport {
    case .unixSocket(let path):
        response = try UnixHTTPClient.get(path: path, target: target, accept: accept, token: cli.token)
    case .http(let baseURL):
        response = try TCPHTTPClient.get(baseURL: baseURL, target: target, accept: accept, token: cli.token)
    }

    guard (200...299).contains(response.statusCode) else {
        throw CLIError.httpStatus(response.statusCode, String(data: response.body, encoding: .utf8) ?? "")
    }
    return response.body
}

private func writeStdout(_ data: Data) {
    if !data.isEmpty {
        data.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                _ = fwrite(base, 1, raw.count, stdout)
            }
        }
        if data.last != 0x0A {
            fputc(0x0A, stdout)
        }
        fflush(stdout)
    }
}

private func encodePathSegment(_ value: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "/?#")
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
}

private func run(cli: ParsedCLI) throws {
    switch cli.command {
    case "health":
        let data = try performGET(cli: cli, target: "/v1/health")
        writeStdout(data)

    case "snapshot":
        let target: String
        if let module = cli.module, !module.isEmpty {
            target = "/v1/modules/\(encodePathSegment(module))"
        } else {
            target = "/v1/snapshot"
        }
        let data = try performGET(cli: cli, target: target)
        writeStdout(data)

    case "metrics":
        let accept = cli.openMetrics
            ? "application/openmetrics-text; version=1.0.0; charset=utf-8"
            : "text/plain; version=0.0.4; charset=utf-8"
        let data = try performGET(cli: cli, target: "/metrics", accept: accept)
        writeStdout(data)

    case "otlp":
        let data = try performGET(cli: cli, target: "/v1/otlp/metrics")
        writeStdout(data)

    case "openapi":
        let data = try performGET(cli: cli, target: "/openapi.json")
        writeStdout(data)

    case "history":
        guard let module = cli.module, !module.isEmpty else {
            throw CLIError.usage("history requires --module <id>")
        }
        guard let metric = cli.metric, !metric.isEmpty else {
            throw CLIError.usage("history requires --metric <key>")
        }
        var components = URLComponents()
        components.path = "/v1/history"
        var items = [
            URLQueryItem(name: "module", value: module),
            URLQueryItem(name: "metric", value: metric),
        ]
        if let range = cli.range {
            items.append(URLQueryItem(name: "range", value: String(range)))
        }
        components.queryItems = items
        guard let target = components.string else {
            throw CLIError.usage("Could not encode history query")
        }
        let data = try performGET(cli: cli, target: target)
        writeStdout(data)

    case "watch":
        if let interval = cli.interval {
            while true {
                let data = try performGET(cli: cli, target: "/v1/snapshot")
                writeStdout(data)
                Thread.sleep(forTimeInterval: interval)
            }
        } else {
            switch cli.transport {
            case .unixSocket(let path):
                try UnixHTTPClient.streamSSE(path: path, target: "/v1/stream", token: cli.token)
            case .http(let baseURL):
                try TCPHTTPClient.streamSSE(baseURL: baseURL, target: "/v1/stream", token: cli.token)
            }
        }

    default:
        printUsage(to: stderr)
        throw CLIError.usage("Unknown command: \(cli.command)")
    }
}

do {
    if let cli = try parseArguments(CommandLine.arguments) {
        try run(cli: cli)
    }
} catch let error as CLIError {
    fputs("error: \(error.localizedDescription)\n", stderr)
    if case .usage = error {
        exit(2)
    }
    exit(1)
} catch {
    fputs("error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
