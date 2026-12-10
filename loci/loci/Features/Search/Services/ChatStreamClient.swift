import Connect
import Foundation
import LociConnectProto

/// ChatService.StreamChat as an `AsyncThrowingStream` of events.
///
/// Like web's `streamChatEvents` (loci-client/src/lib/streaming/chatStream.ts):
/// if the stream fails as Unauthenticated before any event arrives, the token
/// is refreshed once and the stream reopened. Other failures end the stream
/// by throwing an `APIError`; a trip-edit-capable stream may also throw a
/// `TripStreamError` or a `SearchLimitError` (`streamError`).
nonisolated struct ChatStreamClient: Sendable {
  var client: any Loci_Chat_ChatServiceClientInterface = Loci_Chat_ChatServiceClient(client: ConnectTransport.shared.protocolClient)
  var tokens: AuthTokenProvider = .shared

  func events(_ request: Loci_Chat_ChatRequest) -> AsyncThrowingStream<Loci_Chat_StreamEvent, Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          var retried = false
          while true {
            let outcome = try await run(request, into: continuation)
            if outcome == .unauthenticatedBeforeFirstEvent, !retried, await tokens.refresh() != nil {
              retried = true
              continue
            }
            if outcome == .unauthenticatedBeforeFirstEvent { throw APIError.unauthorized(nil) }
            break
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// What this app can render, sent on every stream. Without "multi-city" the
  /// server keeps free text naming several cities to one (chat_handler.go featuresHeader).
  nonisolated static let features: [String: [String]] = ["Loci-Features": ["multi-city"]]

  private enum Outcome { case finished, unauthenticatedBeforeFirstEvent }

  private func run(
    _ request: Loci_Chat_ChatRequest,
    into continuation: AsyncThrowingStream<Loci_Chat_StreamEvent, Error>.Continuation
  ) async throws -> Outcome {
    let stream = client.streamChat(headers: Self.features)
    try stream.send(request)
    var sawEvent = false
    return try await withTaskCancellationHandler {
      for await result in stream.results() {
        switch result {
        case .headers: continue
        case .message(let event):
          sawEvent = true
          continuation.yield(event)
        case let .complete(code, error, trailers):
          if code == .ok { return .finished }
          if code == .unauthenticated, !sawEvent { return .unauthenticatedBeforeFirstEvent }
          if code == .canceled { throw CancellationError() }
          throw Self.streamError(code: code, error: error, trailers: trailers, capable: request.capabilities.contains(.tripEdit))
        }
      }
      return .finished
    } onCancel: {
      stream.cancel()
    }
  }
}

/// What a trip-edit-capable stream can end with besides today's errors.
nonisolated enum TripStreamError: Error, Equatable, Sendable {
  /// The server is still on the last message of this session.
  case inFlight(String)
  /// Today's AI edits are used up.
  case editLimit(String)

  /// From the Connect code and the quota header, never from message text. Nil for anything else.
  init?(_ error: ConnectError) {
    switch error.code {
    case .aborted:
      self = .inFlight(TripEditCopy.server(error.message, else: TripEditCopy.aborted))
    case .resourceExhausted where QuotaReason.of(error) == QuotaReason.editDaily:
      self = .editLimit(TripEditCopy.server(error.message, else: TripEditCopy.editLimitFallback))
    default:
      return nil
    }
  }
}

/// A trip-edit-capable stream refused for the search quota (free searches, fair use), read from
/// the code and the header. It stays a search's failure: the page's rail links the plans, and a
/// turn notice's Try again or Search instead would only hit the limit again.
nonisolated struct SearchLimitError: Error, Equatable, Sendable, LocalizedError {
  let message: String

  var errorDescription: String? { message }
}

/// Its own words wherever `userMessage` reads it, as an `APIError` gives them.
nonisolated extension TripStreamError: LocalizedError {
  var errorDescription: String? {
    switch self {
    case .inFlight(let message), .editLimit(let message): message
    }
  }
}

nonisolated extension ChatStreamClient {
  /// What a stream that ended with a non-ok code throws. connect-swift hands a
  /// stream error's metadata over as trailers, so both are merged (keys lowercased).
  static func streamError(code: Code, error: Error?, trailers: Trailers?, capable: Bool) -> Error {
    let original = error as? ConnectError
    var metadata: [String: [String]] = [:]
    for (key, values) in (original?.metadata ?? [:]).merging(trailers ?? [:], uniquingKeysWith: { $0 + $1 }) {
      metadata[key.lowercased(), default: []] += values
    }
    let merged = ConnectError(
      code: code,
      message: original?.message,
      exception: original?.exception ?? error,
      details: original?.details ?? [],
      metadata: metadata
    )
    if capable, let typed = TripStreamError(merged) { return typed }
    let mapped = APIError(connect: merged, fallback: "The search stopped.")
    if capable, code == .resourceExhausted, let reason = QuotaReason.of(merged), QuotaReason.search.contains(reason),
      case .custom(let message) = mapped
    {
      return SearchLimitError(message: message)
    }
    return mapped
  }
}
