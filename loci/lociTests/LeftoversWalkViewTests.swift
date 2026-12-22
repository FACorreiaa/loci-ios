import CoreLocation
import Foundation
import LociConnectProto
import SwiftUI
import Testing
import UIKit

@testable import loci

/// The walk screen over what is left: which walk runs behind it.
@MainActor @Suite(.serialized) struct LeftoversWalkViewTests {
  private typealias Trips = LeftoverRig

  /// Phase of the walk at the moment the next city's opening asks where the phone is.
  @MainActor private final class Seen {
    var phases: [StopWalk.Phase] = []
    var walk: StopWalk?

    func note() { if let walk { phases.append(walk.phase) } }
  }

  private func screen(_ rig: LeftoverRig, on walk: StopWalk) -> LeftoversWalkView {
    LeftoversWalkView(store: rig.store, city: nil, fix: { LiveDayFixtures.baixa }, progressOn: { true }, accountID: { "me" }, stopWalk: walk)
  }

  private func show(_ view: some View) throws -> UIWindow {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(rootView: NavigationStack { view })
    window.isHidden = false
    return window
  }

  // MARK: One walk

  @Test func anotherCityEndsTheRunningWalkBeforeItOpens() async throws {
    let seen = Seen()
    let rig = LeftoverRig(Trips.iberia(), onFix: { seen.note() })
    try await rig.startWalking()
    #expect(rig.stopWalk.phase == .walking)
    seen.walk = rig.stopWalk
    await rig.walk.show(city: "porto", on: rig.stopWalk)
    #expect(seen.phases == [.idle])
    #expect(rig.walk.cityKey == "porto")
    #expect(rig.day?.stops.map(\.id) == ["d", "e"])
  }

  @Test func pickUpAgainGoesBackToTheWalkUnderWay() async throws {
    let rig = LeftoverRig(Trips.iberia())
    try await rig.startWalking()
    // "Not now" on the stop skipped last time is this walk's own.
    await (try #require(rig.walk.ticks)).mark("c", .skipped)
    let running = LeftoverWalk.underWay(on: rig.stopWalk, store: rig.store, city: nil)
    #expect(running === rig.walk)
    #expect(LeftoverWalk.underWay(on: rig.stopWalk, store: rig.store, city: "porto") == nil)

    let window = try show(screen(rig, on: rig.stopWalk))
    defer { window.isHidden = true }
    #expect(await LiveDayTestSupport.eventually { rig.stopWalk.phase == .walking })
    try await Task.sleep(for: .milliseconds(300))
    #expect(rig.stopWalk.skipped == [1], "still put away")
    #expect(rig.stopWalk.phase == .walking)
  }

  @Test func aWalkFromAScreenThatIsGoneStartsAgainInItsCity() async throws {
    let old = LeftoverRig(Trips.iberia())
    try await old.startWalking(city: "porto")
    // The trip opened anew has a store of its own.
    let new = LeftoverRig(Trips.iberia(), stopWalk: old.stopWalk)
    #expect(LeftoverWalk.underWay(on: new.stopWalk, store: new.store, city: nil) == nil)
    await new.walk.show(city: nil, on: new.stopWalk)
    #expect(new.stopWalk.phase == .idle)
    #expect(new.walk.cityKey == "porto")
  }

  @Test func aWalkThatIsOverIsNotGoneBackTo() async throws {
    let rig = LeftoverRig(Trips.iberia(lisbon: [.done, .open]))
    try await rig.startWalking()
    try await rig.arrive(at: "b")
    await rig.stopWalk.answer(done: false)
    #expect(rig.stopWalk.phase == .done)
    #expect(LeftoverWalk.underWay(on: rig.stopWalk, store: rig.store, city: nil) == nil)
    await rig.walk.show(city: nil, on: rig.stopWalk)
    #expect(rig.stopWalk.phase == .idle, "or the old close would show under the new walk")
    #expect(rig.day != nil)
  }

  // MARK: The switch off

  @Test func withTheSwitchOffTheScreenOnlyGoesBackToAWalkUnderWay() {
    typealias Screen = LeftoversWalkView
    for returnsOnly in [false, true] {
      for progressOn in [false, true] {
        #expect(Screen.opening(underWay: true, returnsOnly: returnsOnly, progressOn: progressOn) == .back)
      }
    }
    #expect(Screen.opening(underWay: false, returnsOnly: false, progressOn: true) == .open)
    #expect(Screen.opening(underWay: false, returnsOnly: true, progressOn: true) == .dismiss)
    #expect(Screen.opening(underWay: false, returnsOnly: false, progressOn: false) == .dismiss)
    #expect(Screen.opening(underWay: false, returnsOnly: true, progressOn: false) == .dismiss)
  }

  // MARK: A start that comes late

  /// The first position came after the traveller chose another city.
  @Test func aStartForACityTheWalkHasLeftIsDropped() async throws {
    let rig = LeftoverRig(Trips.iberia())
    #expect(WalkDayView.mayStart(WalkDay.from(trip: rig.store.trip, day: rig.store.trip.days[0]), leftovers: nil))
    await rig.walk.open(city: "lisbon")
    let lisbon = try #require(rig.day)
    #expect(WalkDayView.mayStart(lisbon, leftovers: rig.walk))
    await rig.walk.show(city: "porto", on: rig.stopWalk)
    #expect(!WalkDayView.mayStart(lisbon, leftovers: rig.walk))
    #expect(WalkDayView.mayStart(try #require(rig.day), leftovers: rig.walk))
  }

  // MARK: Nothing to walk

  @Test func nothingLeftOrNowhereToWalkEndsTheTripsLeftoversWalk() async throws {
    let running = LeftoverRig(Trips.iberia())
    try await running.startWalking()
    let none = LeftoverRig(Trips.iberia(lisbon: [.done], porto: [.done]), stopWalk: running.stopWalk)
    await none.walk.show(city: nil, on: none.stopWalk)
    #expect(none.walk.phase == .nothingLeft)
    #expect(none.stopWalk.phase == .idle)

    try await running.startWalking()
    let unplaced = LeftoverRig(Trips.iberia(portoIsPlaced: false), stopWalk: running.stopWalk)
    await unplaced.walk.show(city: "porto", on: unplaced.stopWalk)
    #expect(unplaced.walk.isUnwalkable)
    #expect(unplaced.stopWalk.phase == .idle)
  }

  @Test func aDayWalkOrAnotherTripsWalkIsLeftRunning() async throws {
    let nothing = Trips.iberia(lisbon: [.done], porto: [.done])
    let day = LeftoverRig(Trips.iberia())
    try await day.startDayWalk()
    let first = LeftoverRig(nothing, stopWalk: day.stopWalk)
    await first.walk.show(city: nil, on: day.stopWalk)
    #expect(first.walk.phase == .nothingLeft)
    #expect(day.stopWalk.phase == .walking)

    let other = LeftoverRig(Trips.iberia(id: "t2"))
    try await other.startWalking()
    let second = LeftoverRig(nothing, stopWalk: other.stopWalk)
    await second.walk.show(city: nil, on: other.stopWalk)
    #expect(second.walk.phase == .nothingLeft)
    #expect(other.stopWalk.phase == .walking)
  }

  // MARK: Ticks followed with no fix

  @Test func onADayWalkTheLastStopSeenElsewhereEndsItWithNoFix() async throws {
    let rig = LeftoverRig(Trips.iberia(lisbon: [.open, .open]))
    try await rig.startDayWalk()
    try await rig.arrive(at: "a")
    await rig.stopWalk.answer(done: true)
    #expect(rig.stopWalk.phase == .arrived)
    let day = try #require(rig.stopWalk.day)
    let window = try show(WalkDayView(day: day, ticks: rig.stopWalk.ticks, walk: rig.stopWalk))
    defer { window.isHidden = true }
    try await Task.sleep(for: .milliseconds(300))
    #expect(rig.stopWalk.phase == .arrived)
    await rig.store.markAnywhere(stopID: "b", .done)
    #expect(await LiveDayTestSupport.eventually { rig.stopWalk.phase == .done })
  }

  @Test func theLeftoverBeingWalkedToTakenOutMovesTheWalkOnWithNoFix() async throws {
    let rig = LeftoverRig(Trips.iberia())
    try await rig.startWalking()
    #expect(rig.current == "b")
    let day = try #require(rig.day)
    let window = try show(WalkDayView(day: day, ticks: rig.walk.ticks, leftovers: rig.walk, walk: rig.stopWalk))
    defer { window.isHidden = true }
    try await Task.sleep(for: .milliseconds(300))
    // `upcoming` stays c: only the stop's own status says it is gone.
    rig.store.remove(stopID: "b")
    #expect(await LiveDayTestSupport.eventually { rig.current == "c" })
  }

  // MARK: A walk cut off

  private func sessions(day: String, trip: String = "t1") -> WalkSessionStore {
    let store = WalkSessionStore(defaults: UserDefaults(suiteName: "left-resume-\(UUID().uuidString)") ?? .standard)
    store.save(WalkSession(accountID: "u-1", tripID: trip, dayID: day, startedAt: Date(), touchedAt: Date()))
    return store
  }

  @Test func onlyALeftoversWalkOfThisTripHasACityToResume() async throws {
    let idle = StopWalk(live: false)
    func city(_ sessions: WalkSessionStore, walk: StopWalk? = nil, account: String = "u-1") -> String? {
      WalkResume.leftCity(toResumeIn: "t1", walk: walk ?? idle, sessions: sessions, accountID: account)
    }
    #expect(city(sessions(day: "left:porto")) == "porto")
    // A day with no city name has a key, and it is empty.
    #expect(city(sessions(day: "left:"))?.isEmpty == true)
    #expect(city(sessions(day: "d1")) == nil)
    #expect(city(sessions(day: "left:porto", trip: "t2")) == nil)
    #expect(city(sessions(day: "left:porto"), account: "u-2") == nil)

    let rig = LeftoverRig(Trips.iberia())
    try await rig.startWalking()
    #expect(city(sessions(day: "left:porto"), walk: rig.stopWalk) == nil, "a walk is running")
  }
}
