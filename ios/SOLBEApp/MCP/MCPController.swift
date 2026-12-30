import Foundation
import LANMCPServer
import MCP
import Observation
import SwiftUI
import UIKit

/// Owns the LAN MCP server: runs it while the switch is on and the app is in the foreground.
@MainActor
@Observable
final class MCPController {
    static let port: UInt16 = 8765

    private enum Keys {
        static let enabled = "mcp.enabled"
        static let token = "mcp.token"
    }

    var isEnabled = UserDefaults.standard.bool(forKey: Keys.enabled) {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            update()
        }
    }
    private(set) var address: String?
    private(set) var errorMessage: String?
    let token: String

    @ObservationIgnored private let viewModel: EditorViewModel
    @ObservationIgnored private var isForeground = false
    @ObservationIgnored private var serverTask: Task<Void, Never>?

    init(viewModel: EditorViewModel) {
        self.viewModel = viewModel
        if let saved = UserDefaults.standard.string(forKey: Keys.token) {
            token = saved
        } else {
            token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            UserDefaults.standard.set(token, forKey: Keys.token)
        }
    }

    var endpoint: String? { address.map { "http://\($0):\(Self.port)/mcp" } }

    var setupCommand: String? {
        endpoint.map { "claude mcp add --transport http solbe \($0) --header \"Authorization: Bearer \(token)\"" }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        // `.inactive` covers permission prompts and Control Center; the server keeps running there.
        if phase == .background { isForeground = false }
        if phase == .active { isForeground = true }
        update()
    }

    private func update() {
        address = Self.wifiAddress()
        let shouldRun = isEnabled && isForeground
        guard shouldRun != (serverTask != nil) else { return }
        // A locked phone suspends the app and drops every client.
        UIApplication.shared.isIdleTimerDisabled = shouldRun
        if shouldRun {
            serverTask = Task { [weak self] in await self?.serve() }
        } else {
            serverTask?.cancel()
            serverTask = nil
            errorMessage = nil
        }
    }

    private func serve() async {
        while !Task.isCancelled {
            let tickets = FileTickets()
            let mcp = await MCPTools(viewModel: viewModel, tickets: tickets).makeServer()
            let server = LANMCPServer(server: mcp, tickets: tickets, port: Self.port, token: token)
            errorMessage = nil
            do {
                try await server.run()
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let interface = entry?.pointee, String(cString: interface.ifa_name) == "en0",
                  let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            return String(cString: host)
        }
        return nil
    }
}
