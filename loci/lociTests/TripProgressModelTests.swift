import Connect
import Foundation
import LociConnectProto
import SwiftProtobuf
import Testing

@testable import loci

/// GetTripProgress and MarkSeenStops as the model calls them: each call is
/// logged, and answers with what it is told.
@MainActor private final class ProgressServer {
  var calls: [String] = []
  var failure: TripRPCError?
  var get = Loci_Gamification_GetTripProgressResponse()
  var marked: [String] = []
  /// Every GetTripProgress waits here while it is held.
  let gate = Gate()

  var client: TripProgressClient {
    let gate = gate
    return TripProgressClient(
      get: { id throws(TripRPCError) in
        await gate.pass()
        return try await self.answerGet(id)
      },
      markSeen: { id, stops throws(TripRPCError) in try await self.answerMark(id, stops) },
      completeDay: { _, _ throws(TripRPCError) in Loci_Gamification_CompleteTripDayResponse() }
    )
  }

  private func answerGet(_ id: String) throws(TripRPCError) -> Loci_Gamification_GetTripProgressResponse {
    calls.append("get:\(id)")
    if Task.isCancelled { throw TripRPCError(code: .canceled, message: "") }
    if let failure { throw failure }
    return get
  }

  private func answerMark(_ id: String, _ stops: [String]) throws(TripRPCError) -> Loci_Gamification_MarkSeenStopsResponse {
    calls.append("mark:\(id):\(stops.joined(separator: ","))")
    if let failure { throw failure }
    return TripProgressModelTests.response(marked: marked)
  }
}

@MainActor struct TripProgressModelTests {
  private static let mar2026 = Date(timeIntervalSince1970: 1_772_668_800)  // 5 Mar 2026, UTC

  static func response(marked: [String]) -> Loci_Gamification_MarkSeenStopsResponse {
    var response = Loci_Gamification_MarkSeenStopsResponse()
    response.markedStopIds = marked
    return response
  }

  private final class Count {
    var value = 0
  }

  private func server(failing failure: TripRPCError? = nil, marked: [String] = ["b", "c"]) -> ProgressServer {
    let server = ProgressServer()
    server.failure = failure
    server.marked = marked
    var dated = Loci_Gamification_SeenStop()
    dated.stopID = "b"
    dated.visitedAt = .init(date: Self.mar2026)
    var undated = Loci_Gamification_SeenStop()
    undated.stopID = "c"
    var earned = Loci_Achievement_AchievementSummary()
    earned.title = "Unfinished Business"
    server.get.seenBefore = [dated, undated]
    server.get.earned = [earned]
    return server
  }

  private func model(_ server: ProgressServer, switchOn: Bool = true, notedOff: Count = Count()) -> TripProgressModel {
    TripProgressModel(tripID: "t1", client: server.client, switchOn: { switchOn }, noteOff: { notedOff.value += 1 })
  }

  @Test func nothingIsAskedForAMemberOrWithTheSwitchOff() async {
    let server = server()
    let off = model(server, switchOn: false)
    await off.load(isOwner: true)
    #expect(await off.markSeen(["b"]) == .off)
    await model(server).load(isOwner: false)
    #expect(server.calls.isEmpty)
  }

  @Test func readsWhatWasSeenBeforeAndWhatTheTripEarned() async {
    let server = server()
    let model = model(server)
    await model.load(isOwner: true)
    #expect(model.seenBefore["b"] == .some(Self.mar2026))
    // A stop the server gave no date for is still one seen before.
    #expect(model.seenBefore.keys.contains("c"))
    #expect(model.seenBefore["c"] == .some(Date?.none))
    #expect(model.earned.map(\.title) == ["Unfinished Business"])
    await model.load(isOwner: true)
    #expect(server.calls.count == 1)
    model.invalidate()
    await model.load(isOwner: true)
    #expect(server.calls.count == 2)
  }

  @Test func aFailedReadAndOneATickOvertookAreAskedAgain() async {
    let server = server(failing: TripRPCError(code: .unavailable, message: "offline"))
    let model = model(server)
    await model.load(isOwner: true)
    #expect(model.seenBefore.isEmpty && model.earned.isEmpty)
    server.failure = nil
    await model.load(isOwner: true)
    #expect(server.calls.count == 2)
    #expect(model.earned.count == 1)

    // A tick while the read is on its way: its answer is not the last word.
    model.invalidate()
    await server.gate.hold()
    let reading = Task { await model.load(isOwner: true) }
    await server.gate.arrived(3)  // the two reads above, then this one
    model.invalidate()
    await server.gate.open()
    _ = await reading.value
    await model.load(isOwner: true)
    #expect(server.calls.count == 4)
  }

  @Test func aSecondCallerWaitsForTheReadOnItsWayAndACancelledOneDoesNotEndIt() async {
    let server = server()
    let model = model(server)
    await server.gate.hold()
    let first = Task { _ = await model.load(isOwner: true) }
    await server.gate.arrived(1)
    let second = Task {
      _ = await model.load(isOwner: true)
      return model.earned.count
    }
    for _ in 0..<20 { await Task.yield() }
    first.cancel()
    await server.gate.open()
    await first.value
    #expect(await second.value == 1)
    #expect(server.calls.count == 1)
  }

  /// What Overview keys its read on: it moves with `invalidate()`, and tells whoever watches.
  @Test func invalidatingIsPublishedAndAReadIsNot() async {
    let read = model(server())
    await confirmation(expectedCount: 0) { told in
      withObservationTracking { _ = read.generation } onChange: { told() }
      await read.load(isOwner: true)
    }
    let ticked = model(server())
    await confirmation { told in
      withObservationTracking { _ = ticked.generation } onChange: { told() }
      ticked.invalidate()
    }
  }

  @Test func unimplementedSwitchesTheFeatureOff() async {
    let notedOff = Count()
    let server = server(failing: TripRPCError(code: .unimplemented, message: ""))
    let model = model(server, notedOff: notedOff)
    await model.load(isOwner: true)
    #expect(notedOff.value == 1)
    #expect(model.seenBefore.isEmpty && model.earned.isEmpty)
  }

  @Test func markSeenAnswersWhatTheServerMarked() async {
    let marking = server()
    let model = model(marking)
    #expect(await model.markSeen(["b", "c", "d"]) == .marked(Self.response(marked: ["b", "c"])))
    #expect(!model.isMarking)
    // Marked, so what was seen before is read again.
    #expect(marking.calls == ["mark:t1:b,c,d", "get:t1"])
    let none = server(marked: [])
    #expect(await self.model(none).markSeen(["b"]) == .none)
    #expect(none.calls == ["mark:t1:b", "get:t1"])
    #expect(await self.model(server(failing: TripRPCError(code: .internalError, message: ""))).markSeen(["b"]) == .failed)
    let notedOff = Count()
    let off = self.model(server(failing: TripRPCError(code: .unimplemented, message: "")), notedOff: notedOff)
    #expect(await off.markSeen(["b"]) == .off)
    #expect(notedOff.value == 1)
    #expect(TripProgressClient.markSeenRequest(tripID: "t", stopIDs: ["b"], timezone: "Europe/Lisbon").timezone == "Europe/Lisbon")
    #expect(TripProgressClient.markSeenRequest(tripID: "t", stopIDs: ["b"]).stopIds == ["b"])
  }
}
