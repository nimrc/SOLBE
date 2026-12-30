import Foundation

/// Unguessable, short-lived paths for moving photos outside MCP messages, where base64 of a RAW file
/// would not fit. The path is the credential, so an agent never has to see the bearer token.
public actor FileTickets {
    public typealias UploadHandler = @Sendable (URL) async throws -> String

    struct Upload {
        let destination: URL
        let handler: UploadHandler
        let expires: ContinuousClock.Instant
    }

    private struct Download {
        let file: URL
        let expires: ContinuousClock.Instant
    }

    private let lifetime: Duration
    private var uploads: [String: Upload] = [:]
    private var downloads: [String: Download] = [:]

    public init(lifetime: Duration = .seconds(600)) {
        self.lifetime = lifetime
    }

    /// A path that accepts one PUT. The body is written to `destination` and then passed to `handler`,
    /// which owns the file and returns the response text.
    public func uploadPath(to destination: URL, handler: @escaping UploadHandler) -> String {
        purge()
        let id = Self.makeID()
        uploads[id] = Upload(destination: destination, handler: handler, expires: .now + lifetime)
        return "/upload/\(id)"
    }

    /// A path that serves `file` until the ticket expires.
    public func downloadPath(for file: URL) -> String {
        purge()
        let id = Self.makeID()
        downloads[id] = Download(file: file, expires: .now + lifetime)
        return "/download/\(id)/\(file.lastPathComponent)"
    }

    func redeemUpload(_ id: String) -> Upload? {
        purge()
        return uploads.removeValue(forKey: id)
    }

    func download(_ id: String) -> URL? {
        purge()
        return downloads[id]?.file
    }

    private func purge() {
        let now = ContinuousClock.now
        uploads = uploads.filter { $0.value.expires > now }
        downloads = downloads.filter { $0.value.expires > now }
    }

    private static func makeID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }
}
