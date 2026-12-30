import CryptoKit
import FlyingFox
import FlyingSocks
import Foundation
import MCP

/// Serves an MCP server at `/mcp` on every network interface, behind a bearer token.
///
/// The stateless transport answers both protocol eras, so there are no sessions to lose when iOS
/// suspends the app and closes the listening socket.
public actor LANMCPServer {
    static let maxMessageBytes = 4 << 20
    static let maxUploadBytes = 512 << 20
    /// FlyingFox ends a request after this long, and a full-resolution export can take minutes.
    private static let requestTimeout: TimeInterval = 900

    private let http: FlyingFox.HTTPServer
    private let mcp: MCP.Server
    private let tickets: FileTickets
    private let tokenDigest: SHA256.Digest
    // The token already stops DNS rebinding, and the phone's address is not known in advance,
    // so there is no Origin/Host check.
    private let transport = StatelessHTTPServerTransport(validators: [
        AcceptHeaderValidator(mode: .requiresJSON),
        ContentTypeValidator(),
        ProtocolVersionValidator(),
    ])

    public init(server: MCP.Server, tickets: FileTickets, port: UInt16, token: String) {
        self.mcp = server
        self.tickets = tickets
        self.tokenDigest = SHA256.hash(data: Data("Bearer \(token)".utf8))
        self.http = FlyingFox.HTTPServer(address: .inet(port: port), timeout: Self.requestTimeout, logger: .disabled)
    }

    /// Runs until the task is cancelled, or throws when the socket fails or iOS closes it.
    public func run() async throws {
        await http.appendRoute("/mcp") { [self] in await handleMCP($0) }
        await http.appendRoute("PUT /upload/:id") { [self] in try await handleUpload($0) }
        await http.appendRoute("GET /download/:id/*") { [self] in try await handleDownload($0) }
        try await mcp.start(transport: transport)
        do {
            try await http.run()
        } catch {
            await mcp.stop()
            throw error
        }
        await mcp.stop()
    }

    /// The bound port, once the server is listening.
    public func listeningPort() async throws -> UInt16 {
        try await http.waitUntilListening()
        guard case .ip4(_, let port)? = await http.listeningAddress else { throw SocketError.disconnected }
        return port
    }

    // MARK: - Routes

    private nonisolated func handleMCP(_ request: FlyingFox.HTTPRequest) async -> FlyingFox.HTTPResponse {
        guard SHA256.hash(data: Data((request.headers[.authorization] ?? "").utf8)) == tokenDigest else {
            return Self.text("Unauthorized", .unauthorized, headers: [HTTPHeader("WWW-Authenticate"): "Bearer"])
        }
        var body = Data()
        do {
            for try await chunk in request.bodySequence {
                body.append(chunk)
                guard body.count <= Self.maxMessageBytes else { return Self.text("Message too large", .payloadTooLarge) }
            }
        } catch {
            return Self.text("Could not read the request body", .badRequest)
        }
        let fields = request.headers.map { (name: $0.key.rawValue, value: $0.value) }
        let response = await transport.handleRequest(MCP.HTTPRequest(
            method: request.method.rawValue, headerFields: fields, body: body.isEmpty ? nil : body, path: request.path
        ))
        var headers = HTTPHeaders()
        for (name, value) in response.headers { headers[HTTPHeader(name)] = value }
        let status = HTTPStatusCode(
            response.statusCode, phrase: HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
        )
        switch response.body {
        case .empty: return .init(statusCode: status, headers: headers)
        case .data(let data): return .init(statusCode: status, headers: headers, body: data)
        case .stream(let events):
            return .init(statusCode: status, headers: headers, body: HTTPBodySequence(from: EventBytes(events: events)))
        }
    }

    private nonisolated func handleUpload(_ request: FlyingFox.HTTPRequest) async throws -> FlyingFox.HTTPResponse {
        guard let id = request.routeParameters["id"], let ticket = await tickets.redeemUpload(id) else {
            return Self.text("Unknown or used upload URL", .notFound)
        }
        do {
            guard try await Self.save(request.bodySequence, to: ticket.destination) else {
                try? FileManager.default.removeItem(at: ticket.destination)
                return Self.text("File too large", .payloadTooLarge)
            }
        } catch {
            try? FileManager.default.removeItem(at: ticket.destination)
            throw error
        }
        do {
            return Self.text(try await ticket.handler(ticket.destination), .ok)
        } catch {
            return Self.text(error.localizedDescription, .badRequest)
        }
    }

    private nonisolated func handleDownload(_ request: FlyingFox.HTTPRequest) async throws -> FlyingFox.HTTPResponse {
        guard let id = request.routeParameters["id"], let file = await tickets.download(id),
              FileManager.default.fileExists(atPath: file.path) else {
            return Self.text("Unknown or expired download URL", .notFound)
        }
        return .init(statusCode: .ok, headers: [.contentType: "application/octet-stream"],
                     body: try HTTPBodySequence(file: file, suggestedBufferSize: 1 << 16))
    }

    /// Streams the body to disk; false when it exceeds `maxUploadBytes`.
    private static func save(_ body: HTTPBodySequence, to url: URL) async throws -> Bool {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var total = 0
        for try await chunk in body {
            total += chunk.count
            guard total <= maxUploadBytes else { return false }
            try handle.write(contentsOf: chunk)
        }
        return true
    }

    private static func text(
        _ message: String, _ status: HTTPStatusCode, headers: HTTPHeaders = [:]
    ) -> FlyingFox.HTTPResponse {
        var headers = headers
        headers[.contentType] = "text/plain; charset=utf-8"
        return .init(statusCode: status, headers: headers, body: Data((message + "\n").utf8))
    }
}

/// Adapts the transport's server-sent events to the byte sequence FlyingFox streams from.
private struct EventBytes: AsyncBufferedSequence {
    typealias Element = UInt8
    let events: AsyncThrowingStream<Data, any Error>

    func makeAsyncIterator() -> Iterator { Iterator(events: events.makeAsyncIterator()) }

    struct Iterator: AsyncBufferedIteratorProtocol {
        var events: AsyncThrowingStream<Data, any Error>.Iterator
        var pending = Data()

        mutating func next() async throws -> UInt8? {
            try await nextBuffer(suggested: 1)?.first
        }

        mutating func nextBuffer(suggested count: Int) async throws -> Data? {
            while pending.isEmpty {
                guard let event = try await events.next(isolation: #isolation) else { return nil }
                pending = event
            }
            defer { pending = Data(pending.dropFirst(count)) }
            return Data(pending.prefix(count))
        }
    }
}
