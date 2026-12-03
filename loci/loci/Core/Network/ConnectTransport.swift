import Connect
import Foundation

/// The app's Connect clients. `protocolClient` authenticates every call through
/// `AuthInterceptor`; `makeBareClient()` has no interceptors and exists for the
/// token refresh itself.
public nonisolated final class ConnectTransport: Sendable {
  public static let shared = ConnectTransport()

  public let baseURL: URL
  public let protocolClient: ProtocolClientInterface

  public init(baseURL: URL? = nil) {
    let resolved = baseURL ?? Self.configuredBaseURL
    self.baseURL = resolved
    self.protocolClient = ProtocolClient(
      httpClient: URLSessionHTTPClient(),
      config: ProtocolClientConfig(
        host: resolved.absoluteString,
        networkProtocol: .connect,
        codec: JSONCodec(),
        interceptors: [InterceptorFactory { AuthInterceptor(config: $0) }]
      )
    )
  }

  static func makeBareClient(baseURL: URL? = nil) -> ProtocolClientInterface {
    ProtocolClient(
      httpClient: URLSessionHTTPClient(),
      config: ProtocolClientConfig(
        host: (baseURL ?? configuredBaseURL).absoluteString,
        networkProtocol: .connect,
        codec: JSONCodec()
      )
    )
  }

  /// Where the MCP server lives: the API host plus `/mcp` (web: lib/mcp-endpoint.ts).
  public var mcpEndpoint: URL { baseURL.appending(path: "mcp") }

  private static var configuredBaseURL: URL {
    if ServerlessRun.isActive() { return ServerlessRun.url }
    return URL(string: AppConfig.shared.connectBaseURL) ?? URL(string: "http://localhost:8000")!
  }
}

/// Unit tests and design previews bring their own data. Whatever they leave
/// unfaked must fail on the phone instead of reaching the real server, which
/// is what the Beta scheme CI tests with is set up for.
nonisolated enum ServerlessRun {
  /// The discard port of this phone: nothing listens, so a call fails at once.
  static let url = URL(string: "http://127.0.0.1:9")!

  static func isActive(
    arguments: [String] = ProcessInfo.processInfo.arguments,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Bool {
    environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil || arguments.contains("-designPreview")
  }
}
