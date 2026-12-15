# Fix my day, 6c (iOS) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The iOS app offers the four "Fix my day" chips on today (band, editor day header, live day, trip walk), applies the server's fix as one Phase 4 edit with Undo, sends co-planners' taps as suggestions, keeps the Live Activity and a running walk in step with skipped stops, and sends the device time zone on every path that can run a fix.

**Architecture:**
- **Switch:** `Entitlements.fix_my_day`, read through `EntitlementsStore`, refreshed after a session restore and on scene-active (at most every 5 min). An `Unimplemented` answer holds it off until the next fresh refresh.
- **Wire:** `FixDayClient` is a value of closures (like `StopMarkClient`). Its request builders always carry `TimeZone.current.identifier`. Errors become one typed `FixDayError`, built from the Connect code and the quota header.
- **Controller:** `FixDayController` runs one tap: flush, position, call, then one retry on a version conflict. Applied results go through the Phase 4 `TripEditApplier`.
  - The screen it sits on is a `FixDayHost`, a value of closures for the trip, offline, the last reading, flush and adopt.
  - `FixDayChips` is the one view, placed in four hosts.
- **Follow-ups:** both remap their positional state by stop id.
  - `TripDayActivityController.reload(trip:)` re-reads the trip after any edit, a fix included. It is called from `syncLists`, `applied` and `undo`.
  - `StopWalk.rebuild(from:)` re-reads it after an applied AI edit, a fix or an Undo. It is called from `applied` and `undo`.

**Tech Stack:** Swift 6 (default `MainActor` isolation), SwiftUI, Observation, connect-swift, SwiftProtobuf (`LociConnectProto` local package), ActivityKit, CoreLocation, Swift Testing.

**Spec:**
- Design (binding; §7 overrides the rest): `/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/phase3-issue-drafts/phase6bc-design.md`. Use §1, the proto-pickup notes, §2 "iOS caching", rows C1–C9, §4 copy (verbatim) and §6 risks.
- Spec, client sections §1 and §7–§10: `/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/fixday-read-server/docs/superpowers/specs/2026-12-09-fix-my-day-design.md`.
- Repo conventions: `docs/ios/ARCHITECTURE.md` §3 (synchronized folders, isolation, SwiftLint rules) and §11 (testing).

Work in `/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/fixday/ios` (branch `feat/fix-my-day`, base `89ab87b`). Source paths are relative to `loci/loci/`; test paths to `loci/lociTests/`.

## Global Constraints

- **Proto:** `../../loci-connect-proto` from `loci/` resolves to the detached sibling `.worktrees/fixday/loci-connect-proto`. The controller moves it to tag `v5.62.0` before Task 1. Never edit, regenerate or move it, and never touch the owner's `Loci/loci-connect-proto`.
- **Project file:** `loci/loci` and `loci/lociTests` are `PBXFileSystemSynchronizedRootGroup`s with empty exception lists (`project.pbxproj:70`). A new `.swift` file there joins its target with no pbxproj edit. `Shared/TripDayAttributes.swift` already has explicit refs in both targets, so editing it needs none either. Do not commit `project.pbxproj`.
- **Test command** ("run the suite" means this with that suite; "run all tests" means `-only-testing:lociTests`):

  ```bash
  cd /Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/fixday/ios/loci && \
  xcodebuild test -project loci.xcodeproj -scheme "loci Beta" \
    -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.2' \
    -derivedDataPath /Volumes/PortableSSD/.cache/dd-fixday-ios \
    -only-testing:lociTests/<Suite>
  ```

  If that simulator is missing or busy, pick another iOS 26.2+ iPhone from `xcrun simctl list devices available`.
- **Lint:** at the end of every task, run `./scripts/format.sh --skip-install --lint-only` from the worktree root and get zero findings. It runs `swiftlint --strict`. The rules that bite are `force_unwrapping`, `trailing_comma` (mandatory), `type_body_length` (500) and `file_length` (900). New code in `LiveDayStore.swift`, `StopWalk.swift` and `TripDayActivityController.swift` goes in `extension` blocks in the same file, so it keeps `private` access and does not count toward the type cap.
- **Isolation:** types are `MainActor` by default. Pure values and helpers that tests build off the main actor are `nonisolated`, as `SearchState` is. Suites that build main-actor types are `@MainActor`.
- **Tests:** Swift Testing only. No network: every client, store directory (a temp `LocalCache`), `UserDefaults` suite, clock and capture closure is injected. No real API key.
- **No new dependencies:** no SPM package, and no reachability monitor. "Offline" is an input from the host screen (live-day store, editor, trips cache), plus the offline-class codes of a failed call.
- **Switch:** `Entitlements.fix_my_day` only. There is no client build flag.
- **Time zone:** every request that can run a fix sends `TimeZone.current.identifier`: `FixDayRequest`, `ChatRequest`, `ProposeTripChangeRequest`, `ApplyTripActionRequest` and Ask Loci's `ConfirmActionRequest`. The last is field 3, added by 6a.2 under a controller ruling. Ask Loci questions already send `ClientContext.timezone` (`AskLociController.swift:260`); keep it.
- **Coordinates** exist only inside a `FixDayRequest`. They never reach `Logger`, `print`, `Analytics.capture`, PostHog properties or crash reporting. Fix analytics carry `reason`, `role`, `outcome` and `changes` (a count), nothing else.
- **No location prompt from a chip:** `CurrentLocation.fetch` only when `LiveDayLocationClient.access` already says `.granted`. Never `LiveDayLocationClient.request`. The co-planner path reads no position at all.
- **Copy:** design §4, verbatim, held once in `TripEditCopy` (Task 3). Show server text verbatim, never rewritten: the `summary`, `FixChange.why` and the cap message. A refusal is not shown as server text (controller ruling). A `FixDay` InvalidArgument whose message contains "today only" shows `fixNotToday`; any other refusal shows `fixFailed`.
- **No purchase pointer on iOS:** the chips' limit line has no "See Pro plans" (§7, call 3). The existing chat notice is out of scope and stays as it is.
- **Never rebuild times** from `FixChange.to_*` minutes. They are not `optional` and read 0 for an untimed stop. Render `why`.
- **Commits:** one per task. Stage only that task's files. End every message with the trailer `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never push.

### Where the design is wrong or silent against the code (89ab87b)

| Design says | Code says | This plan |
|---|---|---|
| §7 call 1: the zone on "all of them" | Ask Loci confirms its cards with `ConfirmAction` (`AskLociService.swift:91-99`). At v5.61.0, `ConfirmActionRequest` has only `proposal_id` and `option_index` | Controller ruling: 6a.2 adds `string timezone = 3` there, and Task 2 sends it |
| C2: `TripEditModel` in `TripEditSession.swift` | It is in `Features/Search/Model/TripTurn.swift:11` | Task 3 edits `TripTurn.swift` |
| C9: `AppRoute.trip` gains a fix | The swap link is `AppLink.trip(id:swapStopID:showsOverview:)` (`AppRouter.swift:122`). `AppRoute.trip` is `(id, dayID)` | Task 10 extends `AppLink.trip` |
| Ask Loci zone "if not already sent" | Already sent: `ClientContext.timezone` (`assistant.proto:91`), set at `AskLociController.swift:260` | Regression pin only (Task 2) |
| C8 files | The walk's state is positional in `Features/Walk/Services/StopWalk.swift` (`index`, `leftOpen`, `reached`, `passed`; `day` is `private(set)`). `WalkDay` already derives trip and day ids, and the version comes from the live-day store through `WalkTicks` | Task 9 adds `StopWalk.rebuild(from:)`; `WalkStop.swift` is unchanged |
| §4 "Day finished (existing)" | iOS has no such line. A tick celebrates through `PointsFeedback.show(points:label:)` and `unlocked(_:)` (`LiveDayView.swift:480-486`) | Task 3 shows `PointsFeedback` with the label `Day {n} finished`; PointsFeedback draws the points |
| C7 | `TripDayAttributes.stopCount` is fixed when the activity starts, so "done/total" goes stale after a skip | Task 8 adds `ContentState.stopTotal` |
| C7 call site `TripEditorGate.swift:94` | `syncLists` returns early unless the trip flipped kept/draft | Task 8 calls `reload` before that guard. `TripScreen.swift:46` needs no edit: its closure calls the same `syncLists` |
| C1 errors | `rpc`/`APIError` drop the Connect code, and `TripRPCError` drops the quota header | Task 2's `FixDayError` is built from `ConnectError` |
| C5 "names the first OPEN stop as next" | The iOS band has no "Next" label | Task 6 lists OPEN stops first; the first OPEN stop is the closed picker's preselection |
| C5 `TripsView.swift` | `TodayBand(trip:day:)` keeps its init | No change to `TripsView.swift` |
| C9 `PushNotificationManager.swift:145` | It compiles unchanged through the new defaulted value | Unchanged. Lines `109-112` (the trip-day reminder) change in Task 8 |

## Review Focus

1. **A `?fix=` link when the switch is off at the first trip** (really off, or a cold launch whose entitlements have not loaded). The link must behave exactly like today's swap link: Overview opens with the swap picker and nothing is sent. Test in Task 10.
2. **Phone date against city date near midnight.** The server answers InvalidArgument "fixes are for today only". "Fix my day only works on today's plan." shows inline, and the chips stay usable. Test in Task 5.
3. **A second tap while a fix is working**, on the same chip or another, sends nothing. Test in Task 5.
4. **Sign-out or account switch** clears the Unimplemented hold and the refresh throttle, so the next account's refresh runs at once. Test in Task 1.
5. **Permission revoked between the access check and the fetch.** `fetch` throws `.denied`, and the fix goes with no position. Test in Task 4.

---

### Task 1: The switch (C1, part 1)

**Files:**
- Modify: `Core/Entitlements/Entitlements.swift`
- Modify: `Core/Entitlements/EntitlementsStore.swift`
- Modify: `lociApp.swift:47-52` (restore), `:98-106` (scene active)
- Test: `lociTests/EntitlementsTests.swift`

**Interfaces:**
- Produces:
  - `Entitlements.fixMyDay: Bool`. The init gains a trailing `fixMyDay: Bool = false`; `.free` is false.
  - `EntitlementsStore.fixMyDay: Bool`, which is `current.fixMyDay && !held`.
  - `EntitlementsStore.noteFixMyDayUnavailable()`.
  - `EntitlementsStore.refreshIfStale(userID: String?) async`.
  - `static let minRefreshInterval: TimeInterval = 300`.
  - The init gains `now: @escaping () -> Date = Date.init`.

- [ ] **Step 0: Verify the proto precondition**

```bash
P=/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/fixday/loci-connect-proto
git -C $P describe --tags --exact-match                                   # v5.62.0
ls /Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/fixday/ios/loci/../../loci-connect-proto/Package.swift
grep -n "public var fixMyDay: Bool" $P/gen/swift/loci/entitlement/v1/entitlement.pb.swift
awk '/^public struct Loci_Chat_(ChatRequest|ProposeTripChangeRequest|ApplyTripActionRequest): /,/^}/' \
  $P/gen/swift/loci/chat/chat.pb.swift | grep -c "public var timezone: String"   # 3
awk '/^public struct Loci_Assistant_ConfirmActionRequest: /,/^}/' \
  $P/gen/swift/loci/assistant/assistant.pb.swift | grep -c "public var timezone: String"   # 1
grep -n 'func `fixDay`' $P/gen/swift/loci/trip/trip.connect.swift
```

Expected: the tag prints `v5.62.0` and every grep finds its line. If any check fails, stop and report to the controller. Do not edit the proto.

- [ ] **Step 1: Write the failing tests** in `EntitlementsTests`

```swift
@Test func protoMapsFixMyDay() {
  var p = proto(plan: "free"); p.fixMyDay = true
  #expect(Entitlements(p).fixMyDay)
  #expect(!Entitlements.free.fixMyDay)
}

@MainActor @Test func unimplementedHoldsTheSwitchOffUntilAFreshRefresh() async {
  // fetch answers fixMyDay = true, then fails with APIError.network, then answers true again
  await store.refresh(userID: "u-1");  #expect(store.fixMyDay)
  store.noteFixMyDayUnavailable();     #expect(!store.fixMyDay)
  await store.refresh(userID: "u-1");  #expect(!store.fixMyDay, "a cached or stale copy does not lift the hold")
  await store.refresh(userID: "u-1");  #expect(store.fixMyDay, "a fresh answer does")
}

@MainActor @Test func refreshIfStaleRunsAtMostOncePerFiveMinutes() async {
  // counting fetch, clock at t0
  await store.refreshIfStale(userID: "u-1")   // t0       → 1 fetch
  await store.refreshIfStale(userID: "u-1")   // t0+299 s → still 1
  await store.refreshIfStale(userID: "u-1")   // t0+301 s → 2
  #expect(fetches == 2)
}

@MainActor @Test func resetClearsTheHoldAndTheThrottle() async {   // Review Focus 4
  await store.refreshIfStale(userID: "u-1"); store.noteFixMyDayUnavailable()
  store.reset()
  await store.refreshIfStale(userID: "u-2")   // same instant
  #expect(fetches == 2); #expect(store.fixMyDay)
}
```

Use a temp `LocalCache` as the suite already does, an actor or `Mutex` counter for `fetches`, and a mutable clock passed as `now`.

- [ ] **Step 2: Run the suite** (`EntitlementsTests`). Expected: it fails to compile (`fixMyDay` is not defined).
- [ ] **Step 3: Implement.**
  - Map `proto.fixMyDay`.
  - In `refresh`, clear the hold only when `result` is `.fresh`. `onCached` and `.stale` leave it alone.
  - `refreshIfStale` records the attempt time per user and skips when it is under `minRefreshInterval` old.
  - `reset()` clears the hold and the attempt time.
  - In `lociApp`, call `refreshIfStale(userID: AuthSessionManager.shared.currentUserID)` after a successful restore and in the `.active` branch. The `authSessionDidAuthenticate` handler keeps its unthrottled `refresh`.
- [ ] **Step 4: Run the suite.** Expected: PASS, including the existing tests. Run lint.
- [ ] **Step 5: Commit** — `git add` the four files, then `git commit -m "feat(entitlements): fix_my_day switch with refresh on restore and foreground" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"`

### Task 2: The FixDay client and the device zone on every send path (C1, part 2; §7 call 1)

**Files:**
- Create: `Features/Trips/Services/FixDayClient.swift`
- Modify: `Features/Search/SearchSessionController.swift:514-540` (`request(from:resuming:)`)
- Modify: `Features/Trips/Services/TripProposalsAPI.swift:22-29`
- Modify: `Features/Trips/Services/TripActionService.swift:57-65`
- Modify: `Features/AskLoci/Services/AskLociService.swift:91-99` (`ConnectAskLociService.confirm`)
- Test: create `lociTests/FixDayRequestTests.swift`; extend `lociTests/AskLociControllerTests.swift`

**Interfaces:**
- Produces:
  - `nonisolated enum FixDayError: Error, Equatable, Sendable { case limit(String), conflict, switchedOff, notToday, offline, cancelled, other }`, with two inits:
    - `init(_ error: ConnectError?)`:
      - ResourceExhausted with `QuotaReason.of(error) == QuotaReason.editDaily` → `.limit(TripEditCopy.server(error.message, else: TripEditCopy.editLimitFallback))`.
      - FailedPrecondition or Aborted → `.conflict`.
      - Unimplemented → `.switchedOff`.
      - InvalidArgument whose message contains "today only" → `.notToday`. This is the one message match, by controller ruling. Any other InvalidArgument, and NotFound or PermissionDenied, → `.other`.
      - Unavailable, DeadlineExceeded, Unknown or a nil code → `.offline`.
      - Canceled → `.cancelled`.
      - Anything else, including a nil error → `.other`.
    - `init(_ error: TripRPCError)`: the same mapping by `code`, without `.limit`.
  - `nonisolated struct FixDayClient: Sendable`:
    - `fix: @Sendable (Loci_Trip_FixDayRequest) async throws(FixDayError) -> Loci_Trip_FixDayResponse`
    - `propose: @Sendable (Loci_Chat_ProposeTripChangeRequest) async throws(FixDayError) -> Loci_Chat_ActionProposal`
    - `trip: @Sendable (_ id: String) async throws(FixDayError) -> Loci_Trip_TripDraft`
    - `static let live`: `fix` and `propose` call through `withAuthRetry` and throw `FixDayError(response.error)`; `trip` wraps `TripAPI.trip(id:)`.
  - `FixDayClient.request(tripID: String, dayID: String, reason: Loci_Trip_FixReason, stopID: String?, position: CLLocationCoordinate2D?, baseVersion: Int64, requestID: String, timezone: String = TimeZone.current.identifier) -> Loci_Trip_FixDayRequest`
  - `FixDayClient.proposal(tripID: String, dayID: String, reason: Loci_Trip_FixReason, stopID: String?, baseVersion: Int64, timezone: String = TimeZone.current.identifier) -> Loci_Chat_ProposeTripChangeRequest`. Its action is `.fixDay(FixDayAction{reason, dayID, stopID ?? ""})`, built through `TripProposalsAPI.request`.
  - `TripProposalsAPI.request(tripID: String, baseVersion: Int64, action: Loci_Chat_TripAction, timezone: String = TimeZone.current.identifier) -> Loci_Chat_ProposeTripChangeRequest`, used by `propose`.
  - `ConnectTripActionService.request(proposalID: String, option: Int?, baseVersion: Int64, timezone: String = TimeZone.current.identifier) -> Loci_Chat_ApplyTripActionRequest`, used by `apply`.
  - `SearchSessionController.request(from:resuming:timezone: String = TimeZone.current.identifier)`.
  - `ConnectAskLociService.confirmRequest(proposalID: String, option: Int?, timezone: String = TimeZone.current.identifier) -> Loci_Assistant_ConfirmActionRequest` (static), used by `confirm`.

- [ ] **Step 1: Write the failing tests** (`FixDayRequestTests`, not `@MainActor`, except where noted)

```swift
@Test func aFixRequestAlwaysCarriesTheZoneDayVersionAndID() {
  let r = FixDayClient.request(tripID: "t1", dayID: "d1", reason: .raining, stopID: nil, position: nil,
                               baseVersion: 7, requestID: "r1", timezone: "Europe/Lisbon")
  #expect(r.timezone == "Europe/Lisbon"); #expect(r.dayID == "d1"); #expect(r.baseVersion == 7); #expect(r.requestID == "r1")
  #expect(!r.hasLatitude && !r.hasLongitude && !r.hasStopID)
}
@Test func aPositionAndAClosedStopAreSentWhenGiven()        // hasLatitude, hasLongitude, stopID == "s2"
@Test func theDefaultZoneIsTheDevicesOwn()                  // request(...) without timezone == TimeZone.current.identifier
@Test func aProposalCarriesAFixDayActionAndTheZone()        // action.fixDay.reason == .cutOne, .dayID == "d1"; timezone set
@Test func chatRequestsCarryTheZone()                       // SearchSessionController.request(from: envelope, resuming: false, timezone: "Asia/Tokyo").timezone == "Asia/Tokyo"
@Test func confirmingACardCarriesTheZone()                  // ConnectTripActionService.request(...).timezone
@Test func askLociConfirmCarriesTheZone() {
  let r = ConnectAskLociService.confirmRequest(proposalID: "p1", option: 2, timezone: "America/New_York")
  #expect(r.timezone == "America/New_York"); #expect(r.proposalID == "p1"); #expect(r.optionIndex == 2)
  #expect(ConnectAskLociService.confirmRequest(proposalID: "p1", option: nil).timezone == TimeZone.current.identifier)
}
@Test func errorsComeFromTheCodeAndTheHeaderNotTheText() {
  #expect(FixDayError(connect(.resourceExhausted, header: "edit_daily_limit", message: nil)) == .limit(TripEditCopy.editLimitFallback))
  #expect(FixDayError(connect(.resourceExhausted, header: "edit_daily_limit", message: "Server words")) == .limit("Server words"))
  #expect(FixDayError(connect(.aborted)) == .conflict)
  #expect(FixDayError(connect(.failedPrecondition, message: "version")) == .conflict)
  #expect(FixDayError(connect(.unimplemented)) == .switchedOff)
  #expect(FixDayError(connect(.invalidArgument, message: "fixes are for today only")) == .notToday)
  #expect(FixDayError(connect(.invalidArgument, message: "day_id: value must be a valid UUID")) == .other)
  #expect(FixDayError(connect(.unavailable)) == .offline)
  #expect(FixDayError(connect(.internalError, message: "boom")) == .other)
}
```

Build `ConnectError` for `connect(...)` with `ConnectError(code:message:exception:details:metadata:)`. The header goes in `metadata` under `x-loci-quota-reason`.

In `AskLociControllerTests`, add a regression pin with no red step: `@Test("a question carries the device time zone")`. It uses the suite's fake service and `context: nil`, so the live context is built. Expect `sent.context.timezone == TimeZone.current.identifier`.

- [ ] **Step 2: Run** `FixDayRequestTests`. Expected: it fails to compile (`FixDayClient` is undefined).
- [ ] **Step 3: Implement** the interfaces above. Each builder sets `timezone` unconditionally. The existing `propose` and `apply` now call the builders, so planner suggestions and card confirms also send the zone.
- [ ] **Step 4: Run** `FixDayRequestTests`, `AskLociControllerTests`, `TripActionsModelTests` and `SearchControllerSeamTests`. Expected: PASS. Run lint.
- [ ] **Step 5: Commit** — `feat(trips): FixDay client; device time zone on chat, proposals and card confirms` (with the trailer).

### Task 3: Edit model and copy (C2)

**Files:**
- Modify: `Features/Search/Model/TripTurn.swift` (`TripEditModel`, `TripEditCopy`)
- Modify: `Features/Trips/Services/TripEditApplier.swift` (`TripEditUndo.undo` stale toast; `TripEditApplier` celebration)
- Modify: `Features/Trips/UI/TripEditCardView.swift:79-87` (stale row)
- Test: create `lociTests/FixDayModelTests.swift`; extend `lociTests/TripEditApplierTests.swift`

**Interfaces:**
- Consumes: the proto types `Loci_Trip_FixDayResponse`, `Loci_Trip_FixChange` and `Loci_Trip_DayFinish`, and `TripEditPayload.changes` and `.finish`.
- Produces:
  - `TripEditModel.FixLine: Equatable, Sendable, Identifiable { let id: String; let why: String; let hoursUnverified: Bool }`. The `id` is `"\(stopID):\(kind.rawValue)"`.
  - New `let`s on `TripEditModel`:
    - `fixLines: [FixLine]`
    - `finish: Loci_Trip_DayFinish?`
    - `isFix: Bool`
    - `finishDayNumber: Int?`
  - `TripEditModel.init(fix response: Loci_Trip_FixDayResponse, tripID: String, dayID: String, key: String)`:
    - state `.unchanged` when `nothingToDo`, else `.applied` when the versions differ, else `.unchanged`;
    - `added` is REPLACED changes' `newStopID`;
    - `changed` is every other change's `stopID`, looked up in the trip;
    - `isFix` is true;
    - `finishDayNumber` is that day's number.
  - The existing payload init also fills `fixLines` and `finish`:
    - `isFix = !payload.changes.isEmpty || payload.hasFinish`;
    - `finishDayNumber` is the first changed or added stop's `dayNumber`.
  - `TripEditCopy` gains these constants, verbatim from §4:
    - `fixSection` = "Fix my day"
    - `fixRunningLate` = "Running late"
    - `fixRaining` = "Raining"
    - `fixClosed` = "This is closed"
    - `fixCutOne` = "Cut one"
    - `suggestFix` = "Suggest a fix"
    - `closedPickerTitle` = "Which stop is closed?"
    - `closedPickerConfirm` = "Fix it"
    - `fixWorking` = "Fixing your day…"
    - `fixUndoStale` = "This trip has changed since. Re-open the skipped stops on the day, or use History to go back."
    - `hoursNotVerified` = "hours not verified"
    - `fixOffline` = "Fix my day needs a connection."
    - `fixProposalSent` = "Sent to the trip's planner."
    - `fixConflict` = "This trip changed. Try again."
    - `fixFailed` = "Couldn't fix the day. Nothing was changed."
    - `fixNotToday` = "Fix my day only works on today's plan." (a controller ruling, shared with web)
    - `fixUnavailable` = "Fix my day isn't available right now."
    - `dismiss` = "Dismiss"
    - `static func dayFinished(_ n: Int) -> String` returns "Day \(n) finished".

    The existing `tripUpdated`, `undo`, `toastUndone` and `editLimitFallback` already match §4; reuse them. Leave the long `proposalSent` alone.
  - `TripEditApplier.init(... celebrate: @escaping @MainActor (Loci_Trip_DayFinish, Int?) -> Void = default)`.
    - The default calls `PointsFeedback.shared.show(points:label: TripEditCopy.dayFinished(n))` when there is a day number, then `PointsFeedback.shared.unlocked(finish.unlocked)`.
    - With 0 points, `show` draws no chip, as for a tick, but `unlocked` still shows any badge.
    - The applier calls `celebrate` only when `finish.dayFinished || finish.pointsAwarded > 0 || !finish.unlocked.isEmpty`.
    - The label is an iOS rendering of §4's web line. PointsFeedback draws "+{points}" itself, and iOS has no "field score" wording.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func anAppliedFixMapsWhyLinesAddedAndChanged() {
  // response: prior 4, applied 5, changes [skipped b (why "B closes at 17:00."), replaced c→c2 (hoursUnverified)], trip has a, b, c2
  #expect(model.state == .applied); #expect(model.isFix)
  #expect(model.fixLines.map(\.why) == ["B closes at 17:00.", "…"]); #expect(model.fixLines[1].hoursUnverified)
  #expect(model.added.map(\.id) == ["c2"]); #expect(model.changed.map(\.id) == ["b"])
}
@Test func nothingToDoKeepsTheServerSummary()   // nothingToDo, summary "You're on time. Nothing to fix." → .unchanged, summary verbatim
@Test func aReplayWithNoChangesIsStillAnAppliedFix()   // versions differ, changes [] → .applied, fixLines [], isFix
@Test func aChatPayloadWithChangesIsAFix()      // payload.changes non-empty → isFix, fixLines; without → !isFix
@Test func aFixCardThatGoesStaleSaysHowToReopen() {
  let layout = TripEditCardLayout(fixModel, undo: .stale, searchedInstead: false, offersSearch: false)
  #expect(layout.lines.contains(TripEditCopy.fixUndoStale)); #expect(!layout.lines.contains(TripEditCopy.undoStale))
}
```

In `TripEditApplierTests`:
- `staleUndoOfAFixShowsTheFixLine`: the rig fails restore with FailedPrecondition, so the toast message is `TripEditCopy.fixUndoStale`. A non-fix edit still shows `toastStale`.
- `aFinishCelebratesOncePerEdit`: `applied` twice with the same key gives one `celebrate` call, with day number 2.

- [ ] **Step 2: Run** `FixDayModelTests` and `TripEditApplierTests`. Expected: FAIL (compile).
- [ ] **Step 3: Implement.** The celebration runs after the `announced` guard, so a replay never repeats it.
- [ ] **Step 4: Run** both suites and `TripEditCardTests`. Expected: PASS. Run lint.
- [ ] **Step 5: Commit** — `feat(trips): fix changes and day finish on the trip edit model` (with the trailer).

### Task 4: Position at the tap (C3)

**Files:**
- Create: `Features/Trips/Services/FixDayPosition.swift`
- Modify: `Features/LiveDay/Model/LiveDayStore.swift` (expose the last reading)
- Test: create `lociTests/FixDayPositionTests.swift`

**Interfaces:**
- Consumes: `LocationAccess`, `LiveDayLocationClient.access(_:)`, `CurrentLocation.fetch(timeout:)`.
- Produces:
  - `nonisolated struct FixDayPosition: Sendable` with:
    - `static let maxAge: TimeInterval = 60`
    - `static let timeout: Duration = .seconds(3)`
    - `var access: @Sendable () -> LocationAccess`
    - `var fetch: @Sendable (Duration) async throws -> CLLocationCoordinate2D`
    - `static let live`
    - `func read(recent: CLLocation?, now: Date = Date()) async -> CLLocationCoordinate2D?`
  - `LiveDayStore.lastReading: CLLocation?`, a read-only view of the private `phone`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func withoutGrantedAccessNothingIsFetched()          // .undetermined and .denied: fetch records Issue; result nil
@Test func aReadingUnderAMinuteOldIsUsedAsIs()               // recent 30 s old → its coordinate; fetch not called
@Test func anOlderReadingFallsBackToOneFetchOfThreeSeconds() // recent 120 s old, granted → fetch called once with .seconds(3)
@Test func aTimedOutFetchIsNoPosition()                      // fetch throws CurrentLocation.Failure.unavailable → nil
@Test func aPermissionRevokedMidFetchIsNoPosition()          // Review Focus 5: access .granted, fetch throws .denied → nil
```

- [ ] **Step 2: Run** `FixDayPositionTests`. Expected: FAIL (compile).
- [ ] **Step 3: Implement.** The order is: a fresh `recent` reading, else `access() == .granted` → `try? await fetch(Self.timeout)`, else nil. Nothing is logged.
- [ ] **Step 4: Run** the suite. Expected: PASS. Run lint.
- [ ] **Step 5: Commit** — `feat(trips): fix position from the live fix or a 3 s read, never a prompt` (with the trailer).

### Task 5: Chips and controller (C4)

**Files:**
- Create: `Features/Trips/Model/FixDayController.swift`. It holds `FixDayRole`, `FixDayGate`, `FixPreselect`, `FixDayHost` and `FixDayController`.
- Create: `Features/Trips/UI/FixDayChips.swift`
- Modify: `Core/Analytics/Analytics.swift` (two events)
- Test: create `lociTests/FixDayControllerTests.swift`

**Interfaces:**
- Consumes:
  - `FixDayClient`, `FixDayClient.request` and `.proposal`, and `FixDayError` (Task 2);
  - `TripEditModel(fix:tripID:dayID:key:)` and the `TripEditCopy` fix strings (Task 3);
  - `FixDayPosition` (Task 4);
  - `EntitlementsStore.fixMyDay` and `noteFixMyDayUnavailable()` (Task 1).
- Produces (later tasks build on exactly these):

```swift
nonisolated enum FixDayRole: Equatable, Sendable { case owner, coPlanner }

nonisolated enum FixDayGate {
  /// Nil hides the chips: switch off, a travel day, a day not today in the phone's calendar, or a viewer.
  static func role(trip: Loci_Trip_TripDraft, day: Loci_Trip_TripDay, switchOn: Bool,
                   now: Date = Date(), calendar: Calendar = .current) -> FixDayRole?
  /// Today's OPEN (or unspecified) stops in order; the first is the closed picker's preselection.
  static func openStops(_ day: Loci_Trip_TripDay) -> [Loci_Trip_TripStop]
}

nonisolated struct FixPreselect: Equatable, Sendable { let reason: Loci_Trip_FixReason; let stopID: String? }

/// The screen the chips sit on.
struct FixDayHost {
  var tripID: String
  var dayID: String
  var trip: () -> Loci_Trip_TripDraft        // read after the flush: base_version, today's stops, role
  var isOffline: () -> Bool
  var recentReading: () -> CLLocation?
  var flush: () async -> Void                // pending reorder saves, then kept ticks
  var adopt: (_ trip: Loci_Trip_TripDraft, _ changed: Set<String>) async -> Void
}

@MainActor @Observable final class FixDayController {
  nonisolated enum Phase: Equatable, Sendable {
    case idle, picking(selected: String?), working(Loci_Trip_FixReason)
    case done(TripEditModel)     // result row: summary, why lines, Undo
    case said(String)            // one inline line: server text or a §4 line
    case unavailable             // switched off mid-session
  }
  private(set) var phase: Phase
  private(set) var preselected: Loci_Trip_FixReason?
  // No stored host: the view holds this controller in @State across renders, while the host
  // (and the trip value a band or editor host captures) changes with every render. Each call
  // takes the host the view has now.
  init(client: FixDayClient = .live, position: FixDayPosition = .live,
       entitlements: EntitlementsStore = .shared,
       apply: @escaping @MainActor (TripEditModel) async -> Void = { await TripEditApplier.live.applied($0) },
       capture: @escaping @MainActor (AnalyticsEvent, [String: Any]) -> Void = { Analytics.capture($0, $1) },
       newRequestID: @escaping () -> String = { UUID().uuidString.lowercased() },
       now: @escaping () -> Date = Date.init)
  func tap(_ reason: Loci_Trip_FixReason, host: FixDayHost) async   // .closed opens the picker; the others run
  func select(stopID: String)
  func confirmClosed(host: FixDayHost) async                         // "Fix it"
  func cancelPicking()
  func preselect(_ link: FixPreselect, host: FixDayHost)             // from a link; never sends
  func dismiss()
}

struct FixDayChips: View {
  init(trip: Loci_Trip_TripDraft, day: Loci_Trip_TripDay, host: FixDayHost, preselect: FixPreselect? = nil)
}
```

- `AnalyticsEvent.fixDayRequested = "fix_day_requested"` and `.fixDayAnswered = "fix_day_answered"`.

**How one run goes** (the order the tests pin):
1. If the phase is `.working`, return (Review Focus 3).
2. If `host.isOffline()`, set `.said(fixOffline)`. Nothing is flushed or sent.
3. Set `.working(reason)` and capture `fixDayRequested` with `reason` and `role`.
4. **Owner:**
   1. `await host.flush()`. If `host.isOffline()` now holds, set `.said(fixOffline)` and stop.
   2. Read `host.trip()` now and use its version.
   3. Get the position with `position.read(recent: host.recentReading())`.
   4. Call `client.fix` with a new request id.
5. **Co-planner:** no flush and no position. Call `client.propose(FixDayClient.proposal(...))`, then set `.said(fixProposalSent)`.
6. **Conflict:** the first `.conflict` calls `client.trip(tripID)`, then `await host.adopt(fresh, [])`, and sends once more with `fresh.version` and a new request id. A second `.conflict` sets `.said(fixConflict)`.
7. **`nothingToDo`:** `.said(response.summary)`. The applier is not called.
8. **Applied:**
   1. Build `TripEditModel(fix:..., key: "fix:" + requestID)`.
   2. `await host.adopt(response.trip, Set(response.changes.map(\.stopID)))`. These are every changed stop's own id, a replaced stop's old id included, so its kept tick goes too.
   3. `await apply(model)`.
   4. Set `.done(model)`.
9. **Errors:**
   - `.limit(text)` → `.said(text)`.
   - `.notToday` → `.said(fixNotToday)`.
   - `.switchedOff` → `entitlements.noteFixMyDayUnavailable()`, then `.unavailable`.
   - `.offline` → `.said(fixOffline)`.
   - `.cancelled` → `.idle`.
   - `.other` → `.said(fixFailed)`.
10. Capture `fixDayAnswered` with `reason`, `role`, `outcome` and `changes`. The reasons are named `late`, `rain`, `closed` and `cut`. The outcome is one of `applied`, `nothing`, `sent`, `limit`, `conflict`, `off`, `not_today`, `offline`, `failed`.

**View:** it hides when `FixDayGate.role(... switchOn: EntitlementsStore.shared.fixMyDay)` is nil and the phase is not `.unavailable`.
- **Label:** `fixSection`, or `suggestFix` for a co-planner.
- **Chips:** four, with `MusePillButtonStyle` in a `ViewThatFits` row or grid. When `host.isOffline()` is true they are disabled and `fixOffline` shows under them.
- **Closed picker:** a `.sheet` titled `closedPickerTitle`. It lists `openStops`, preselects the first, and confirms with `closedPickerConfirm`.
- **Working:** a `ProgressView` with `fixWorking`.
- **Result row:**
  - `Text(verbatim:)` for the summary and for each `why`, with a `hoursNotVerified` tag where it applies;
  - Undo through `TripEditUndo.shared.undo(model)` while `canUndo` and the status is idle or failed;
  - `toastUndone` or `fixUndoStale` once the status is undone or stale;
  - a dismiss button, accessibility label `dismiss`.
- **Lines:** `.said` shows its text, and `.unavailable` shows `fixUnavailable`.
- **Preselect:** applied once in `.task`.

- [ ] **Step 1: Write the failing tests** (`@MainActor @Suite(.serialized)`)

Use a fake `FixDayClient` that records requests and answers from a queue, a host whose `flush` bumps the trip from v3 to v4 and logs, and an `apply` closure that records. Trips come from `LiveDayFixtures`, with today's date on `d1`. Every `tap`, `confirmClosed` and `preselect` below passes that host. The comments leave it out.

```swift
@Test func noChipsWithTheSwitchOffOnATravelDayOrForAViewer() {
  #expect(FixDayGate.role(trip: owned, day: today, switchOn: false) == nil)
  #expect(FixDayGate.role(trip: owned, day: travelToday, switchOn: true) == nil)
  #expect(FixDayGate.role(trip: viewed, day: today, switchOn: true) == nil)
  #expect(FixDayGate.role(trip: owned, day: tomorrow, switchOn: true) == nil)
  #expect(FixDayGate.role(trip: coPlanned, day: today, switchOn: true) == .coPlanner)
}
@Test func closedOpensThePickerOnTheNextOpenStop()      // stops [a DONE, b OPEN, c OPEN] → .picking(selected: "b"); no request
@Test func aFixReadsTheVersionAfterTheFlushAndSendsTheZone() {
  // log == ["flush", "fix"]; sent.baseVersion == 4; sent.dayID == "d1"; sent.timezone == TimeZone.current.identifier; !sent.hasLatitude
}
@Test func anAppliedFixAdoptsAppliesAndShowsTheRow()     // changes [skipped b, replaced c→c2]: host.adopt got v5 and ["b","c"];
                                                         // apply got key "fix:r1"; phase == .done(model)
@Test func eachTapUsesTheHostItIsGiven()                 // tap with a host at v3, then with one at v9 → second request baseVersion 9
@Test func nothingToDoShowsTheServerTextAndNoToast()     // .said("You're on time. Nothing to fix."); apply never called
@Test func aConflictRefetchesAndRetriesOnce()            // 2 fix calls; second baseVersion 6; request ids differ; .done
@Test func aSecondConflictSaysTheTripChanged()           // .said("This trip changed. Try again."); fix called exactly twice
@Test func theCapShowsTheLimitMessageOnly()              // .limit(editLimitFallback) → .said(editLimitFallback)
@Test func offlineSendsNothing()                         // isOffline true → .said("Fix my day needs a connection."); no flush, no fix
@Test func switchedOffHoldsTheEntitlementOff()           // .switchedOff → .unavailable; entitlements.fixMyDay == false
@Test func aCoPlannerSuggestsWithTheZoneAndNoPosition()  // propose sent with action.fixDay.reason == .raining, timezone set;
                                                         // position.fetch and host.flush record Issue; .said("Sent to the trip's planner.")
@Test func aCoPlannerSuggestionThatIsUnimplementedHoldsTheSwitchOff()
@Test func notTodaySaysSoAndChipsStay()                  // Review Focus 2: .notToday → .said("Fix my day only works on today's plan."); next tap sends again
@Test func anotherRefusalSaysTheFixFailed()              // .other → .said("Couldn't fix the day. Nothing was changed.")
@Test func aTapWhileWorkingSendsNothing()                // Review Focus 3: fix held on a Gate; tap(.cutOne) meanwhile; 1 fix call
@Test func analyticsCarryTheReasonAndCountsOnly()        // every captured key ∈ ["reason","role","outcome","changes"]; no Double values
@Test func aLinkPreselectsAndSendsNothing()              // preselect(.closed, "c") → .picking(selected: "c"); preselect(.raining, nil) → preselected == .raining; 0 fix calls
```

- [ ] **Step 2: Run** `FixDayControllerTests`. Expected: FAIL (compile).
- [ ] **Step 3: Implement the controller and the gate** as specified. Do not build the view yet.
- [ ] **Step 4: Run the suite.** Expected: PASS.
- [ ] **Step 5: Implement `FixDayChips`** as specified, and add a `#Preview` with a fixed host for each phase. Build: run all tests (it compiles the app). Expected: PASS. Run lint.
- [ ] **Step 6: Commit** — `feat(trips): Fix my day chips and controller` (with the trailer).

### Task 6: Today band and editor header (C5)

**Files:**
- Modify: `Features/Trips/UI/TodayBand.swift` (`TodayBand` stop list; `TodayControls` gains the chips)
- Modify: `Features/Trips/UI/TripEditorView.swift:386-389` (the day header)
- Modify: `Features/Trips/Model/FixDayController.swift` (`FixDayHost.outside`)
- Test: create `lociTests/TodayBandFixTests.swift`

**Interfaces:**
- Consumes: `FixDayChips`, `FixDayHost` (Task 5); `StopMarkOutbox.flush(accountID:tripID:using:while:)`.
- Produces:
  - `TodayBand.listed(_ day: Loci_Trip_TripDay) -> [Loci_Trip_TripStop]` (static): OPEN stops first in day order, then the rest, at most three.
  - `FixDayHost.outside(trip: @escaping () -> Loci_Trip_TripDraft, dayID: String, isOffline: @escaping () -> Bool, adopt: @escaping (Loci_Trip_TripDraft) async -> Void, outbox: StopMarkOutbox = StopMarkOutbox(), marks: StopMarkClient = .live, accountID: @escaping () -> String = { AuthSessionManager.shared.currentUserID ?? "" }) -> FixDayHost`. It has no reading. `flush` sends the outbox's kept ticks for that trip only.
  - `TodayControls` gains `var isOffline = false` and `var onFixed: ((Loci_Trip_TripDraft) async -> Void)? = nil`, and renders `FixDayChips` under its buttons.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func aDoneOrSkippedStopIsNeverListedFirst()   // [a DONE, b SKIPPED, c OPEN, d OPEN] → ["c","d","a"]
@MainActor @Test func theBandFlushesKeptTicksForThatTripOnly() async {
  // outbox (UserDefaults suite) holds marks for t1 and t2 under account "u"; FakeMarks records
  await host.flush()
  #expect(await marks.sent.map(\.tripID) == ["t1"])
}
```

- [ ] **Step 2: Run** `TodayBandFixTests`. Expected: FAIL (compile).
- [ ] **Step 3: Implement.**
  - The band uses `listed(day)` in place of `day.stops.prefix(3)`, with `TodayControls(trip:day:showsOpen: true)` as before. Its chip host adopts nothing: the applier's cache write and list bump refresh the band.
  - In the editor, the header becomes a `VStack`: the existing `HStack`, with `TodayControls` taken out of it, then `TodayControls(trip:day:isOffline: isOffline, onFixed: { await adopt($0) })` under it. That keeps four chips out of a crowded row.
- [ ] **Step 4: Run** `TodayBandFixTests` and `TodayFirstTests`, then all tests. Expected: PASS. Run lint.
- [ ] **Step 5: Commit** — `feat(trips): Fix my day on the Today band and the editor's today header` (with the trailer).

### Task 7: Live day (C6)

**Files:**
- Modify: `Features/LiveDay/Model/LiveDayStore.swift` (a `// MARK: Fix my day` extension in the same file)
- Modify: `Features/LiveDay/UI/LiveStopSheet.swift:154-167` (the panel header)
- Modify: `Features/LiveDay/UI/LiveDayView.swift` (pass `fixPreselect` to the sheet; it is filled in Task 10)
- Test: `lociTests/LiveDayStoreTests.swift`

**Interfaces:**
- Consumes: `FixDayChips`, `FixDayHost`, `FixDayGate` (Task 5); `LiveDayStore.lastReading` (Task 4).
- Produces:
  - `LiveDayStore.flushForFix() async`: `await queue.flush()`, then `await flushTicks()`.
  - `LiveDayStore.adoptFix(_ trip: Loci_Trip_TripDraft, changed: Set<String>) async`.
    - For each changed id: remove the unsent mark from `outbox` and `unsent`, and clear `confirmed[id]`.
    - Then `queue.adopt(trip)`, which keeps the higher version and the viewer role and fires `onServerTrip`, and `scheduleRoute()`.
  - `FixDayHost.init(store: LiveDayStore)`:
    - `trip` is `store.queue.server`;
    - `isOffline` is `store.isOffline`;
    - `recentReading` is `store.lastReading`;
    - `flush` is `flushForFix`;
    - `adopt` is `adoptFix`.
  - `LiveStopSheet` gains `var fixPreselect: FixPreselect? = nil`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func aFixDropsAnUnsentTickOnAChangedStopAndKeepsTheOthers() async {
  // rig with marks failing .unavailable; mark b .done and c .done (both kept)
  await store.adoptFix(tripWith(b: .skipped, version: 2), changed: ["b"])
  #expect(store.status(ofStop: "b") == .skipped)
  #expect(rig.outbox.marks(accountID: "u", tripID: "t1").map(\.stopID) == ["c"])
  #expect(store.status(ofStop: "c") == .done)
}
@Test func theFixFlushSavesTheReorderAndSendsKeptTicks() async {
  // a pending drop and a kept tick → await store.flushForFix() → server holds the new order; outbox empty
}
```

- [ ] **Step 2: Run** `LiveDayStoreTests`. Expected: FAIL (compile).
- [ ] **Step 3: Implement.** In the panel header, under the summary line, show the chips when `LiveDayFormat.today(in: store.trip)?.id == store.dayID`: `FixDayChips(trip: store.trip, day:, host: FixDayHost(store: store), preselect: fixPreselect)`. The gate still hides them on a travel day.
- [ ] **Step 4: Run** `LiveDayStoreTests` and `LiveDayModelTests`, then all tests. Expected: PASS. Run lint.
- [ ] **Step 5: Commit** — `feat(liveday): Fix my day in the live day header; kept ticks give way to a fix` (with the trailer).

### Task 8: Live Activity reload (C7)

**Files:**
- Modify: `Features/Trips/Model/DayTimeline.swift` (`activeSlots`)
- Modify: `Features/Trips/Services/TripDayActivityController.swift`
- Modify: `Shared/TripDayAttributes.swift` (`ContentState.stopTotal`)
- Modify: `Core/Notifications/PushNotificationManager.swift:109-112`
- Modify: `Features/Trips/Model/TripEditorGate.swift:92-100` (`TripEditorActions.syncLists`)
- Modify: `Features/Trips/Services/TripEditApplier.swift` (`applied`, `TripEditUndo.undo`)
- Test: `lociTests/TripDayActivityTests.swift`, `lociTests/TripEditApplierTests.swift`, `lociTests/TripEditorTrackingTests.swift`

**Interfaces:**
- Produces:
  - `DayTimeline.activeSlots(day: Loci_Trip_TripDay, legs: [Loci_Trip_TripLeg], dayStartMinute: Int? = nil, calendar: Calendar = .current) -> [TimelineSlot]`. It drops SKIPPED stops, then numbers densely from 0 through `slots`.
  - `TripDayActivityController`:
    - `Running.slots` becomes `var`.
    - `func reload(trip: Loci_Trip_TripDraft) async`.
    - `nonisolated static func remapManualIndex(_ manual: Int?, from old: [TimelineSlot], to new: [TimelineSlot]) -> Int?`. Nil stays nil. Otherwise it returns the same stop's new index, else the first new slot starting at or after the old slot's start, else `new.count`.
    - `nonisolated static func reminderSlot(index: Int, stopID: String?, in slots: [TimelineSlot]) -> Int?`. With a stop id it returns that stop's index, or nil when the stop is gone. Without one, from an older build, it returns `index`.
    - `advance(toReminder index: Int, stopID: String? = nil, tripId: String, dayId: String, now: Date = Date()) async`.
  - `TripDayAttributes.ContentState.stopTotal: Int?`: a defaulted init parameter, decoded as optional. `progressText(of:)` prints `stopTotal ?? stopCount`. The widget file is unchanged.
  - The injected `reloadActivity: @escaping @MainActor (Loci_Trip_TripDraft) async -> Void = { await TripDayActivityController.shared.reload(trip: $0) }` goes on `TripEditorActions.init`, `TripEditApplier.init` and `TripEditUndo.init`.

**`reload(trip:)`:**
1. Return unless the running trip id matches. If the running day is gone from the trip, `end()`.
2. `new = activeSlots(...)`. If `new` is empty, `end()` and return.
3. If `new == running.slots`, return.
4. Remap `manualIndex` and assign the new slots.
5. Re-arm the fences with `fenceable(new)`, then `scheduleReminders(new)`, then `refresh()`.

**An activity already running when the app updates.** ActivityKit keeps the running activity's attributes and its last content as encoded JSON, and the updated app and widget decode them. The change stays safe because:
- **Attributes:** `TripDayAttributes` itself does not change: no field added, renamed or retyped. `stopCount` stays as it was encoded.
- **Content:** `stopTotal` is the only new `ContentState` field. It is `Int?`, with the synthesized `Codable`: no custom `CodingKeys`, and no `init(from:)` that `decode`s it, so a missing key decodes as nil. `progressText(of:)` then falls back to `stopCount`.
- **The relaunch:** `refreshOrAdopt` → `adoptIfRunning` rebuilds the slots with `activeSlots`. The next `refresh` writes a state that carries `stopTotal`, so the old activity moves over at the first update.
- **Pending reminders:** those scheduled by the old build carry no `stopId`. `reminderSlot(index:stopID: nil, ...)` falls back to their index, as before the update.

`start` and `adoptIfRunning` also use `activeSlots`, so a relaunch never brings a skipped stop back. `state(...)` sets `stopTotal: slots.count` on every state it returns. Reminders add `"stopId": next.stop.id` to `userInfo`, and the push handler passes `userInfo["stopId"] as? String`.

- [ ] **Step 1: Write the failing tests** (pure, in `TripDayActivityTests`; slots are built with the suite's `slot(_:_:start:minutes:)`)

```swift
@Test func activeSlotsDropSkippedStopsAndNumberDensely()   // [a, b SKIPPED, c] → ids ["a","c"], indexes [0,1]
@Test func aDayWithEveryStopSkippedHasNoSlots()             // → [] (reload ends the activity)
@Test func reloadKeepsTheCurrentStop() {
  // old [a,b,c,d], manual 2 (c); new = old without b
  #expect(remapManualIndex(2, from: old, to: new) == 1)
}
@Test func aSkippedCurrentStopMovesToTheNextByTime()        // manual 1 (b), b gone → 1 (c)
@Test func theLastStopSkippedRunsPastTheEnd()               // manual 3 (d), d gone → new.count; state(...).shouldEnd
@Test func noOverrideStaysOnTheSchedule()                   // remapManualIndex(nil, ...) == nil
@Test func aReminderScheduledBeforeASkipStillNamesItsStop() {
  // reminder for d sent with index 3, stopId "d"; new without b
  #expect(reminderSlot(index: 3, stopID: "d", in: new) == 2)
  #expect(reminderSlot(index: 1, stopID: "b", in: new) == nil)
  #expect(reminderSlot(index: 1, stopID: nil, in: new) == 1)
}
@Test func progressCountsTheRebuiltSlots()                  // state(slots: 3 slots, …).0.progressText(of: 5) ends "/3"
@Test func anOlderStateWithoutATotalDecodes()               // pre-update ContentState JSON (no stopTotal) decodes; progressText(of: 5) ends "/5"
@Test func runningAttributesStillDecode()                   // pre-update TripDayAttributes JSON (tripId, dayId, cityName, stopCount, startedAt) decodes unchanged
@Test func aStateRoundTripsWithItsTotal()                   // encode → decode keeps stopTotal 3
```

Call-site tests:
- In `TripEditorTrackingTests`, `syncListsReloadsTheActivityWithoutAListFlip`: old and new have the same `hasSavedAt`, and `reloadActivity` receives the new trip.
- In `TripEditApplierTests`:
  - `anAppliedEditReloadsTheActivity` (the edited trip);
  - `undoReloadsTheActivityWithTheRestoredTrip`;
  - `aReplayOlderThanTheCacheDoesNotReload`.

- [ ] **Step 2: Run** the three suites. Expected: FAIL (compile).
- [ ] **Step 3: Implement** as specified. In `syncLists`, call `reloadActivity(new)` as the first line, before the `flipped || touchesLists` guard. In `applied`, call it only when the cache write took the trip. In `undo`, call it after the restore succeeds.
- [ ] **Step 4: Run** the three suites, then all tests. Expected: PASS. Run lint.
- [ ] **Step 5: Commit** — `feat(trips): Live Activity follows trip edits and skipped stops` (with the trailer).

### Task 9: Walk (C8)

**Files:**
- Modify: `Features/Walk/Services/StopWalk.swift` (a `// MARK: - Fix my day` extension in the same file)
- Modify: `Features/Walk/Model/WalkTicks.swift`
- Modify: `Features/Walk/UI/WalkDayView.swift`, `Features/Walk/UI/WalkDayCard.swift`
- Modify: `Features/Trips/Services/TripEditApplier.swift` (`rebuildWalk` beside `reloadActivity` in `applied` and `undo`)
- Test: `lociTests/StopWalkTests.swift`, `lociTests/TripEditApplierTests.swift`

**Interfaces:**
- Consumes: `FixDayHost(store:)` (Task 7), `FixDayChips`, `FixDayGate` (Task 5), and the `reloadActivity` call sites in `applied` and `undo` (Task 8).
- Produces:
  - `rebuildWalk: @escaping @MainActor (Loci_Trip_TripDraft) async -> Void = { await StopWalk.shared.rebuild(from: $0) }` on `TripEditApplier.init` and `TripEditUndo.init`. It is called right after `reloadActivity`, so an AI edit, a fix (from any host) or an Undo all move a running walk.
  - `StopWalk.rebuild(from trip: Loci_Trip_TripDraft) async`. It returns unless the walk is running on that trip's day (`day.tripID`, `day.tripDayID`). It also returns when the rebuilt stop ids equal the current ones and the current stop is neither SKIPPED nor gone. So a DONE tick never moves a walk by this path. Otherwise:
    1. `day = WalkDay.from(trip:day:)`.
    2. Remap `leftOpen`, `reached` and `passed` by stop id.
    3. `index` follows its stop by id.
    4. If that stop is gone, or settled while `.walking`, walk to `nextIndex(after: -1, ...)` or `finish()`.
    5. In `.arrived`, run `arrived()` again so the next preview is right.
  - `nonisolated static func remap(_ indices: Set<Int>, from old: [WalkStop], to new: [WalkStop]) -> Set<Int>`.
  - `WalkTicks` gains `var trip: (() -> Loci_Trip_TripDraft)? = nil` and `var fixHost: FixDayHost? = nil`, both set by `init(store:dayID:accountID:)`.
  - `WalkDayView.fixDay(for walk: WalkDay, ticks: WalkTicks?, now: Date = Date()) -> Loci_Trip_TripDay?` (static). It needs ticks with a `fixHost`, and a trip day that is `DayTimeline.today`. Otherwise it returns nil.

- [ ] **Step 1: Write the failing tests** (`StopWalk(live: false)`; ticks read statuses from a mutable dictionary)

```swift
@Test func aSkippedCurrentStopMovesTheWalkOn() async {
  // walking to a (index 0) on [a,b,c]; status a → .skipped; rebuild(from: trip with a SKIPPED)
  #expect(walk.stops[walk.index].id == "b"); #expect(walk.phase == .walking)
}
@Test func aReplacedStopIsWalkedToByItsNewID()         // walking to b; trip replaces b with b2 → current id "b2"
@Test func theStopBeingWalkedToKeepsItsPlaceWhenAnotherIsSkipped()   // walking to c; b skipped → still c
@Test func anotherTripsFixLeavesTheWalkAlone()          // rebuild(from: other trip) → day unchanged
@Test func aDoneTickDoesNotMoveTheWalk()                 // walking to b; trip with b DONE, same ids → index and phase unchanged
// TripEditApplierTests: anAppliedEditRebuildsTheWalk, undoRebuildsTheWalkWithTheRestoredTrip (recording rebuildWalk)
@MainActor @Test func aSavedItineraryDayShowsNoChips() {
  #expect(WalkDayView.fixDay(for: sessionDay, ticks: nil) == nil)
  #expect(WalkDayView.fixDay(for: tripDay, ticks: nil) == nil)   // opened from the editor: no ticks
}
```

- [ ] **Step 2: Run** `StopWalkTests`. Expected: FAIL (compile).
- [ ] **Step 3: Implement.**
  - `WalkDayCard` takes an optional chips view above its controls.
  - `WalkDayView` passes `FixDayChips(trip: ticks.trip(), day:, host: ticks.fixHost)` when `fixDay(for:ticks:)` returns a day.
  - Add `rebuildWalk` to the applier and to Undo as specified.
  - `TripEditorView.swift:247` keeps opening the walk with no ticks.
- [ ] **Step 4: Run** `StopWalkTests`, `StopVisitTests` and `TripEditApplierTests`, then all tests. Expected: PASS. Run lint.
- [ ] **Step 5: Commit** — `feat(walk): Fix my day on a trip walk; the walk follows a fix` (with the trailer).

### Task 10: Links (C9)

**Files:**
- Modify: `Core/Routing/AppRouter.swift:119-122,195-197` (`AppLink.trip`, parse)
- Modify: `Core/Notifications/ChatPush.swift:141-143`
- Modify: `Features/Main/UI/AppLinkDestination.swift:11-12`
- Modify: `Features/LiveDay/Model/TripScreenModel.swift:37-52` (init, tab rule), `:96-117` (`adopt` opening)
- Modify: `Features/LiveDay/UI/TripScreen.swift` (init param; pass the preselect to `LiveDayView.Initial`)
- Modify: `Features/LiveDay/UI/LiveDayView.swift` (`Initial.fix` to the sheet's `fixPreselect`)
- Test: `lociTests/AppLinkTests.swift`, `lociTests/ChatPushTests.swift`, `lociTests/LiveDayModelTests.swift` (or wherever `TripScreenModel` is tested now)

**Interfaces:**
- Consumes: `FixPreselect` (Task 5), `EntitlementsStore.fixMyDay` (Task 1), `LiveStopSheet.fixPreselect` (Task 7).
- Produces:
  - `public nonisolated enum FixLinkReason: String, Sendable, Hashable { case rain, closed }`. These are the only values the server emits (`tripbrief/build.go:98,167`). Any other value parses as nil.
  - `AppLink.trip(id: String, swapStopID: String? = nil, showsOverview: Bool = false, fix: FixLinkReason? = nil)`.
  - `FixPreselect.init?(link: FixLinkReason?, swapStopID: String?)`: `rain` gives `(.raining, nil)`, and `closed` gives `(.closed, swapStopID)`.
  - `TripScreenModel.init(..., fix: FixPreselect? = nil, fixMyDay: @escaping @MainActor () -> Bool = { EntitlementsStore.shared.fixMyDay }, ...)` and `private(set) var fix: FixPreselect?`.
    - The switch is read when the first trip arrives in `adopt`, not in `init`.
    - On a cold launch from a push, the screen is made before the cached entitlement is applied. The first trip, from the cache or the server, comes after it.
  - `TripScreen(tripID:opensOn:swapStopID:dayID:fix:environment:initial:)` and `LiveDayView.Initial.fix: FixPreselect?`.

**Tab rule:**
- **`init` with a fix link** leaves `tab` as given and does not force Overview for `swap`.
- **At the first trip, in `adopt` while `tab == nil`:**
  - If `fix != nil`, `fixMyDay()` is true and the trip has a non-travel today: open `.day` on today, clear `swapStopID` and keep `fix`.
  - Otherwise, whether the switch is off or there is no today, set `fix = nil` and apply today's rule: `swap` gives Overview with its picker.
- **A link with no fix** behaves exactly as now, decided in `init`.
- **Nothing calls `FixDay`;** the chips only preselect.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func fixLinksParse() throws {   // url(_:) is a local helper: try #require(URL(string:)); lint forbids `!`
  #expect(AppLink(url: try url("loci://trips/t1?fix=rain")) == .trip(id: "t1", fix: .rain))
  #expect(AppLink(url: try url("https://lociai.fyi/trips/t1?swap=s1&fix=closed")) == .trip(id: "t1", swapStopID: "s1", fix: .closed))
  #expect(AppLink(url: try url("loci://trips/t1?fix=flood")) == .trip(id: "t1"))
}
@Test func aTripChangePushKeepsTheFix()                       // ChatPush: trip_change origin → showsOverview true, fix kept
@MainActor @Test func aFixLinkOpensTodayWithThePickerAndSendsNothing() async {
  // switch on, trip with today d2: tab == .day, store.dayID == "d2", swapStopID == nil, fix == FixPreselect(.closed, "s1")
}
@MainActor @Test func withTheSwitchOffAFixLinkIsTodaysSwapLink() async {   // Review Focus 1
  // fixMyDay: { false } → tab == .overview, swapStopID == "s1", fix == nil
}
@MainActor @Test func theSwitchIsReadWhenTheFirstTripArrives() async {
  // fixMyDay flips false → true after init and before load() → tab == .day on today, fix kept
}
@MainActor @Test func aFixLinkWithNoDayTodayFallsBackToTheSwapPicker() async
```

The `TripScreenModel` tests use a `LiveDayEnvironment` with a stub `loadTrip` and `tripCache: nil`. The environment has no FixDay client, so "sends nothing" holds by construction; assert that `loadTrip` is the only call.

- [ ] **Step 2: Run** the three suites. Expected: FAIL (compile).
- [ ] **Step 3: Implement.** Update the two pattern matches that break on the new associated value: `ChatPush.swift:142` and `AppLinkDestination.swift:11`. `PushNotificationManager.swift:145` compiles unchanged.
- [ ] **Step 4: Run** the three suites and `SessionLinkTests`, then all tests. Expected: PASS. Run lint.
- [ ] **Step 5: Commit** — `feat(routing): ?fix= links open today with the chip preselected` (with the trailer).

---

**Coverage check (design C1–C9, §2 iOS caching, §6 risks):**
- Zone gap: Task 2.
- Device day against city day: Task 5, Review Focus 2.
- Cached "on" after a flip off, and the refresh gap: Task 1.
- Queued DONE tick: Tasks 6 and 7.
- Activity indexes: Task 8.
- Walk in progress: Task 9.
- Coordinates in analytics: Tasks 4 and 5, plus Global Constraints.
- `FixChange` zero values: Task 3 renders `why`.
- Owner's main proto checkout: out of this plan, and the controller tells the owner before merge.
