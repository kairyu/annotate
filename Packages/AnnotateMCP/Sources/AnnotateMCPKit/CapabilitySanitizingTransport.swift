import Foundation
import Logging
import MCP

/// Rewrites client `initialize` requests so swift-sdk 0.12.1 can decode them.
///
/// The spec types `ClientCapabilities.experimental` as an object of objects, but
/// swift-sdk 0.12.1 declares it `[String: String]`. Any object-valued entry, such as
/// the `io.modelcontextprotocol/ui` entry MCPHub sends, makes the whole `initialize`
/// fail with "The data couldn't be read because it isn't in the correct format."
/// (modelcontextprotocol/swift-sdk#287, fixed in 1.0.0, which requires macOS 15).
///
/// Annotate never reads client capabilities, so dropping the entries the SDK cannot
/// decode loses nothing. Every other message passes through byte for byte.
public actor CapabilitySanitizingTransport<Inner: Transport>: Transport {
    private let inner: Inner
    public nonisolated let logger: Logger

    public init(wrapping inner: Inner, logger: Logger) {
        self.inner = inner
        self.logger = logger
    }

    public func connect() async throws { try await inner.connect() }
    public func disconnect() async { await inner.disconnect() }
    public func send(_ data: Data) async throws { try await inner.send(data) }

    public func receive() -> AsyncThrowingStream<Data, Swift.Error> {
        let upstream = inner
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await message in await upstream.receive() {
                        continuation.yield(Self.sanitized(message))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Returns `message` with non-string `params.capabilities.experimental` entries
    /// removed when it is an `initialize` request; otherwise returns it unchanged.
    public static func sanitized(_ message: Data) -> Data {
        guard
            var request = try? JSONSerialization.jsonObject(with: message) as? [String: Any],
            request["method"] as? String == "initialize",
            var params = request["params"] as? [String: Any],
            var capabilities = params["capabilities"] as? [String: Any],
            let experimental = capabilities["experimental"] as? [String: Any]
        else { return message }

        let decodable = experimental.filter { $0.value is String }
        guard decodable.count != experimental.count else { return message }

        capabilities["experimental"] = decodable.isEmpty ? nil : decodable
        params["capabilities"] = capabilities
        request["params"] = params
        return (try? JSONSerialization.data(withJSONObject: request)) ?? message
    }
}
