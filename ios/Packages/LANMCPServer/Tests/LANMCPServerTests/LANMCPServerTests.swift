import Foundation
import MCP
import Testing
@testable import LANMCPServer

@Suite struct LANMCPServerTests {
    /// Runs a server with an `echo` tool on a free port for the duration of `body`.
    private func withServer(
        tickets: FileTickets = FileTickets(), _ body: (URL) async throws -> Void
    ) async throws {
        let mcp = Server(name: "test", version: "1")
        let schema: Value = ["type": "object", "properties": ["text": ["type": "string"]]]
        await mcp.addTool(Tool(name: "echo", description: "Echo", inputSchema: schema)) { arguments, _ in
            .text(arguments["text"]?.stringValue ?? "")
        }
        let server = LANMCPServer(server: mcp, tickets: tickets, port: 0, token: "secret")
        let task = Task { try await server.run() }
        defer { task.cancel() }
        try await body(URL(string: "http://127.0.0.1:\(try await server.listeningPort())")!)
    }

    private func status(_ request: URLRequest, body: Data? = nil) async throws -> (Int, Data) {
        let (data, response) = body == nil
            ? try await URLSession.shared.data(for: request)
            : try await URLSession.shared.upload(for: request, from: body!)
        return ((response as! HTTPURLResponse).statusCode, data)
    }

    @Test(arguments: [nil, "Bearer wrong", "secret"])
    func rejectsBadToken(authorization: String?) async throws {
        try await withServer { base in
            var request = URLRequest(url: base.appending(path: "mcp"))
            request.httpMethod = "POST"
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
            let (code, _) = try await status(request, body: Data("{}".utf8))
            #expect(code == 401)
        }
    }

    @Test(arguments: [Client.Configuration.handshake, .default])
    func servesBothProtocolEras(configuration: Client.Configuration) async throws {
        try await withServer { base in
            let transport = HTTPClientTransport(endpoint: base.appending(path: "mcp"), requestModifier: {
                $0.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
            })
            let client = Client(name: "test", version: "1", configuration: configuration)
            try await client.connect(transport: transport)
            let tools = try await client.listTools().tools
            #expect(tools.map(\.name) == ["echo"])
            let result = try await client.callTool(name: "echo", arguments: ["text": "你好"])
            #expect(result.content == [.text("你好")])
            await client.disconnect()
        }
    }

    @Test func uploadsOnceThenDownloads() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "photo.dng")
        let payload = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let tickets = FileTickets()
        try await withServer(tickets: tickets) { base in
            var put = URLRequest(url: base.appending(path: await tickets.uploadPath(to: file) { _ in "imported" }))
            put.httpMethod = "PUT"
            let (code, reply) = try await status(put, body: payload)
            #expect(code == 200)
            #expect(String(decoding: reply, as: UTF8.self) == "imported\n")
            let saved = try Data(contentsOf: file)
            #expect(saved == payload)
            let (reused, _) = try await status(put, body: payload)
            #expect(reused == 404)

            let get = URLRequest(url: base.appending(path: await tickets.downloadPath(for: file)))
            let (getCode, downloaded) = try await status(get)
            #expect(getCode == 200)
            #expect(downloaded == payload)
            let (unknown, _) = try await status(URLRequest(url: base.appending(path: "download/nope/photo.dng")))
            #expect(unknown == 404)
        }
    }

    @Test func ticketsExpire() async throws {
        let tickets = FileTickets(lifetime: .zero)
        let path = await tickets.downloadPath(for: URL(filePath: "/dev/null"))
        #expect(await tickets.download(path.split(separator: "/").map(String.init)[1]) == nil)
    }
}
