# AI Trip Edits Phase 4b (iOS) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Loci iOS app shows an AI trip edit as a card where the message was typed (Discover box, Ask Loci tab box, results follow-up box, trip planner sheet, Ask Loci overlay), with Undo and "Search instead", and lists edits in Recents.

**Architecture:**

- **Wire:** a caller that can draw the card passes a `TripTurnSurface` to `SearchSessionController.start`. That puts `CLIENT_CAPABILITY_TRIP_EDIT` on the request and is stored on the envelope. `ChatStreamClient` throws a typed error for `Aborted` and for the edit cap on such a request only.
- **Model:** `TripTurn` is a pure value that folds stream events. `TripEditModel` is the card's view of a `TripEditPayload`. One applier owns the cache write, list sync, highlights and toast; one `TripEditUndo` owns Undo state, so the card and the toast cannot disagree.
- **Controller:** the turn lives on the controller (`tripTurn`), not in `SearchState`. A turn whose every event is a trip event ends "handled": the search state from before the turn is put back and none of a search's side effects run.
- **Surfaces:** one `TripTurnCards` view, mounted where the surface matches the turn's. The app never navigates on an edit.
- **Fence:** no file of the unmerged live-day branch is edited before Task 13.

**Tech Stack:** Swift 6 (strict concurrency), SwiftUI, Observation, connect-swift with `JSONCodec`, SwiftProtobuf (`LociConnectProto`, local package), Swift Testing.

**Spec:**

- Design: `/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/phase3-issue-drafts/phase4-design-ios.md`. Section 2 holds the exact copy. Where this plan differs from sections 3, 4 and 6 of the design, this plan wins (see "What changed from the design").
- Issue #195: `/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/phase3-issue-drafts/phase-4.md`.
- Code facts: `/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/phase3-issue-drafts/phase4-ios-facts.md`. Its line numbers were re-checked against this worktree and hold (the export and the worktree are identical). See "Facts addenda" for what it does not say.
- Web plan and rulings (read-only): `.worktrees/web-trip-edit/docs/superpowers/plans/2026-12-04-trip-edit-phase4a-web.md` and `.worktrees/web-trip-edit/.superpowers/sdd/2026-12-04-trip-edit-phase4a-web/progress.md`.
- Live-day file list: `/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/phase3-issue-drafts/ios-livedayfiles.txt`.
- Merged server: `/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/server-edit-engine` (the main server checkout is stale).

Work in `/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/ios-trip-edit` (branch `feat/trip-edit-ios`, base 6b3c174). Source paths below are relative to `loci/loci/`; test paths to `loci/lociTests/`.

## Global Constraints

- **Proto:** the worktree resolves `../../loci-connect-proto` to `.worktrees/loci-connect-proto` (v5.59.0-3, has every symbol). Never move, edit or regenerate it.
- **Never touch** `.worktrees/web-trip-edit` or `.worktrees/ios-live-day`: no edits, builds or git writes. Reading is fine.
- **Fenced files:** no file in `ios-livedayfiles.txt` may be edited before Task 13. For this plan that means `Features/Search/UI/SearchResultsView.swift`, `Features/Trips/UI/TripEditorView.swift`, `Features/Search/UI/Results/ResultsPage.swift`, `Core/Routing/AppRoute.swift`, `Core/Routing/AppRouter.swift`, `Core/Analytics/Analytics.swift`, `Core/Theme/LociTheme.swift`, `Core/DesignPreview.swift`, `Core/Network/ConnectTransport.swift`, `Features/Social/UI/SharedTripView.swift`. Calling into them is fine.
  - No new analytics event, theme token or design preview before Task 13.
  - Every new parameter on a type a fenced file calls must have a default, so the fenced call sites compile unchanged.
- **Tests:** Swift Testing in `loci/lociTests`. This branch has no `ServerlessRun`, so anything that reaches `ConnectTransport.shared`, `.live` or a `.shared` singleton talks to production. Every new test injects its stream, sleep, store directory (a temp directory), tracking client, `LocalCache`, `ActionToastCenter` and `TripListChanges`. No real API key, no network.
- **Test command** (run from `loci/`; other sessions build too, so the derived data path is this plan's own):

  ```bash
  cd /Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/ios-trip-edit/loci && \
  xcodebuild test -project loci.xcodeproj -scheme "loci Beta" \
    -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.2' \
    -derivedDataPath /private/tmp/claude-501/s/653231805788/scratchpad/dd-ios-trip-edit \
    -only-testing:lociTests/<SuiteName>
  ```

  - A fresh derived data path resolves every package over the network on its first build. Optionally add `-clonedSourcePackagesDirPath /Volumes/PortableSSD/.cache/dd-ios-live-day/SourcePackages` (the live-day session's checkout of the same connect-swift 1.2.3); treat that directory as read only.
  - "Run the suite" in a step means this command with that suite. "Run all tests" means `-only-testing:lociTests`.
  - If `xcrun simctl list devices booted` shows that simulator in use by another session, use `id=6FBB1C4C-6822-465D-8F43-6F71D75A219F` (iPhone 17 Pro Max, iOS 26.2).
  - The project uses synchronized folders: a new `.swift` file needs no `project.pbxproj` edit. Do not commit `project.pbxproj` changes.
- **Lint and fence:** at the end of every task from 1 to 12, run `./scripts/format.sh --lint-only` from the worktree root, then the fence check: `git diff --name-only 6b3c174 | grep -Fxf /Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/phase3-issue-drafts/ios-livedayfiles.txt`, which must print nothing. "Lint" in a step means both.
- **Lint cap:** `format.sh` runs `swiftlint --strict`, and `type_body_length` warns at 500 lines. New trip-turn code in `SearchSessionController.swift` goes in `extension SearchSessionController` blocks in the same file (`// MARK: - Trip turn`, `// MARK: - Trip recovery`): extensions do not count toward the cap and keep `private` access.
- **Regression pins:** a test marked "regression pin" passes before the change on purpose. It guards today's behaviour and has no red step.
- **No new dependency.**
- **Copy:** the exact strings of design section 2. They live once, in `TripEditCopy` (Task 3); views and tests read them from there.
- **Owner decisions (2026-12-04), binding here as on web:**
  - An applied edit stays where it was typed as the edited-trip card. The app never navigates by itself.
  - "Search instead" keeps the applied edit. The card is marked "Searched instead" and adds "Your trip keeps this change. Undo it if you didn't want it." while Undo is still possible. Undo stays available.
  - Places not found are plain text. The "Add anyway" chip is Task 12, optional.
  - "See Pro plans" (`ProGate.pricingURL`) is always shown on the edit-limit and re-plan-limit notices, Pro users included. This overrides design risk 7.
  - A stream that drops before any answer shows "Try again" with the same request id. It is never re-sent automatically.
  - No client feature flag. The pick card also shows in the composer panels. `Aborted` is retried at 2, 4 and 8 seconds, then surfaced. Cards are keyed by the request id the client sent.
- **Rulings from the web build** (each has a named test; see "Web rulings in Swift").
- **Conflicts and limits are read from the Connect code and the `X-Loci-Quota-Reason` header, never from message text.** `TripActionError`'s existing `text.contains("version")` is pre-existing and out of scope; do not copy it.
- **A request without a surface behaves byte-for-byte as today:** same capabilities, same error mapping, same lifecycle. `NearbyView`, `rerun` and `runAgain` pass no surface.

### What changed from the design

| Design | This plan | Why |
|---|---|---|
| `SearchState.tripTurn`, `startedThisTurn`, `hasAnswer`, envelope `handledTurn` ("before any start") | `SearchSessionController.tripTurn`; `TripTurn.onlyTripEvents`; envelope `tripOnly` | Ruling 2: a continued-session search sends `progress` and never `start`. The test is "every event so far is a trip event". A results page that was restored from disk has no prior state in the controller, so the turn cannot ride in `SearchState`. |
| `start(rendersTripEdit:)` | `start(surface:)` | Several composers and the planner share one controller; the turn must say whose it is. |
| `TripEditModel` state from the message | From the payload `summary` and versions | Ruling 1. |
| A drop after a trip event re-sends once | Up to two re-sends (2 s, 4 s), then settles with the cards shown and no notice | Rulings 2 and 10. |
| `APIError(connect:)` carries the limits | `TripStreamError` for a capable stream; `TripActionError.Kind.limit` | Ruling 8: `APIError` folds `Aborted` into `.conflict` and drops the code. |

### Web rulings in Swift

| # | Ruling | Applies? | How in Swift | Test (task) |
|---|---|---|---|---|
| 1 | A failed edit is judged by an empty payload `summary` (versions 0/0), never message text | Yes | `TripEditModel.init` reads `payload.summary`; the message is display only | `aFailedEditIsJudgedByTheEmptySummary` (3) |
| 2 | Re-send vs resume turns on "every event so far is a trip event" | Yes, and in more places: `streamEnded`, `streamFailed`, `resume` (foreground), `reconcileInBackground` | `TripTurn.onlyTripEvents`, persisted as `SearchEnvelope.tripOnly` | `progressEndsTheTripOnlyRun` (3); `aContinuedSessionSearchDroppedAfterProgressResumes`, `foregroundingAfterATripEditResendsWithoutAToken` (7) |
| 3 | On a replay, write the cache only when the payload trip is not older | Yes | `TripEditApplier` compares `trip.version` with the cached copy's | `aReplayOlderThanTheCacheLeavesTheCacheAlone` (4) |
| 4 | Undo twice makes one `RestoreTripVersion`; the card stays "Undone" | Yes | `TripEditUndo` sets `.undoing` before its first `await` | `undoFromTheCardAndTheToastRestoresOnce` (4) |
| 5 | Search instead twice sends one search | Yes | `searchInstead()` is synchronous and guarded on `searchedInstead` | `searchInsteadTappedTwiceSendsOneSearch` (6) |
| 6 | A pick on a deleted trip shows the error once and re-enables the rows | Yes | The failure becomes `.failed` notice; `pickedTripID` is cleared | `aPickOnADeletedTripShowsTheErrorOnceAndFreesTheRows` (6) |
| 7 | `Aborted` at 2, 4, 8 s then surfaced; a drop before any answer offers Try again, same id | Yes | Injected `sleep`; `retry()` re-sends the stored envelope unchanged | `abortedIsRetriedAtTwoFourEightThenSurfaced`, `aDropBeforeAnyAnswerOffersTryAgainAndSendsNothing` (7); `tryAgainReusesTheIdIntentAndTrip` (6) |
| 8 | Conflicts by code | Yes | `TripRPCError.isVersionConflict`; `TripStreamError` and `.limit` from code and header (a stream's header is in its trailers) | `aConflictIsReadFromTheCode` (4); `typedErrorsComeFromTheCodeAndHeader`, `theEditCapIsReadFromTheTrailers` (1) |
| 9 | A complete-only capable turn must not overwrite the saved result or the search state | Yes. Today `finish()` would write an empty `result-<session>.bin` and delete the hotel report | Handled end skips `saveResult` and restores the prior state. A `complete` with `loadFromSession`, or on a resumed request, is never "handled" | `aCompleteOnlyTurnLeavesTheSavedResultAndThePageAlone`, `aLoadFromSessionCompleteIsNotAHandledTurn` (6) |
| 10 | A drop after only `action_proposal` cards is an answer: no notice, no Try again | Yes | `TripTurn.hasCards` settles the turn quietly | `aDropAfterOnlyProposalsIsAnAnswer` (7) |

Not applicable from the web list: the Solid `flush()` rules, the bigint/`JSON.stringify` rule (Swift stores no payload in the envelope), and the bundle size budget.

### Facts addenda (not in `phase4-ios-facts.md`)

- `APIError(connect:)` maps `.aborted` to `.conflict(message)` (`Core/Network/APIError+Connect.swift:41`), so the stream's `Aborted` cannot be told from another conflict after mapping.
- `streamEnded`/`streamFailed` fall into `pollUntilFinished`, which returns at once when the envelope has no session (`SearchSessionController.swift:271`) and leaves the state `.detached` for good.
- `receive` stores every event id as `lastEventId` (:172), so after a `trip_edit` a foreground `resume` would send that id as a resume token.
- `AskLociOverlay` is drawn above `ActionToastOverlay` (`Features/Main/UI/MainTabView.swift:39,42`): a toast is hidden behind the open overlay.
- Recents rows navigate with `NavigationLink(value:)` and `ActivityDestinationView` (`RecentsView.swift:261,448`), not `AppRouter`.
- Paths the facts and design give without a folder: `Features/Search/UI/MultiCity/MultiCityResults.swift`, `Features/Trips/Model/TripEditorGate.swift`, `Features/Trips/Model/TripHistoryStore.swift`, `Features/AskLoci/Model/AskLociController.swift`.
- The deployment target is iOS 26.2.

## Review Focus

Implied by the design and rulings; each has a test in the task named.

1. **Foregrounding after an edit in a continued session.** The stored `lastEventId` is the `trip_edit`'s. Expected: the same request is re-sent with the same id and no resume token; never a resume, which can charge a search (Task 7).
2. **A results page restored from disk, then a follow-up edit.** The controller holds no prior state for it. Expected: the itinerary stays on screen and the card shows above it (Task 6 `aHandledFollowUpWithNoPriorStateLetsThePageFallBack`, Task 8 `theResultsPageShowsItsOwnSessionsTurn`).
3. **Two composers alive at once.** Discover's box and the Ask Loci tab's box share the controller. Expected: an edit typed on Discover does not show in the Ask Loci tab's panel (Task 8 `aPanelShowsOnlyItsOwnSurfacesTurn`).
4. **A replay after Undo, or after the toast has gone.** Expected: no second toast, no highlights again, and the card stays "Undone" (Task 4 `aReplayAfterUndoShowsNothingAgain`).
5. **Search instead from a composer panel, then the search starts.** `awaitingStart` was cleared by the handled turn. Expected: the search still pushes its results page, once (Task 8 `searchInsteadFromAPanelStillNavigates`, and Task 11's manual pass).

## File Structure

| File | Responsibility | Task |
|---|---|---|
| `Features/Search/Model/SearchEnvelope.swift` | Three optional fields | 1 |
| `Features/Search/Services/ChatStreamClient.swift`, `Core/Network/APIError+Connect.swift` | `TripStreamError`, quota reasons | 1 |
| `Features/Search/SearchSessionController.swift` | Request fields (1), seams (2), lifecycle (6), recovery (7) | 1, 2, 6, 7 |
| `Features/Search/Model/TripTurn.swift` (new) | `TripTurnSurface`, `TripEditModel`, `TripTurn`, `TripEditCopy` | 1, 3 |
| `Features/Trips/Services/TripEditApplier.swift` (new) | `TripEditApplier`, `TripEditUndo`, `TripEditHighlights` | 4 |
| `Features/Trips/UI/StopRow.swift` | `highlight` parameter | 4 |
| `Features/Trips/UI/TripEditCardView.swift`, `TripPickCardView.swift`, `TripNoticeView.swift` (new) | The cards | 5 |
| `Features/Trips/UI/TripActionCardView.swift`, `Features/Trips/Services/TripActionService.swift`, `Features/Trips/Model/TripActionsModel.swift`, `Features/Stays/UI/HotelReportCard.swift` | `replace_plan`, re-plan limit | 5 |
| `Features/Trips/UI/TripTurnCards.swift` (new) | The turn's cards for one surface | 8 |
| `Features/Search/UI/SearchComposer.swift`, `Features/Search/UI/MultiCity/MultiCityResults.swift`, `Features/Trips/UI/TripPlannerSheet.swift`, `Features/Discover/UI/DiscoverView.swift`, `Features/Chat/UI/AssistantView.swift` | Mount points | 8 |
| `Features/AskLoci/Model/AskLociController.swift`, `AskLociTurn.swift`, `Features/AskLoci/UI/AskLociCardView.swift`, `AskLociOverlay.swift` | Ask Loci | 9 |
| `Features/Recents/Services/RecentsAPI.swift`, `Model/ActivityEntry.swift`, `Model/ActivityDestination.swift`, `UI/RecentsView.swift` | Recents | 10 |
| `docs/ios/06-search.md`, `docs/ios/07-trips.md`, `docs/ios/15-recents.md`, the Ask Loci doc, `CHANGELOG.md` | Docs of record | 11 |
| Task 13 only: `Features/Trips/UI/TripEditorView.swift`, `Features/Search/UI/SearchResultsView.swift`, `Features/Search/UI/Results/ResultsPage.swift`, `Features/LiveDay/Model/TripScreenModel.swift`, `Core/Analytics/Analytics.swift` | Highlights, refresh, events | 13 |
| Tests: `TripEditWireTests.swift`, `TripEditTestSupport.swift`, `SearchControllerSeamTests.swift`, `TripTurnTests.swift`, `TripEditApplierTests.swift`, `TripEditCardTests.swift`, `TripTurnControllerTests.swift`, `TripTurnRecoveryTests.swift`, `TripTurnSurfaceTests.swift` (all new); `AskLociTurnTests.swift`, `AskLociControllerTests.swift`, `ActivityMappingTests.swift`, `ActivityDestinationTests.swift`, `TripActionsModelTests.swift` | | |

---

### Task 1: Wire

**Files:**
- Create: `Features/Search/Model/TripTurn.swift` (only `TripTurnSurface` in this task)
- Modify: `Features/Search/Model/SearchEnvelope.swift`, `Features/Search/SearchSessionController.swift` (`request(from:resuming:)` only), `Features/Search/Services/ChatStreamClient.swift`, `Core/Network/APIError+Connect.swift`
- Test: `TripEditWireTests.swift` (new)

**Interfaces:**
- Produces:

```swift
// TripTurn.swift
nonisolated enum TripTurnSurface: Equatable, Sendable, Codable {
  case discover, assistant, results(sessionId: String), planner(tripId: String)
}
// SearchEnvelope: new optional fields, declared with `= nil` so the memberwise init keeps its call sites
var intent: String? = nil            // "search", or nil
var surface: TripTurnSurface? = nil  // set = this request says it can draw trip edits
var tripOnly: Bool? = nil            // true while every event received so far is a trip event and one has arrived
// APIError+Connect.swift
nonisolated enum QuotaReason {
  static let editDaily = "edit_daily_limit"; static let replanDaily = "replan_daily_limit"
  static func of(_ error: ConnectError?) -> String?      // the lowercased "x-loci-quota-reason" value
}
// ChatStreamClient.swift
nonisolated enum TripStreamError: Error, Equatable, Sendable {
  case inFlight(String), editLimit(String)
  init?(_ error: ConnectError)       // nil for anything else
}
extension ChatStreamClient {
  /// What a stream that ended with a non-ok code throws. Pure.
  nonisolated static func streamError(code: Code, error: Error?, trailers: Trailers?, capable: Bool) -> Error
}
```

- **The quota reason of a stream arrives in the trailers.** connect-go writes an error's metadata into the end-stream message; connect-swift 1.2.3 decodes that error with empty metadata and hands the trailers over separately as the third element of `.complete`, which `run` drops today. So on `StreamChat` the reason is never on `ConnectError.metadata`.
- `streamError` builds one `ConnectError(code:message:exception:details:metadata:)` whose metadata is the error's own merged with the trailers, keys lowercased. With `capable` true and `TripStreamError(merged)` non-nil it returns that; otherwise `APIError(connect: merged, fallback: "The search stopped.")`, today's mapping.

- `request(from:resuming:)`: `capabilities` is `[.hotelComparison, .tripEdit]` when `envelope.surface != nil`, else `[.hotelComparison]`; `intent = .search` when `envelope.intent == "search"`. Both on resumes too.
- `TripStreamError.init?`: `.aborted` gives `.inFlight(message ?? "Still working on your last message. Try again in a moment.")`; `.resourceExhausted` with `QuotaReason.editDaily` gives `.editLimit(message ?? "You've used today's AI edits. You can still edit the trip by hand, or try again tomorrow.")`.
- `ChatStreamClient.run`: the `.complete` branch binds the trailers (`case let .complete(code, error, trailers)`) and, after its existing `.ok`, unauthenticated and `.canceled` checks, throws `Self.streamError(code: code, error: error, trailers: trailers, capable: request.capabilities.contains(.tripEdit))`.
- `APIError(connect:)`: two new cases under `.resourceExhausted`, `edit_daily_limit` and `replan_daily_limit`, giving `.custom(error.message ?? <fallback>)`. The re-plan fallback is "You've used today's AI re-plans. Try again tomorrow." The existing reader is replaced by `QuotaReason.of`.

- [ ] **Step 1: Write the failing tests**

```swift
struct TripEditWireTests {
  @Test func theProtoHasTheTripEditSymbols() {   // regression pin
    #expect(Loci_Chat_ClientCapability.tripEdit.rawValue == 2)
    #expect(Loci_Chat_ChatIntent.search.rawValue == 2)
    #expect(Loci_Assistant_AssistantCapability.tripEdit.rawValue == 1)
    var payload = Loci_Chat_TripEditPayload(); payload.appliedVersion = 4
    #expect(payload.appliedVersion == 4)
  }
  @Test func aSurfaceAddsTheCapabilityAndWithoutItTheRequestIsTodays() async {
    var envelope = SearchEnvelope(requestId: "r", query: "add a cafe", startedAt: .now, finished: false, notified: false)
    #expect(await SearchSessionController.request(from: envelope, resuming: false).capabilities == [.hotelComparison])
    envelope.surface = .discover
    envelope.intent = "search"
    let request = await SearchSessionController.request(from: envelope, resuming: false)
    #expect(request.capabilities == [.hotelComparison, .tripEdit])
    #expect(request.intent == .search)
    envelope.sessionId = "s1"; envelope.lastEventId = "e3"
    let resumed = await SearchSessionController.request(from: envelope, resuming: true)
    #expect(resumed.capabilities == [.hotelComparison, .tripEdit] && resumed.intent == .search)
  }
  @Test func anEnvelopeStoredByAnOlderBuildDecodes() throws {
    let old = #"{"requestId":"r","query":"q","startedAt":0,"finished":false,"notified":false}"#
    let envelope = try JSONDecoder().decode(SearchEnvelope.self, from: Data(old.utf8))
    #expect(envelope.surface == nil && envelope.intent == nil && envelope.tripOnly == nil)
  }
  @Test func aSurfaceSurvivesTheStore() { /* save an envelope with .results(sessionId: "s1") to a temp SearchStore, load it, expect equal */ }
  @Test func typedErrorsComeFromTheCodeAndHeader() {
    #expect(TripStreamError(ConnectError(code: .aborted, message: "anything at all", exception: nil)) == .inFlight("anything at all"))
    #expect(TripStreamError(ConnectError(code: .aborted, message: nil, exception: nil)) == .inFlight("Still working on your last message. Try again in a moment."))
    // metadata ["X-Loci-Quota-Reason": ["edit_daily_limit"]] -> .editLimit(server message, or the fallback copy)
    // .resourceExhausted with "free_daily_limit", and .failedPrecondition -> nil
  }
  @Test func theEditCapIsReadFromTheTrailers() {
    let wire = ConnectError(code: .resourceExhausted, message: "m", exception: nil, details: [], metadata: [:])
    let trailers: Trailers = ["X-Loci-Quota-Reason": ["edit_daily_limit"]]
    #expect(ChatStreamClient.streamError(code: .resourceExhausted, error: wire, trailers: trailers, capable: true) as? TripStreamError == .editLimit("m"))
    #expect(ChatStreamClient.streamError(code: .resourceExhausted, error: wire, trailers: trailers, capable: false) as? APIError == .custom("m"))   // today's mapping
    #expect(ChatStreamClient.streamError(code: .aborted, error: nil, trailers: nil, capable: false) as? APIError == .conflict(nil))
  }
  @Test func theApplyPathKeepsTheLimitCopy() {
    // APIError(connect:) with replan_daily_limit and no message -> .custom("You've used today's AI re-plans. Try again tomorrow.")
    // free_daily_limit and fair_use keep today's strings
  }
}
```

- [ ] **Step 2: Run the suite `TripEditWireTests`.** Expected: FAIL to compile (`surface` is not a member).
- [ ] **Step 3: Implement the interfaces above.**
- [ ] **Step 4: Run `TripEditWireTests` and `HotelCompareTests`.** Expected: PASS; `HotelCompareTests` is unchanged.
- [ ] **Step 5: Lint, then commit** `feat(search): say when a request can draw trip edits`.

---

### Task 2: Controller seams

No behaviour change. This makes `SearchSessionController` testable without the network.

**Files:**
- Modify: `Features/Search/SearchSessionController.swift`
- Create (tests): `TripEditTestSupport.swift`, `SearchControllerSeamTests.swift`

**Interfaces:**
- Produces:

```swift
// SearchSessionController
typealias EventStream = @Sendable (Loci_Chat_ChatRequest) -> AsyncThrowingStream<Loci_Chat_StreamEvent, Error>
init(
  store: SearchStore = SearchStore(),
  events: @escaping EventStream = { ChatStreamClient().events($0) },
  notify: @escaping @Sendable (SessionLink, Bool, String) async -> Void = { await SearchNotifier().post(link: $0, succeeded: $1, query: $2) },
  session: @escaping @Sendable (String) async -> Loci_Chat_ChatSession? = SearchSessionController.liveSession,   // GetChatSession, nil on failure
  sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
  capture: @escaping @MainActor (AnalyticsEvent, [String: Any]) -> Void = { Analytics.capture($0, $1) },
  now: @escaping @MainActor () -> Date = Date.init,
  primesPush: Bool = true
)
func backgroundTimeExpired()   // was private; "also the tests' stand-in for iOS suspending the app" 
func waitUntilIdle() async     // returns when no reader runs and no re-send or poll is pending (tests)

// TripEditTestSupport.swift
enum TripEditTestSupport {}                      // the `file_name` lint wants a type named after the file
final class FakeChatStream: @unchecked Sendable {
  enum Step { case event(Loci_Chat_StreamEvent), fail(any Error), hang }   // .hang ends when the reader is cancelled: onTermination finishes the continuation
  init(_ scripts: [[Step]])                      // one script per call, in order; a script with no .fail/.hang ends cleanly
  var requests: [Loci_Chat_ChatRequest] { get }  // every request opened
  var events: SearchSessionController.EventStream { get }
}
enum TripEvents {   // beside SearchStateTests' `Events`
  static func tripEdit(_ payload: Loci_Chat_TripEditPayload, message: String = "", id: String) -> Loci_Chat_StreamEvent
  static func tripPick(_ candidates: [Loci_Chat_TripCandidate], message: String = "Which trip do you mean?", id: String) -> Loci_Chat_StreamEvent
  static func proposal(_ id: String, tripID: String, eventID: String) -> Loci_Chat_StreamEvent
  static func progress(_ stage: String, id: String) -> Loci_Chat_StreamEvent
  static func payload(tripID: String = "t1", prior: Int64, applied: Int64, summary: String = "", added: [String] = [], changed: [String] = [],
                      unresolved: [(query: String, city: String, day: Int32)] = [], awaitsOwner: Bool = false,
                      trip: Loci_Trip_TripDraft? = nil) -> Loci_Chat_TripEditPayload
  static func trip(id: String = "t1", title: String = "Lisbon", version: Int64, stops: [(id: String, name: String, day: Int32)] = []) -> Loci_Trip_TripDraft
}
@MainActor struct ControllerHarness {
  let controller: SearchSessionController; let stream: FakeChatStream; let store: SearchStore
  var slept: [Duration] { get }                  // what the injected sleep was asked for; it returns at once and moves the harness clock forward by that much
  var notified: [SessionLink] { get }            // what the injected notify was asked to post
  var sessionReads: Int { get }                  // calls to the session seam
  var captured: [AnalyticsEvent] { get }         // what the injected capture was given
  /// `envelope` is saved to the store before the controller is built, as if the app had been suspended mid-turn.
  init(_ scripts: [[FakeChatStream.Step]], envelope: SearchEnvelope? = nil,
       session: @escaping @Sendable (String) async -> Loci_Chat_ChatSession? = { _ in nil })
}
```

- The `session` seam replaces the three direct `chat.getChatSession` calls (`checkServer`, `fetchStoredResult`, `state(for:)`). The `sleep` seam replaces the `Task.sleep` in `pollUntilFinished`. The `now` seam replaces `Date()` in `start` (`startedAt`), the poll deadline and `reconcileInBackground`; the harness's `now` is a clock that every `sleep` advances, so a poll with no answer reaches its deadline at once instead of spinning for ten real minutes.
- Never call `waitUntilIdle()` while a `.hang` script is open: it does not return. `primesPush: false` skips the `PushPrimer` task. The `capture` seam replaces the direct `Analytics.capture(.itineraryFinished, ...)` in `finish()`; `Analytics.swift` is fenced and its `capture` is live whenever the test host started analytics. The harness uses a fresh temp directory for `SearchStore`, recording `notify` and `capture` closures, and `primesPush: false`.
- Tests always call `start(..., useDefaultProfile: false)`, because the profile lookup is a network call.

- [ ] **Step 1: Write the failing tests**

```swift
@MainActor struct SearchControllerSeamTests {   // all three are regression pins
  @Test func aScriptedSearchCompletesAsBefore() async throws {
    let h = ControllerHarness([[.event(Events.start("s1", domain: .accommodation)), .event(Events.hotels(["A"], id: "e1")), .event(Events.complete("s1", id: "e2"))]])
    try await h.controller.start(query: "hotels in Porto", useDefaultProfile: false)
    await h.controller.waitUntilIdle()
    #expect(h.controller.state.status == .completed)
    #expect(h.controller.state.hotels.count == 1)
    #expect(h.controller.startedLink?.sessionId == "s1")
    #expect(h.store.loadEnvelope() == nil)
    #expect(h.stream.requests.count == 1)
  }
  @Test func aDropWithASessionPollsTheStoredSession() async throws {
    // script: start("s1"), then .fail(APIError.network("x")); the session seam answers a session with currentItinerary updated now
    // expect status == .completed, and requests.count == 1 (no second stream)
  }
  @Test func aDropWithNoSessionIsStillTheOldFailure() async throws {
    // script: [.fail(APIError.network("x"))], no surface -> status == .failed(...), requests.count == 1
  }
  @Test func aPollWithNoAnswerGivesUpAtTheDeadline() async throws {
    // script: start("s1"), then .fail(APIError.network("x")); the session seam returns nil
    // waitUntilIdle() returns; status == .failed("This search didn't finish. Try it again."); slept is not empty and is finite
  }
}
```

- [ ] **Step 2: Run `SearchControllerSeamTests`.** Expected: FAIL to compile.
- [ ] **Step 3: Add the seams and `waitUntilIdle`; write the test support file.**
- [ ] **Step 4: Run `SearchControllerSeamTests`, `SearchStateTests`, `HotelCompareTests`, `TripProposalStreamTests`, `MultiCitySearchStateTests`.** Expected: PASS.
- [ ] **Step 5: Lint, then commit** `refactor(search): inject the stream, the session read and the clock`.

---

### Task 3: Model

**Files:**
- Modify: `Features/Search/Model/TripTurn.swift`
- Test: `TripTurnTests.swift` (new)

**Interfaces:**
- Consumes: `TripTurnSurface` (Task 1), `TripEvents` (Task 2).
- Produces:

```swift
nonisolated struct TripEditModel: Equatable, Sendable {
  enum State: Equatable, Sendable { case applied, unchanged, notFound, failed }
  struct Stop: Equatable, Sendable, Identifiable { let id: String; let name: String; let dayNumber: Int }
  let key: String                 // the request id (chat) or "tripID:appliedVersion" (Ask Loci)
  let tripID: String; let tripTitle: String?; let state: State
  let summary: String             // payload.summary, else the event message: display only
  let added: [Stop]; let changed: [Stop]; let unresolved: [Loci_Chat_UnresolvedPlace]
  let awaitsOwner: Bool; let priorVersion: Int64; let appliedVersion: Int64
  let trip: Loci_Trip_TripDraft?  // nil for a co-planner
  var canUndo: Bool { get }       // state == .applied && !awaitsOwner && trip != nil
  init(_ payload: Loci_Chat_TripEditPayload, message: String, key: String)
}
nonisolated struct TripTurn: Equatable, Sendable {
  enum Notice: Equatable, Sendable { case editLimit(String), inFlight(String), dropped(String), failed(String) }
  var requestId: String; var text: String; var surface: TripTurnSurface
  var edit: TripEditModel?
  var pick: [Loci_Chat_TripCandidate] = []; var pickTitle = ""; var pickedTripID: String?
  var proposals: [Loci_Chat_ActionProposal] = []
  var searchedInstead = false
  var notice: Notice?
  var onlyTripEvents = true       // this request: false once any event other than trip_edit, trip_pick, action_proposal, complete or error arrives
  var received = 0                // events of this request
  var done = false                // this request's complete arrived
  var hasCards: Bool { get }      // edit != nil || !pick.isEmpty || !proposals.isEmpty
  var showsHandledCopy: Bool { get }  // done && onlyTripEvents && !hasCards && notice == nil
  var isVisible: Bool { get }     // hasCards || notice != nil || showsHandledCopy
  var pickedTitle: String? { get }
  init(requestId: String, text: String, surface: TripTurnSurface)
  mutating func fold(_ event: Loci_Chat_StreamEvent)
  mutating func begin(requestId: String)   // a continuation: new id, onlyTripEvents = true, received = 0, done = false, notice = nil; cards stay
  static func isTripEvent(_ payload: Loci_Chat_StreamEvent.OneOf_Payload) -> Bool   // tripEdit, tripPick, actionProposal
}
nonisolated enum TripEditCopy {   // every string of design section 2, one constant or function each
  static let handled = "That's already been handled."
  static let failedFallback = "I couldn't work that change out. Nothing was changed."
  static let pickFallback = "Which trip do you mean?"
  static let dropped = "The connection dropped before Loci answered. Try again."
  static func title(_ edit: TripEditModel) -> String
  static func stopLine(_ stop: TripEditModel.Stop) -> String             // "LX Factory · Day 2"
  static func unresolvedLine(_ place: Loci_Chat_UnresolvedPlace) -> String  // "\"Pasteis de Belem\" in Lisbon, day 2"; "\"X\"" when neither is set
  static func candidateLine(_ candidate: Loci_Chat_TripCandidate) -> String // "Lisbon · 3 days · Saved"; "Porto · 1 day · Draft"
  static func picked(_ title: String) -> String                          // "You picked Lisbon."
  static func replacePlan(_ action: Loci_Chat_ReplacePlanAction, summary: String) -> String
  static let planReplaced = "Plan replaced."
  // plus the remaining fixed strings: titles, the not-found lines, co-planner line, Undo lines, toast lines, Searched instead lines, limit fallbacks, replace-plan note and buttons
}
```

- **State order (ruling 1):** versions differ gives `.applied`; else `unresolved` non-empty gives `.notFound`; else `payload.summary.isEmpty` gives `.failed`; else `.unchanged`. `message` never decides the state.
- **Stops:** `added`/`changed` are the payload ids looked up in `payload.trip` (name, and the `dayNumber` of the day that holds the stop). Ids the trip does not hold are dropped. In `added` wins when an id is in both.
- **`fold`:** `tripEdit` replaces `edit` (key = `requestId` of the turn at the time the *first* edit arrived; a continuation's replay keeps the card's key). `tripPick` sets `pick` and `pickTitle` (`event.message`, else the fallback). `actionProposal` appends once per proposal id. `complete` sets `done`. Any other payload except `error` clears `onlyTripEvents`. Every event increments `received`.

- [ ] **Step 1: Write the failing tests**

```swift
struct TripTurnTests {
  @Test func anAppliedEditNamesItsStopsFromTheTrip() {
    let trip = TripEvents.trip(version: 4, stops: [("s1", "Cafe A Brasileira", 1), ("s2", "LX Factory", 2)])
    let edit = TripEditModel(TripEvents.payload(prior: 3, applied: 4, summary: "Added 1 stop.", added: ["s1"], changed: ["s2", "gone"], trip: trip), message: "", key: "r1")
    #expect(edit.state == .applied && edit.canUndo)
    #expect(edit.added == [.init(id: "s1", name: "Cafe A Brasileira", dayNumber: 1)])
    #expect(edit.changed.map(\.id) == ["s2"])
    #expect(TripEditCopy.stopLine(edit.changed[0]) == "LX Factory · Day 2")
    #expect(TripEditCopy.title(edit) == "Trip updated")
  }
  @Test func aFailedEditIsJudgedByTheEmptySummary() {   // ruling 1
    let failed = TripEditModel(TripEvents.payload(prior: 0, applied: 0), message: "Some new wording from the server", key: "r1")
    #expect(failed.state == .failed && failed.summary == "Some new wording from the server" && !failed.canUndo)
    let unchanged = TripEditModel(TripEvents.payload(prior: 3, applied: 3, summary: "It's already on day 2."), message: "I couldn't work that change out. Nothing was changed.", key: "r1")
    #expect(unchanged.state == .unchanged)
  }
  @Test func placesNotFoundWinOverNothingToChange() { /* versions equal + one unresolved -> .notFound; unresolvedLine gives "\"Pasteis de Belem\" in Lisbon, day 2" and "\"X\"" */ }
  @Test func aCoPlannerCannotUndo() { /* awaitsOwner, no trip -> canUndo == false */ }
  @Test func aReplayedEditReplacesTheCardAndKeepsItsKey() {
    var turn = TripTurn(requestId: "r1", text: "add a cafe", surface: .discover)
    turn.fold(TripEvents.tripEdit(TripEvents.payload(prior: 3, applied: 4, summary: "a"), id: "e1"))
    turn.begin(requestId: "r2")
    turn.fold(TripEvents.tripEdit(TripEvents.payload(prior: 3, applied: 4, summary: "b"), id: "e9"))
    #expect(turn.edit?.key == "r1" && turn.edit?.summary == "b")
  }
  @Test func aPickTakesItsTitleFromTheMessage() { /* candidates set; pickTitle == message, or the fallback when empty; candidateLine strings */ }
  @Test func aProposalIsKeptOnce() { /* the same proposal id folded twice -> proposals.count == 1 */ }
  @Test func progressEndsTheTripOnlyRun() {   // ruling 2
    var turn = TripTurn(requestId: "r1", text: "more food", surface: .results(sessionId: "s1"))
    turn.fold(TripEvents.progress("Planning", id: "e1"))
    #expect(!turn.onlyTripEvents)
    var edit = TripTurn(requestId: "r1", text: "add a cafe", surface: .results(sessionId: "s1"))
    edit.fold(TripEvents.tripEdit(TripEvents.payload(prior: 3, applied: 4), id: "e1"))
    edit.fold(Events.complete("", id: "e2"))
    #expect(edit.onlyTripEvents && edit.done)
  }
  @Test func aTurnWithOnlyCompleteShowsTheHandledLine() { /* fold complete -> showsHandledCopy, isVisible; TripEditCopy.handled == "That's already been handled." */ }
  @Test func theCopyIsTheDesigns() { /* one #expect per fixed string of design section 2, including "Couldn't find those places", "Nothing was changed.", "Couldn't find", "These weren't added. Check the spelling, or add them on the trip page." and "Plan replaced." */ }
}
```

- [ ] **Step 2: Run `TripTurnTests`.** Expected: FAIL to compile.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run `TripTurnTests`.** Expected: PASS.
- [ ] **Step 5: Lint, then commit** `feat(search): the trip turn and the edited-trip card's model`.

---

### Task 4: Apply, Undo, highlights

**Files:**
- Create: `Features/Trips/Services/TripEditApplier.swift`
- Modify: `Features/Trips/UI/StopRow.swift`
- Test: `TripEditApplierTests.swift` (new)

**Interfaces:**
- Consumes: `TripEditModel` (Task 3); `TripTrackingClient`, `TripListCache.refreshAll`, `TripListChanges`, `LocalCache`, `ActionToastCenter`, `TripRPCError.isVersionConflict` (existing).
- Produces:

```swift
nonisolated enum StopHighlight: Equatable, Sendable { case added, changed }

@MainActor @Observable final class TripEditHighlights {
  static let shared = TripEditHighlights()
  static let lifetime: Duration = .seconds(600)
  init(now: @escaping () -> Date = Date.init)
  func set(tripID: String, added: [String], changed: [String], version: Int64)
  func clear(tripID: String)
  func kind(tripID: String, stopID: String) -> StopHighlight?   // nil once expired; added wins
  func version(_ tripID: String) -> Int64?                      // the trip version the rings belong to
  func first(_ tripID: String) -> String?                       // the first highlighted stop id, for the scroll
}

@MainActor @Observable final class TripEditUndo {
  nonisolated enum Status: Equatable, Sendable { case idle, undoing, undone, stale, failed }   // nonisolated: the card layout compares it off the main actor
  static let shared = TripEditUndo()
  init(client: TripTrackingClient = .live, cache: LocalCache = .shared, toasts: ActionToastCenter = .shared,
       changes: TripListChanges = .shared, highlights: TripEditHighlights = .shared,
       tripChanged: @escaping @MainActor () -> Void = { AskLociController.shared.tripChanged() })
  func status(_ key: String) -> Status
  func undo(_ edit: TripEditModel) async
}

@MainActor final class TripEditApplier {
  static let live = TripEditApplier()
  init(undo: TripEditUndo = .shared, client: TripTrackingClient = .live, cache: LocalCache = .shared,
       toasts: ActionToastCenter = .shared, changes: TripListChanges = .shared, highlights: TripEditHighlights = .shared,
       tripChanged: @escaping @MainActor () -> Void = { AskLociController.shared.tripChanged() })
  func applied(_ edit: TripEditModel) async
}
// StopRow
var highlight: StopHighlight? = nil
```

- **`applied`:** does nothing unless `edit.state == .applied` and `edit.trip != nil`.
  1. Cache (ruling 3): write `LocalCache` `.trip` only when the cached copy is absent or `edit.trip.version >= cached.version`. This runs on every call, replays included.
  2. Once per `edit.key` (a plain `Set` on the applier), and only when `undo.status(edit.key) == .idle`: set highlights (`version: edit.appliedVersion`), `await TripListCache.refreshAll(using: client, cache: cache)`, `changes.bump()`, `tripChanged()`, then `toasts.show("Trip updated", actionTitle: "Undo") { await undo.undo(edit) }` when `edit.canUndo`. The order is the one `TripEditorActions.syncLists` uses: "all" before the bump.
  - **Owner decision (2026-12-04), toast time:** 6 s, `ActionToastCenter`'s default. Web's 8 s is not copied.
- **`undo`:** returns unless the status is `.idle` or `.failed`; sets `.undoing` before its first `await` (ruling 4). Calls `client.restoreVersion(edit.tripID, edit.priorVersion, edit.appliedVersion)`.
  - Success: `.undone`; write the returned trip to the cache; `refreshAll`, `bump`, `tripChanged()`; clear highlights; `toasts.show("Change undone")`.
  - `error.isVersionConflict` (ruling 8, code only): `.stale`; `toasts.show("This trip has changed since. Use History on the trip to go back.")`.
  - Anything else: `.failed`.
- **`StopRow`:** with `highlight` set, a 2 pt ring in an existing colour (`Color.lociSuccess` for added, `Color.lociCoral` for changed; `lociForest` and `lociCoral` are the same value, and `LociTheme.swift` is fenced so no new token) and an accessibility value "Added by Loci" or "Changed by Loci". Nothing passes it before Task 13.

- [ ] **Step 1: Write the failing tests** (the suite builds a `TripTrackingClient` whose `restoreVersion` and `list` are recording closures and whose other closures fail the test; a `LocalCache` in a temp directory; an `ActionToastCenter` whose sleep never returns during the test (`{ _ in try await Task.sleep(for: .seconds(60)) }`, as `TripEditorTrackingTests` does: an instant sleep expires the toast at the test's first `await`); fresh `TripListChanges` and `TripEditHighlights`. The `list` closure records `await MainActor.run { changes.count }` into `countsAtList`)

```swift
@MainActor struct TripEditApplierTests {
  @Test func anAppliedEditWritesTheTripRefreshesAllThenBumpsAndOffersUndo() async {
    // edit: prior 3, applied 4, added ["s1"], trip v4
    await applier.applied(edit)
    #expect(await cache.get(Loci_Trip_TripDraft.self, kind: .trip, id: "t1")?.value.version == 4)
    #expect(countsAtList == [0] && changes.count == 1)  // "all" was fetched before the signal
    #expect(tripChangedCount == 1)
    #expect(highlights.kind(tripID: "t1", stopID: "s1") == .added)
    #expect(toasts.current?.message == "Trip updated" && toasts.current?.actionTitle == "Undo")
  }
  @Test func anEditThatChangedNothingDoesNothing() async { /* .unchanged, .notFound, .failed: no cache write, no bump, no toast */ }
  @Test func aCoPlannersEditShowsNoToast() async { /* awaitsOwner, no trip */ }
  @Test func aReplayOlderThanTheCacheLeavesTheCacheAlone() async {   // ruling 3
    try? await cache.put(TripEvents.trip(version: 5), kind: .trip, id: "t1")
    await applier.applied(editAtVersion4)
    #expect(await cache.get(Loci_Trip_TripDraft.self, kind: .trip, id: "t1")?.value.version == 5)
  }
  @Test func aReplayOfTheSameRequestShowsNothingAgain() async {
    await applier.applied(edit); toasts.dismiss(); highlights.clear(tripID: "t1")
    await applier.applied(edit)
    #expect(toasts.current == nil && highlights.kind(tripID: "t1", stopID: "s1") == nil && bumpCount == 1)
  }
  @Test func undoSendsThePriorVersionAgainstTheAppliedOne() async {
    await undo.undo(edit)
    #expect(restoreCalls == [.init(tripID: "t1", version: 3, base: 4)])
    #expect(undo.status("r1") == .undone)
    #expect(highlights.kind(tripID: "t1", stopID: "s1") == nil)
    #expect(toasts.current?.message == "Change undone")
  }
  @Test func undoFromTheCardAndTheToastRestoresOnce() async {   // ruling 4
    await applier.applied(edit)
    #expect(toasts.current?.actionTitle == "Undo")     // the toast path is really there
    async let card: Void = undo.undo(edit)
    async let toast: Void = toasts.performAction()
    _ = await (card, toast)
    #expect(restoreCalls.count == 1 && undo.status("r1") == .undone)
  }
  @Test func aConflictIsReadFromTheCode() async {   // ruling 8
    // restoreVersion throws TripRPCError(code: .failedPrecondition, message: "nothing about versions here")
    #expect(undo.status("r1") == .stale)
    #expect(toasts.current?.message == "This trip has changed since. Use History on the trip to go back.")
    // TripRPCError(code: .internalError, message: "trip version conflict") -> .failed, and a second undo is allowed
  }
  @Test func aReplayAfterUndoShowsNothingAgain() async {   // Review Focus 4
    await applier.applied(edit); await undo.undo(edit); toasts.dismiss()
    await TripEditApplier(/* a new applier, same undo: as after a relaunch of the surface */).applied(edit)
    #expect(toasts.current == nil && undo.status("r1") == .undone)
  }
  @Test func highlightsExpireAfterTenMinutes() { /* injected clock: set, advance 601 s, kind == nil; added wins over changed */ }
}
```

- [ ] **Step 2: Run `TripEditApplierTests`.** Expected: FAIL to compile.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run `TripEditApplierTests` and `ActionToastTests`.** Expected: PASS.
- [ ] **Step 5: Lint, then commit** `feat(trips): apply an AI edit to the caches and offer Undo`.

---

### Task 5: Cards and errors

**Files:**
- Create: `Features/Trips/UI/TripEditCardView.swift`, `TripPickCardView.swift`, `TripNoticeView.swift`
- Modify: `Features/Trips/UI/TripActionCardView.swift`, `Features/Trips/Services/TripActionService.swift`, `Features/Trips/Model/TripActionsModel.swift`, `Features/Stays/UI/HotelReportCard.swift` (`addState`'s exhaustive switch: `.limited(text)` maps to `.failed(text)`)
- Test: `TripEditCardTests.swift` (new), `TripActionsModelTests.swift`

**Interfaces:**
- Consumes: `TripEditModel`, `TripTurn.Notice`, `TripEditCopy` (Task 3); `TripEditUndo` (Task 4); `QuotaReason` (Task 1).
- Produces:

```swift
// Pure layouts, so the cards are tested without rendering
nonisolated struct TripEditCardLayout: Equatable, Sendable {
  enum Button: Equatable, Sendable { case openTrip, undo, searchInstead }
  let title: String; let lines: [String]; let buttons: [Button]
  init(_ edit: TripEditModel, undo: TripEditUndo.Status, searchedInstead: Bool, offersSearch: Bool)
}
nonisolated struct TripNoticeLayout: Equatable, Sendable {
  enum Button: Equatable, Sendable { case tryAgain, searchInstead, plans }
  let message: String; let buttons: [Button]
  init(_ notice: TripTurn.Notice, offersSearch: Bool)
}
struct TripEditCardView: View {
  init(edit: TripEditModel, searchedInstead: Bool = false, undo: TripEditUndo = .shared,
       onSearchInstead: (() -> Void)? = nil, onOpenTrip: @escaping (String) -> Void)
}
struct TripPickCardView: View {
  init(title: String, candidates: [Loci_Chat_TripCandidate], pickedTripID: String?, isBusy: Bool, onPick: @escaping (String) -> Void)
}
struct TripNoticeView: View {
  init(notice: TripTurn.Notice, onRetry: @escaping () -> Void, onSearchInstead: (() -> Void)?)
}
// TripActionService.swift: add `case limit` to `TripActionError.Kind`, and its branch to `userMessage`
// TripActionsModel.CardState
case limited(String)                                   // a refused re-plan: the card stays, with the plans link
// TripActionCardView
nonisolated static func confirmTitle(_ kind: Loci_Chat_TripAction.OneOf_Kind?) -> String   // "Replace plan" for .replacePlan, else today's
nonisolated static func dismissTitle(_ kind: Loci_Chat_TripAction.OneOf_Kind?, isSuggestion: Bool) -> String  // "Keep my plan" for .replacePlan
// both are pure and `nonisolated`, because `TripEditCardTests` is a nonisolated suite
```

- **`TripEditCardView`:** `offersSearch` is `onSearchInstead != nil`.
- **`TripEditCardLayout.lines`**, per state, before the Undo and Searched-instead lines below are appended:

  | State | Lines |
  |---|---|
  | `.failed` | `[summary]` (the server's message, else the fallback); the card has no separate title, `title == ""` |
  | `.notFound` | title "Couldn't find those places"; the `unresolvedLine` of each place; "Nothing was changed."; the summary when it is not empty |
  | `.unchanged` | `[summary]` |
  | `.applied` | the trip title when set; the summary; "Added" and one `stopLine` per added stop, when any; "Changed" and one `stopLine` per changed stop, when any; when places were not found: "Couldn't find", one `unresolvedLine` each, then "These weren't added. Check the spelling, or add them on the trip page." |

- **`TripEditCardLayout`** follows the table in design section 2, in this order of rules:
  - `.failed`: buttons `[.searchInstead]`.
  - `.notFound`: buttons `[.searchInstead, .openTrip]`. `.unchanged`: `[.openTrip, .searchInstead]`.
  - `.applied`: `[.openTrip, .undo, .searchInstead]`; `.undo` only when `edit.canUndo` and the status is `.idle` or `.failed`.
  - Undo status: `.undoing` adds "Undoing…"; `.undone` reads "Undone. Your trip is back to how it was." with `[.openTrip]` only; `.stale` adds the History line with `[.openTrip]`; `.failed` adds "Couldn't undo. Try again."
  - `awaitsOwner` adds the co-planner line and never `.undo`.
  - `searchedInstead` or `!offersSearch` removes `.searchInstead`. `searchedInstead` adds "Searched instead", and adds "Your trip keeps this change. Undo it if you didn't want it." only when `edit.canUndo` and the status is neither `.undone` nor `.stale`.
- **`TripNoticeLayout`:** `.editLimit` gives `[.searchInstead, .plans]`; `.inFlight`, `.dropped` and `.failed` give `[.tryAgain]`. `.plans` is always present for `.editLimit` (owner decision).
- **`TripPickCardView`:** rows are disabled by `isBusy || pickedTripID != nil` alone. It keeps no tapped guard of its own: a guard in view state would never reset, and after a failed pick the controller clears `pickedTripID` so the rows must work again (ruling 6). The controller's `pick` guard already stops a double send. With `pickedTripID` set it reads `TripEditCopy.picked(title)`.
- **`TripActionError.init(_:fallback:)`:** check first, before the existing switch: `.resourceExhausted` with `QuotaReason.of(error) == QuotaReason.replanDaily` gives kind `.limit` and `message = error.message ?? "You've used today's AI re-plans. Try again tomorrow."`. `userMessage` for `.limit` is `message`.
- **`TripActionsModel.apply`** and **`AskLociController.confirm`** (the latter in Task 9) set `.limited(error.message)` for kind `.limit`. `cards` keeps a limited card. Adding the case makes the compiler flag every exhaustive switch over `CardState`; treat `.limited` like `.failed` there (`grep -rn "CardState" loci/loci`).
- **`TripActionCardView`:** `.limited(text)` shows the text and `Link("See Pro plans", destination: ProGate.pricingURL)`, and leaves Confirm enabled. For `.replacePlan` the body is `TripEditCopy.replacePlan(action, summary: proposal.summary)`, with "You can get your current plan back from History." under it, and the two button titles above. A `.replacePlan` card in state `.applied` reads "Plan replaced." (`TripEditCopy.planReplaced`). The planner's list filters applied cards out (`TripActionsModel.cards`), so that line shows in `TripTurnCards` and as the fallback note of Ask Loci's `settleCard` when the server sends no confirmation (Task 9).

- [ ] **Step 1: Write the failing tests**

```swift
struct TripEditCardTests {
  @Test func eachStateHasItsTitleAndButtons() {
    #expect(TripEditCardLayout(applied, undo: .idle, searchedInstead: false, offersSearch: true).buttons == [.openTrip, .undo, .searchInstead])
    #expect(TripEditCardLayout(failed, undo: .idle, searchedInstead: false, offersSearch: true).buttons == [.searchInstead])
    #expect(TripEditCardLayout(notFound, undo: .idle, searchedInstead: false, offersSearch: true).buttons == [.searchInstead, .openTrip])
    #expect(TripEditCardLayout(unchanged, undo: .idle, searchedInstead: false, offersSearch: true).title == "Nothing to change")
  }
  @Test func theLinesAreTheDesigns() {
    // notFound with one place and summary "s": lines == ["\"Pasteis de Belem\" in Lisbon, day 2", "Nothing was changed.", "s"], title "Couldn't find those places"
    // applied (title "Lisbon", summary "Added 1 stop.", one added, one changed, one not found):
    //   ["Lisbon", "Added 1 stop.", "Added", "Cafe A Brasileira · Day 1", "Changed", "LX Factory · Day 2", "Couldn't find", "\"X\"",
    //    "These weren't added. Check the spelling, or add them on the trip page."]
    // applied with nothing added, changed or missing: ["Lisbon", "Added 1 stop."]
  }
  @Test func undoneLeavesOnlyOpenTrip() { /* .undone: lines contain "Undone. Your trip is back to how it was."; buttons == [.openTrip] */ }
  @Test func aStaleTripPointsAtHistory() { /* .stale: the History sentence of design section 2; buttons == [.openTrip] */ }
  @Test func searchedInsteadKeepsUndoAndSaysSo() {
    let layout = TripEditCardLayout(applied, undo: .idle, searchedInstead: true, offersSearch: true)
    #expect(layout.buttons == [.openTrip, .undo])
    #expect(layout.lines.contains("Searched instead"))
    #expect(layout.lines.contains("Your trip keeps this change. Undo it if you didn't want it."))
    #expect(!TripEditCardLayout(applied, undo: .undone, searchedInstead: true, offersSearch: true).lines.contains { $0.hasPrefix("Your trip keeps") })
    #expect(!TripEditCardLayout(coPlanner, undo: .idle, searchedInstead: true, offersSearch: true).lines.contains { $0.hasPrefix("Your trip keeps") })
  }
  @Test func askLociOffersNoSearch() { /* offersSearch: false -> no .searchInstead in any state */ }
  @Test func theEditLimitAlwaysOffersThePlans() {
    #expect(TripNoticeLayout(.editLimit("x"), offersSearch: true).buttons == [.searchInstead, .plans])
    #expect(TripNoticeLayout(.dropped(TripEditCopy.dropped), offersSearch: true).buttons == [.tryAgain])
  }
  @Test func aRefusedRePlanIsALimitByCodeAndHeader() {
    // ConnectError(.resourceExhausted, metadata replan_daily_limit, message nil) -> kind .limit, the fallback copy
    // .resourceExhausted with no header -> .other; .failedPrecondition unchanged
  }
  @Test func replacePlanHasItsOwnButtons() {
    #expect(TripActionCardView.confirmTitle(.replacePlan(.init())) == "Replace plan")
    #expect(TripActionCardView.dismissTitle(.replacePlan(.init()), isSuggestion: false) == "Keep my plan")
    // replacePlan(dayCount 3, stopCount 12, summary "") == "Replace your plan with this: 3 days, 12 stops."
    #expect(TripEditCopy.planReplaced == "Plan replaced.")
  }
}
// TripActionsModelTests
@Test func aRePlanLimitKeepsTheCard() async { /* the service throws kind .limit -> state == .limited(message), cards still holds the proposal */ }
```

- [ ] **Step 2: Run `TripEditCardTests` and `TripActionsModelTests`.** Expected: FAIL to compile.
- [ ] **Step 3: Implement the layouts, the three views, the error kind and the card changes.** Views use the existing `MuseBubble`, `MusePillButtonStyle` and colour tokens.
- [ ] **Step 4: Run `TripEditCardTests`, `TripActionsModelTests`, `TripProposalsTests`, `HotelCompareTests`.** Expected: PASS.
- [ ] **Step 5: Lint, then commit** `feat(trips): edited-trip, pick and notice cards; the re-plan limit`.

---

### Task 6: Controller lifecycle

**Files:**
- Modify: `Features/Search/SearchSessionController.swift`
- Test: `TripTurnControllerTests.swift` (new); `TripEditTestSupport.swift` (a spy applier in the harness)

**Interfaces:**
- Consumes: Tasks 1 to 4.
- Produces (and `ControllerHarness` gains `var applied: [TripEditModel]`, filled by the injected `applied` closure):

```swift
// SearchSessionController
private(set) var tripTurn: TripTurn?
var currentSurface: TripTurnSurface? { get }       // the surface of the current or last request
init(/* Task 2 */, applied: @escaping @MainActor (TripEditModel) async -> Void = { await TripEditApplier.live.applied($0) })
func start(query: String, /* existing */ tripId: String? = nil, surface: TripTurnSurface? = nil) async throws
@discardableResult func searchInstead() -> Bool    // synchronous; false when it was a no-op
func pick(tripID: String)                          // synchronous
func retry()                                       // synchronous
nonisolated struct FinishPlan: Equatable, Sendable { var savesResult, countsItinerary, promptsReview, notifies: Bool }
nonisolated static func finishPlan(handled: Bool, completed: Bool, hasResult: Bool, isViewing: Bool, notified: Bool, isRegistered: Bool, hasLink: Bool) -> FinishPlan
```

- **`start` with a surface** makes a new `TripTurn(requestId:text:surface:)` (replacing any old one) and stores `surface` on the envelope. Without a surface it sets `tripTurn = nil`. Either way it also remembers `prior`: the current `state` when `sessionId != nil`, `state.sessionId == sessionId` and the state is not active; else nil.
- **`receive`**, when the envelope has a surface: `tripTurn.fold(event)` first, then `envelope.tripOnly = turn.onlyTripEvents && turn.received > 0` (saved with the envelope), then the existing reduce. A `tripEdit` whose model is `.applied` calls `applied(model)` as the **last** statement of `receive`, after the reduce and the envelope save: `applied` awaits a network read, and a `start()` during it must not find an old event still waiting to be reduced into the new search.
- **Handled end.** A `complete` is handled when all hold: the envelope has a surface, the request was sent without a resume token, `turn.onlyTripEvents`, and `!complete.loadFromSession`. Then:
  - `state = prior ?? SearchState()`, `startedLink` untouched;
  - the envelope is marked finished and cleared from disk; the background task ends;
  - none of `saveResult`, `itineraryFinished`, the review prompt or the notification runs.
  - An unhandled `complete` goes through `finish()` exactly as today. `finish()` takes its four decisions from `finishPlan(...)` (`handled: false` reproduces today's conditions).
- **Continuations** reuse the in-memory envelope (its profile, city, session and coordinates), so none awaits anything before opening the stream. Each is a no-op while `state.isActive`.
  - `searchInstead()`: needs `tripTurn`, `!searchedInstead`. Sets `searchedInstead = true`, `turn.begin(requestId: new)`, envelope: new id, `intent = "search"`, `tripId = nil`, `tripOnly = nil`, `lastEventId = nil`.
  - `pick(tripID:)`: needs `tripTurn`, `pickedTripID == nil`. Sets `pickedTripID`, `turn.begin(requestId: new)`, envelope: new id, `tripId = tripID`, `tripOnly = nil`, `lastEventId = nil`.
  - `retry()`: needs a notice of `.inFlight`, `.dropped` or `.failed`. Calls `turn.begin(requestId:)` with the **same** id and re-sends the envelope with the same id, intent and trip id (web P2), after setting `tripOnly = nil` and `lastEventId = nil`.
  - All three clear `tripOnly` and `lastEventId` because a foreground `resume` decides from the stored envelope.
  - Each continuation also sets `finished = false`, `notified = false` and `startedAt = now()`, then `store.save(envelope)` before opening the stream. The handled end left the envelope finished and off disk; without this the continuation's search would skip `finish()` (no saved result, no `itineraryFinished`, no notification, a background task never ended), could not be resumed after a suspension, and would poll against a stale start time.
  - Each sets a fresh streaming `state` the way `start` does (keeping `prior`) and opens `request(from: envelope, resuming: false)`.
- **A failure on a turn that already shows cards.** When the envelope has a surface, `turn.onlyTripEvents`, and `turn.hasCards`, a thrown error that is not a `TripStreamError` and not a network drop (Task 7 owns those), or an `error` event, becomes `notice = .failed(error.userMessage)`, clears `pickedTripID` when this request was a pick, restores `state = prior ?? SearchState()` and finishes like a handled end. It never sets `.failed` on the search state, because the results page's `FailureRail` offers "Run the search again", a charged search without the capability. With no cards yet, the failure takes today's path unchanged.
- The Search-instead-from-a-panel case navigates like any search once `start` arrives (web P11, accepted there for the dashboard): the "Searched instead" card is then not seen on Discover or the Ask Loci tab. Record it in the pull request.

- [ ] **Step 1: Write the failing tests** (every test: `useDefaultProfile: false`, then `await h.controller.waitUntilIdle()`)

```swift
@MainActor struct TripTurnControllerTests {
  @Test func aHandledTurnEndsWithTheCardAndNoSearchSideEffects() async throws {
    let h = ControllerHarness([[.event(TripEvents.tripEdit(appliedPayload, id: "e1")), .event(Events.complete("", id: "e2"))]])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.edit?.state == .applied)
    #expect(h.controller.state.status == .idle && h.controller.startedLink == nil)
    #expect(h.applied.map(\.key) == [h.stream.requests[0].requestID])
    #expect(h.notified.isEmpty && h.captured.isEmpty && h.store.loadEnvelope() == nil)
  }
  @Test func theFinishPlanSkipsEverythingForAHandledTurn() {
    #expect(SearchSessionController.finishPlan(handled: true, completed: true, hasResult: true, isViewing: true, notified: false, isRegistered: false, hasLink: true)
      == .init(savesResult: false, countsItinerary: false, promptsReview: false, notifies: false))
    #expect(SearchSessionController.finishPlan(handled: false, completed: true, hasResult: true, isViewing: false, notified: false, isRegistered: false, hasLink: true)
      == .init(savesResult: true, countsItinerary: true, promptsReview: false, notifies: true))
  }
  @Test func aHandledFollowUpPutsThePageBack() async throws {
    // run a search to completion in session s1 (hotels), then start(query: "add a cafe", sessionId: "s1", surface: .results(sessionId: "s1")) with [tripEdit, complete]
    #expect(h.controller.state.sessionId == "s1" && h.controller.state.hotels.count == 1 && h.controller.state.status == .completed)
    #expect(h.controller.tripTurn?.surface == .results(sessionId: "s1"))
  }
  @Test func aHandledFollowUpWithNoPriorStateLetsThePageFallBack() async throws {   // Review Focus 2
    // a fresh controller (nothing in state), start(sessionId: "s9", surface: .results(sessionId: "s9")) with [tripEdit, complete]
    #expect(h.controller.state.sessionId == nil)          // the page's own restored copy shows again
    #expect(h.controller.tripTurn?.edit != nil)
  }
  @Test func aCompleteOnlyTurnLeavesTheSavedResultAndThePageAlone() async throws {   // ruling 9
    // search s1 to completion; note the bytes of result-s1.bin in h.store.directory
    // start(query: "do that again", sessionId: "s1", surface: .results(sessionId: "s1")) with [complete("", id: "e9")]
    #expect(try Data(contentsOf: resultURL) == before)
    #expect(h.controller.state.hotels.count == 1)
    #expect(h.controller.tripTurn?.showsHandledCopy == true)
    #expect(h.captured.count == 1)                       // the first search only: finish() did not run again on the state put back
    // no assert on `notified`: it depends on the live PushRegistration read
  }
  @Test func aLoadFromSessionCompleteIsNotAHandledTurn() async throws {   // ruling 9, the other side
    // a stored envelope {sessionId "s1", lastEventId "e2", surface .discover, tripOnly false}; sceneDidBecomeActive() resumes it;
    // the replay is only [complete with loadFromSession = true]; the session seam returns a stored itinerary
    #expect(h.stream.requests[0].resumeToken == "e2")
    #expect(h.controller.state.status == .completed && h.controller.state.itinerary != nil)
    #expect(h.controller.state.sessionId == "s1")        // not put back to an empty state as a handled turn would be
    // and without a resume, so the loadFromSession clause is what decides: a fresh controller,
    // start(query: "more", sessionId: "s1", useDefaultProfile: false, surface: .results(sessionId: "s1")) streaming one complete built inline
    // with complete.sessionID = "s1" and complete.loadFromSession = true (Events.complete has no such parameter); the session seam returns an itinerary
    #expect(fresh.controller.state.status == .completed && fresh.controller.state.sessionId == "s1")
    #expect(FileManager.default.fileExists(atPath: fresh.store.directory.appending(path: "result-s1.bin").path))
  }
  @Test func aSearchFromACapableBoxIsStillASearch() async throws {
    // [start("s1"), hotels, complete], surface: .discover -> status .completed, startedLink set, result saved, tripTurn?.isVisible == false
  }
  @Test func aNewTypedMessageClearsTheOldCard() async throws { /* a handled turn, then start() again -> tripTurn has no edit before the first event */ }
  @Test func searchInsteadSendsASearchWithANewIdAndKeepsTheCard() async throws {
    // scripts: [tripEdit, complete], [start("s2"), complete]
    h.controller.searchInstead(); await h.controller.waitUntilIdle()
    let second = h.stream.requests[1]
    #expect(second.intent == .search && second.requestID != h.stream.requests[0].requestID && second.tripID.isEmpty)
    #expect(second.message == "add a cafe" && second.capabilities.contains(.tripEdit))
    #expect(h.controller.tripTurn?.searchedInstead == true && h.controller.tripTurn?.edit != nil)
  }
  @Test func searchInsteadTappedTwiceSendsOneSearch() async throws {   // ruling 5
    #expect(h.controller.searchInstead()); #expect(!h.controller.searchInstead()); await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 2)
  }
  @Test func aPickResendsTheMessageWithTheTrip() async throws {
    // scripts: [tripPick([t1, t2]), complete], [tripEdit(t2 payload), complete]
    h.controller.pick(tripID: "t2"); h.controller.pick(tripID: "t1"); await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 2 && h.stream.requests[1].tripID == "t2" && h.stream.requests[1].intent == .unspecified)
    #expect(h.controller.tripTurn?.pickedTripID == "t2" && h.controller.tripTurn?.edit?.tripID == "t2")
  }
  @Test func aPickOnADeletedTripShowsTheErrorOnceAndFreesTheRows() async throws {   // ruling 6
    // scripts: [tripPick, complete], [.fail(APIError.notFound("That trip is gone."))]
    h.controller.pick(tripID: "t2"); await h.controller.waitUntilIdle()
    #expect(h.controller.tripTurn?.notice == .failed("That trip is gone."))
    #expect(h.controller.tripTurn?.pickedTripID == nil && h.controller.tripTurn?.pick.count == 2)
    #expect(h.controller.state.failureMessage == nil && h.stream.requests.count == 2)
  }
  @Test func tryAgainReusesTheIdIntentAndTrip() async throws {   // ruling 7, web P2
    // scripts: [tripEdit, complete], [.fail(APIError.custom("boom"))], [start("s2"), complete]
    h.controller.searchInstead(); await h.controller.waitUntilIdle()      // fails: notice .failed
    h.controller.retry(); await h.controller.waitUntilIdle()
    #expect(h.stream.requests[2].requestID == h.stream.requests[1].requestID)
    #expect(h.stream.requests[2].intent == .search && h.stream.requests[2].tripID.isEmpty)
  }
  @Test func aReplayedEditIsHandedToTheApplierWithTheSameKey() async throws {
    // scripts: [tripEdit(id: "e1"), Events.error("boom", id: "e2")] (a card is showing, so the error is a .failed notice), [tripEdit(id: "e9"), complete]
    h.controller.retry(); await h.controller.waitUntilIdle()
    let r1 = h.stream.requests[0].requestID
    #expect(h.applied.map(\.key) == [r1, r1] && h.stream.requests[1].requestID == r1)
  }
  @Test func searchInsteadFinishesAsASearch() async throws {
    // scripts: [tripEdit, complete], [start("s2", domain: .accommodation), hotels, complete("s2")]
    #expect(h.controller.searchInstead()); await h.controller.waitUntilIdle()
    #expect(FileManager.default.fileExists(atPath: h.store.directory.appending(path: "result-s2.bin").path))
    #expect(h.captured == [.itineraryFinished] && h.store.loadEnvelope() == nil)
  }
  @Test func aContinuationIsOnDiskWhileItRuns() async throws {
    // scripts: [tripPick, complete], [.hang]; pick(tripID: "t2"); do not wait
    // h.store.loadEnvelope(): finished == false, notified == false, tripId == "t2", a new requestId, startedAt == the harness clock's now
    // then h.controller.stop() so the hang ends
  }
  @Test func aSearchInsteadNamesItsSession() async throws {
    // scripts: [tripEdit, complete], [start("s2", domain: .general), complete]; after the handled turn startedLink == nil
    h.controller.searchInstead(); await h.controller.waitUntilIdle()
    #expect(h.controller.startedLink?.sessionId == "s2")
  }
  @Test func aRequestWithoutASurfaceBehavesAsToday() async throws {   // regression pin
    // no surface, stream [proposal, complete]: tripTurn == nil, state.status == .completed, state.proposals.count == 1
  }
}
```

- [ ] **Step 2: Run `TripTurnControllerTests`.** Expected: FAIL to compile.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run `TripTurnControllerTests`, `SearchControllerSeamTests`, `SearchStateTests`, `HotelCompareTests`, `TripProposalStreamTests`.** Expected: PASS.
- [ ] **Step 5: Lint, then commit** `feat(search): a trip turn ends as a card, not as a search`.

---

### Task 7: Controller recovery

**Files:**
- Modify: `Features/Search/SearchSessionController.swift`
- Test: `TripTurnRecoveryTests.swift` (new)

**Interfaces:**
- Consumes: Task 6; `TripStreamError` (Task 1); the `sleep` and `session` seams (Task 2).
- Produces:

```swift
nonisolated static let inFlightWaits: [Duration] = [.seconds(2), .seconds(4), .seconds(8)]
nonisolated static let resendWaits: [Duration] = [.seconds(2), .seconds(4)]
```

Every rule below applies only when the envelope has a surface. Without one, each path is today's.

| Where | Condition | What happens |
|---|---|---|
| `streamFailed` | `TripStreamError.inFlight` | Wait `inFlightWaits[n]`, re-send the same request (same id, no resume token). After the third wait fails: `notice = .inFlight(message)`, settle. |
| `streamFailed` | `TripStreamError.editLimit` | `notice = .editLimit(message)`, settle. Nothing is re-sent. |
| `streamEnded`, or `streamFailed` with `APIError.network` | `turn.onlyTripEvents && turn.received > 0` (this request's own events; the same fact as `envelope.tripOnly == true`) | Wait `resendWaits[n]`, re-send the same request with the same id and no resume token. After two re-sends still drop: settle with the cards shown and **no notice** (rulings 2, 10). |
| same | `turn.received == 0`, no session | `notice = .dropped(TripEditCopy.dropped)`, settle. Nothing is re-sent (ruling 7). |
| same | `turn.received == 0`, with a session | One `checkServer` (it completes the search if the session has a result newer than the start); if it finds none, `notice = .dropped(...)`, settle. **Owner decision (2026-12-04), drop in a continued session:** one free session read, then "Try again". Web shows the notice at once; iOS does not copy that. |
| same | a search event has arrived (`!turn.onlyTripEvents`) | Today's path: `.detached`, poll or resume (ruling 2). |
| `resume` (foreground) | `envelope.tripOnly == true`, with or without a session | Re-send without a token, as above. Never `resumeToken` (Review Focus 1). If the app was relaunched, the turn is rebuilt from the envelope (`requestId`, `query`, `surface`) and the replay fills it. |
| `resume` | no event yet (`lastEventId == nil`) | The two `received == 0` rows above, replacing "The search was interrupted before it started." for a capable request. |
| `reconcileInBackground` | `tripOnly == true`, or no event yet | Return `true` and do nothing: no failure state, no notification, the envelope stays for the foreground. |

- **In `resume`, the capable rows run before the existing `sessionId == nil` guard.** An edit typed on Discover or the Ask Loci tab has no session (a handled turn sends no `start`), and today's guard would fail it as "interrupted before it started".
- **The rows test this request's events, never `hasCards`.** A continuation carries the earlier cards, so `hasCards` is true for a "Search instead" that has received nothing. Re-sending that automatically would be a second charged search, because the server ignores the request id of a search. With `received == 0` it gets the "Try again" rows.
- An automatic re-send (the Aborted retry or the re-send after a drop) does not reset `received`, `onlyTripEvents` or `tripOnly`: the request is the same one. Only `TripTurn.begin(requestId:)` resets them.
- "Settle" is the handled end of Task 6: `state = prior ?? SearchState()`, envelope finished and cleared from disk but kept in memory for `retry()`.
- A re-send or retry that is waiting counts as busy for `waitUntilIdle()`. `stop()` and a new `start()` cancel a pending wait.

- [ ] **Step 1: Write the failing tests**

```swift
@MainActor struct TripTurnRecoveryTests {
  @Test func theWaitsArePinned() {   // regression pin of the two constants
    #expect(SearchSessionController.inFlightWaits == [.seconds(2), .seconds(4), .seconds(8)])
    #expect(SearchSessionController.resendWaits == [.seconds(2), .seconds(4)])
  }
  @Test func abortedIsRetriedAtTwoFourEightThenSurfaced() async throws {   // ruling 7
    let busy: [FakeChatStream.Step] = [.fail(TripStreamError.inFlight("Still working on your last message. Try again in a moment."))]
    let h = ControllerHarness([busy, busy, busy, busy])
    try await h.controller.start(query: "add a cafe", useDefaultProfile: false, surface: .discover)
    await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 4 && Set(h.stream.requests.map(\.requestID)).count == 1)
    #expect(h.slept == [.seconds(2), .seconds(4), .seconds(8)])
    #expect(h.controller.tripTurn?.notice == .inFlight("Still working on your last message. Try again in a moment."))
    #expect(h.controller.state.failureMessage == nil)
  }
  @Test func anAbortedRetryThatAnswersShowsTheCard() async throws { /* [busy], [tripEdit, complete] -> 2 requests, edit set, no notice */ }
  @Test func theEditLimitIsANoticeAndNothingIsResent() async throws {
    // [.fail(TripStreamError.editLimit("limit text"))] -> notice == .editLimit("limit text"), requests.count == 1, state.failureMessage == nil
  }
  @Test func aDropBeforeAnyAnswerOffersTryAgainAndSendsNothing() async throws {   // ruling 7
    // [.fail(APIError.network("x"))], surface .discover -> notice == .dropped(TripEditCopy.dropped), requests.count == 1, slept.isEmpty
    // then retry() with [tripEdit, complete] -> requests[1].requestID == requests[0].requestID
  }
  @Test func searchInsteadDroppedBeforeAnyEventIsNeverResent() async throws {   // ruling 7: a re-sent search is charged twice
    // scripts: [tripEdit, complete], [.fail(APIError.network("x"))]
    h.controller.searchInstead(); await h.controller.waitUntilIdle()
    #expect(h.stream.requests.count == 2 && h.slept.isEmpty)
    #expect(h.controller.tripTurn?.notice == .dropped(TripEditCopy.dropped) && h.controller.tripTurn?.edit != nil)
  }
  @Test func foregroundingDuringASearchInsteadWithNoEventYetSendsNothing() async throws {
    // scripts: [tripEdit, complete], [.hang]; searchInstead(); the stored envelope now has tripOnly == nil and lastEventId == nil
    // suspend as iOS does: sceneDidEnterBackground(), backgroundTimeExpired() (it cancels the reader, which ends the .hang),
    // then sceneDidBecomeActive() and only now waitUntilIdle()
    #expect(h.stream.requests.count == 2 && h.controller.tripTurn?.notice == .dropped(TripEditCopy.dropped))
  }
  @Test func aDropBeforeAnyAnswerInASessionReadsTheSessionOnce() async throws {
    // sessionId "s1", [.fail(network)], the session seam counts calls and returns nil -> one call, notice .dropped, requests.count == 1
    // with the seam returning a fresh itinerary -> status .completed, no notice
  }
  @Test func aDropAfterATripEditResendsWithTheSameIdAndNoToken() async throws {   // Review Focus 1, in a continued session
    // sessionId "s1", scripts: [tripEdit(id: "e1"), .fail(network)], [tripEdit(id: "e9"), complete]
    #expect(h.stream.requests.count == 2)
    #expect(h.stream.requests[1].requestID == h.stream.requests[0].requestID && h.stream.requests[1].sessionID == "s1")
    #expect(h.stream.requests[1].resumeToken.isEmpty)
    #expect(h.sessionReads == 0 && h.applied.count == 2 && h.controller.tripTurn?.notice == nil)
  }
  @Test func aStreamThatEndsWithoutCompleteAfterATripEditResends() async throws { /* [tripEdit] (clean end), [tripEdit, complete] -> 2 requests, no token */ }
  @Test func aDropAfterOnlyProposalsIsAnAnswer() async throws {   // ruling 10
    // scripts: [proposal("p1"), .fail(network)], [.fail(network)], [.fail(network)]
    #expect(h.stream.requests.count == 3)
    #expect(h.controller.tripTurn?.notice == nil && h.controller.tripTurn?.proposals.count == 1)
    #expect(!h.controller.state.isActive && h.controller.state.failureMessage == nil)
  }
  @Test func aContinuedSessionSearchDroppedAfterProgressResumes() async throws {   // ruling 2
    // sessionId "s1", surface .results(sessionId: "s1"), script [progress(id: "e1"), .fail(network)]; the session seam returns a fresh itinerary
    #expect(h.stream.requests.count == 1)                 // never re-sent: that would be a second charged search
    #expect(h.controller.state.status == .completed && h.controller.tripTurn?.notice == nil)
  }
  @Test func foregroundingAfterATripEditResendsWithoutAToken() async throws {   // Review Focus 1
    // save an envelope {sessionId "s1", lastEventId "e1", surface .results("s1"), tripOnly true} in the store, build the controller on it,
    // script [tripEdit, complete]; call sceneDidBecomeActive()
    #expect(h.stream.requests.count == 1 && h.stream.requests[0].resumeToken.isEmpty && h.stream.requests[0].requestID == "r1")
    #expect(h.controller.tripTurn?.edit != nil)
  }
  @Test func foregroundingAfterADiscoverEditResendsWithoutAToken() async throws {
    // envelope {no session, requestId "r1", lastEventId "e1", surface .discover, tripOnly true}; script [tripEdit, complete]; sceneDidBecomeActive()
    #expect(h.stream.requests.count == 1 && h.stream.requests[0].resumeToken.isEmpty && h.stream.requests[0].requestID == "r1")
    #expect(h.controller.tripTurn?.edit != nil && h.controller.state.failureMessage == nil)
  }
  @Test func foregroundingAfterASearchEventStillResumes() async throws {
    // envelope {sessionId "s1", lastEventId "e2", surface .discover, tripOnly false}; script [complete("s1", id: "e3")]
    // -> requests[0].resumeToken == "e2", status == .completed
  }
  @Test func aBackgroundRefreshLeavesATripTurnAlone() async throws {
    // envelope {sessionId "s1", lastEventId "e1", surface, tripOnly true}: reconcileInBackground() == true, notified.isEmpty, the envelope is still in the store
  }
  @Test func withoutASurfaceAbortedIsTodaysFailure() async throws {   // regression pin
    // no surface, [.fail(APIError.conflict("x"))] -> status .failed, requests.count == 1, slept.isEmpty
  }
}
```

- [ ] **Step 2: Run `TripTurnRecoveryTests`.** Expected: FAIL.
- [ ] **Step 3: Implement the table.**
- [ ] **Step 4: Run `TripTurnRecoveryTests`, `TripTurnControllerTests`, `SearchControllerSeamTests`, `SearchStateTests`.** Expected: PASS.
- [ ] **Step 5: Lint, then commit** `feat(search): re-send a trip turn, never resume it`.

---

### Task 8: Surfaces

**Files:**
- Create: `Features/Trips/UI/TripTurnCards.swift`
- Modify: `Features/Search/UI/SearchComposer.swift`, `Features/Search/UI/MultiCity/MultiCityResults.swift`, `Features/Trips/UI/TripPlannerSheet.swift`, `Features/Chat/UI/AssistantView.swift`
- Test: `TripTurnSurfaceTests.swift` (new)

**Interfaces:**
- Consumes: Tasks 3 to 7.
- Produces:

```swift
struct TripTurnCards: View {
  init(surface: TripTurnSurface, showsProposals: Bool = true, pageQuery: String? = nil,
       onOpenTrip: ((String) -> Void)? = nil,          // nil: AppRouter.shared.open(.trip(id:))
       onSearchStarted: @escaping () -> Void = {})
  /// The traveller's words to show as a user bubble above the cards; nil when the page already shows them.
  nonisolated static func typedText(_ turn: TripTurn, pageQuery: String?) -> String?
  nonisolated static func turn(_ turn: TripTurn?, for surface: TripTurnSurface) -> TripTurn?   // the turn when it is this surface's and isVisible
  nonisolated static func proposals(_ turn: TripTurn, stayProposalID: String?) -> [Loci_Chat_ActionProposal]
}
// SearchComposer
var tripSurface: TripTurnSurface = .discover
nonisolated static func surface(sessionId: String?, tripSurface: TripTurnSurface) -> TripTurnSurface   // .results(sessionId:) when sessionId is set
/// The next value of `awaitingStart`, given the last thing that happened to the composer.
nonisolated enum StartWait: Equatable, Sendable { case sent, searchInstead, started, stoppedStreaming, failedToStart }
nonisolated static func awaitsStart(_ current: Bool, after change: StartWait) -> Bool   // sent, searchInstead -> true; started, stoppedStreaming, failedToStart -> false
// TripPlannerSheet
nonisolated static func isOurs(surface: TripTurnSurface?, runningTripId: String?, tripId: String) -> Bool
nonisolated static func adopts(_ edit: TripEditModel?, tripId: String) -> Loci_Trip_TripDraft?
```

- **`TripTurnCards`** reads `SearchSessionController.shared.tripTurn` and draws, in order: the typed-text user bubble (results pages only, see the owner decision below), the edit card, the pick card, the notice, the proposal cards in server order (when `showsProposals`), then `TripEditCopy.handled` when `showsHandledCopy`.
  - Search instead calls `controller.searchInstead()`, and `onSearchStarted()` only when that returns true, so a no-op tap does not leave the composer waiting for a start. Pick calls `controller.pick(tripID:)`. Try again calls `controller.retry()`. `isBusy` for the pick card is `controller.state.isActive`.
  - Open trip calls `onOpenTrip` when given, else `AppRouter.shared.open(.trip(id:))`, which compiles before and after live-day.
  - A proposal card applies with `TripActionsModel.forTrip(proposal.tripID).applyReadingVersion(...)` reading `TripAPI.trip(id:)`'s version, then `AskLociController.shared.tripChanged()`: the pattern of `ChatHotelReportCard.apply` (`Features/Stays/UI/HotelReportCard.swift:154-159`). `isSuggestion` is `turn.edit?.awaitsOwner == true`.
  - `proposals(_:stayProposalID:)` leaves out the hotel report's own proposal, which the report card already draws. The id passed is `controller.state.stayProposal?.id`.
- **`SearchComposer`:** passes `surface: Self.surface(sessionId:tripSurface:)` to `controller.start`. The body becomes a `VStack` with `TripTurnCards(surface:onSearchStarted: { awaitingStart = true })` above the field, shown only when `sessionId == nil` (a results page draws its turn in the transcript). Add `.onChange(of: controller.state.isActive) { _, active in if !active { awaitingStart = Self.awaitsStart(awaitingStart, after: .stoppedStreaming) } }`, so a handled turn does not leave `awaitingStart` set for a later, unrelated `startedLink`. Every write of `awaitingStart` goes through `awaitsStart`, the two catch blocks of `start()` included (`.failedToStart`).
- **`AssistantView`:** its composer passes `tripSurface: .assistant`. `DiscoverView` needs no change (the default). `SearchResultsView` needs no change: its composer has a `sessionId`.
- **`MultiCityResults`:** `TripTurnCards(surface: .results(sessionId: state.sessionId ?? ""), pageQuery: state.query)` above the existing content, when `state.sessionId` is set. This covers both a live page and one restored from disk.
- **`TripPlannerSheet`:**
  - `send()` passes `surface: .planner(tripId: trip.id)`.
  - `isOurs` becomes `Self.isOurs(surface: controller.currentSurface, runningTripId: controller.currentTripId, tripId: trip.id)`: when the request has a surface, true only for `.planner(tripId: trip.id)`; when it has none, today's rule (the running trip id is this trip's). A pick of this trip made from Discover has this trip's id and is not the planner's.
  - `TripTurnCards(surface: .planner(tripId: trip.id), showsProposals: false, onOpenTrip: { id in dismiss(); if id != trip.id { AppRouter.shared.open(.trip(id: id)) } })` above its card list. The sheet already sits on the trip, and `AppRouter.open` would push the same trip again under it; this is what the sheet's hotel card does (`TripPlannerSheet.swift:122-126`). Its own list keeps drawing the proposals. `collect()` also collects `controller.tripTurn?.proposals` when the turn is this surface's, because a handled turn puts the search state back.
  - `.onChange(of: controller.tripTurn?.edit)`: `if let next = Self.adopts(edit, tripId: trip.id) { onTripChanged(next) }`. `adopts` returns the edit's trip only for an `.applied` edit on this trip. A replay carries the trip as it is now, so after an Undo a replayed edit hands the restored trip to `onTripChanged`; that is harmless and intended.
  - Add `.actionToastHost()` to the sheet's `NavigationStack`.
  - Update the type's doc comment: an edit can now change the trip without a tap.
- Inside `MultiCityResults` the cards sit in the transcript's agent bubble, so a card bubble is nested there. Check it in Task 11's manual pass; if it reads badly, draw the cards with a plain background on that surface only.
- **Owner decision (2026-12-04), the typed message on a results page:** a user bubble with the typed text shows above the card.
  - After a handled follow-up the search state is put back, so the transcript's own user bubble is the original query again. `TripTurnCards` therefore draws `MuseBubble(role: .user) { Text(text) }` as its first row when `Self.typedText(turn, pageQuery:)` is non-nil.
  - `typedText` returns `turn.text` only for a `.results` surface, when `pageQuery` is non-nil and differs from `turn.text` after trimming. While the turn is in flight, and after "Search instead" on the page, the transcript's own bubble already shows those words (`state.query == turn.text`), so nothing is drawn twice. Composer panels and the planner pass no `pageQuery` and draw no bubble.
  - **What waits for Task 13:** only the bubble's position. `MultiCityResults` sits inside the transcript's agent bubble, so until then the user bubble is drawn inside that bubble, trailing-aligned. Making it a sibling bubble of the transcript needs `SearchTranscript`, which is in the fenced `SearchResultsView.swift`. The text, the rule and its tests are all built here.

- [ ] **Step 1: Write the failing tests**

```swift
struct TripTurnSurfaceTests {
  @Test func aPanelShowsOnlyItsOwnSurfacesTurn() {   // Review Focus 3
    var turn = TripTurn(requestId: "r1", text: "add a cafe", surface: .discover)
    turn.fold(TripEvents.tripEdit(TripEvents.payload(prior: 3, applied: 4), id: "e1"))
    #expect(TripTurnCards.turn(turn, for: .discover) != nil)
    #expect(TripTurnCards.turn(turn, for: .assistant) == nil)
    #expect(TripTurnCards.turn(turn, for: .planner(tripId: "t1")) == nil)
  }
  @Test func anEmptyTurnShowsNothing() { /* a new TripTurn with no events -> nil for its own surface */ }
  @Test func theResultsPageShowsItsOwnSessionsTurn() {   // Review Focus 2
    // surface .results(sessionId: "s1"): shown for .results(sessionId: "s1"), not for .results(sessionId: "s2")
  }
  @Test func aComposerWithASessionIsAResultsSurface() {
    #expect(SearchComposer.surface(sessionId: "s1", tripSurface: .discover) == .results(sessionId: "s1"))
    #expect(SearchComposer.surface(sessionId: nil, tripSurface: .assistant) == .assistant)
  }
  @Test func aResultsPageShowsTheTypedWordsAboveTheCard() {   // owner decision
    var turn = TripTurn(requestId: "r1", text: "add a cafe to day 2", surface: .results(sessionId: "s1"))
    turn.fold(TripEvents.tripEdit(TripEvents.payload(prior: 3, applied: 4), id: "e1"))
    #expect(TripTurnCards.typedText(turn, pageQuery: "3 days in Lisbon") == "add a cafe to day 2")   // the page is back on its itinerary
    #expect(TripTurnCards.typedText(turn, pageQuery: " add a cafe to day 2\n") == nil)               // in flight, or searched instead: the transcript shows it
    #expect(TripTurnCards.typedText(turn, pageQuery: nil) == nil)
  }
  @Test func aPanelAndThePlannerShowNoTypedBubble() {
    // the same turn with surface .discover, .assistant and .planner(tripId: "t1"): typedText(turn, pageQuery: "anything") == nil
  }
  @Test func theReportsOwnProposalIsNotDrawnTwice() { /* proposals(turn, stayProposalID: "p1") drops p1, keeps p2 in order */ }
  @Test func thePlannerOwnsItsSurfaceAndItsTrip() {
    #expect(TripPlannerSheet.isOurs(surface: .planner(tripId: "t1"), runningTripId: nil, tripId: "t1"))   // after Search instead cleared the trip id
    #expect(!TripPlannerSheet.isOurs(surface: .discover, runningTripId: nil, tripId: "t1"))
    #expect(!TripPlannerSheet.isOurs(surface: .discover, runningTripId: "t1", tripId: "t1"))               // a Discover pick of this trip
    #expect(TripPlannerSheet.isOurs(surface: nil, runningTripId: "t1", tripId: "t1"))
  }
  @Test func thePlannerAdoptsAnAppliedEditOfItsOwnTrip() {
    #expect(TripPlannerSheet.adopts(appliedOnT1, tripId: "t1")?.version == 4)
    #expect(TripPlannerSheet.adopts(appliedOnT1, tripId: "t2") == nil)
    #expect(TripPlannerSheet.adopts(unchangedOnT1, tripId: "t1") == nil)
  }
  @Test func searchInsteadFromAPanelStillNavigates() {   // Review Focus 5
    var waiting = SearchComposer.awaitsStart(false, after: .sent)
    waiting = SearchComposer.awaitsStart(waiting, after: .stoppedStreaming)   // the handled turn ended
    #expect(!waiting)                                                          // a later, unrelated startedLink pushes nothing
    waiting = SearchComposer.awaitsStart(waiting, after: .searchInstead)
    #expect(waiting)                                                           // the search's start pushes its page
    #expect(!SearchComposer.awaitsStart(waiting, after: .started))             // once
    #expect(!SearchComposer.awaitsStart(true, after: .failedToStart))
  }
}

```

- [ ] **Step 2: Run `TripTurnSurfaceTests`.** Expected: FAIL to compile.
- [ ] **Step 3: Implement `TripTurnCards` and the four mount points.**
- [ ] **Step 4: Run all tests.** Expected: PASS.
- [ ] **Step 5: Lint (with the fence check), then commit** `feat(search): show a trip edit where it was typed`.

---

### Task 9: Ask Loci

**Files:**
- Modify: `Features/AskLoci/Model/AskLociController.swift`, `Features/AskLoci/Model/AskLociTurn.swift`, `Features/AskLoci/UI/AskLociCardView.swift`, `Features/AskLoci/UI/AskLociOverlay.swift`
- Test: `AskLociTurnTests.swift`, `AskLociControllerTests.swift`

**Interfaces:**
- Consumes: `TripEditModel` (Task 3), `TripEditApplier` (Task 4), `TripEditCardView`, `CardState.limited` (Task 5).
- Produces: `AskLociCard.tripEdit(TripEditModel)` with id `"trip-edit-\(edit.key)"`; `AskLociController.init(..., applied: @escaping @MainActor (TripEditModel) async -> Void = { await TripEditApplier.live.applied($0) })`.

- `makeRequest` sets `request.capabilities = [.tripEdit]`.
- `AskLociTurn.apply(.tripEdited(payload))` builds `TripEditModel(payload, message: "", key: "\(payload.tripID):\(payload.appliedVersion)")` and adds one `.tripEdit` card, replacing a card with the same id. The reducer stays pure.
- `AskLociController.run` calls `applied(model)` for a `tripEdited` event, outside the reducer.
- `AskLociCardView` draws `.tripEdit` with `TripEditCardView(edit:onSearchInstead: nil, onOpenTrip:)`; Open trip closes the overlay, then `AppRouter.shared.open(.trip(id:))`.
- `confirm` sets `cardStates[id] = .limited(error.message)` for a `TripActionError` of kind `.limit`; the card stays.
- `AskLociOverlay` adds `.actionToastHost()` inside its `if controller.isOpen` branch (on the panel content), because the open overlay is drawn above the tab bar's toast. Not on the root: the overlay is always mounted, and a host there would draw a second toast over the tab bar's while it is closed. While it is open the tab bar's copy shows dimmed through the backdrop; that is accepted (Task 11 checks it).
- `confirm`'s note for a confirmed `.replacePlan` card with an empty server confirmation is `TripEditCopy.planReplaced` in place of "Done.".
- Every test here that feeds a `tripEdited` event injects `applied`: the default reaches `TripEditApplier.live` and so production.
- An Ask Loci request has no request id, so a re-asked edit spends a second unit (design risk 11). Nothing to build.

- [ ] **Step 1: Write the failing tests**

```swift
// AskLociTurnTests
@Test func anAppliedEditIsOneCardKeyedByTripAndVersion() {
  var turn = AskLociTurn(id: 1, you: "add Time Out Market to my Lisbon trip")
  turn.apply(tripEdited(prior: 3, applied: 4)); turn.apply(tripEdited(prior: 3, applied: 4))
  #expect(turn.cards.count == 1)
  guard case .tripEdit(let edit) = turn.cards[0] else { Issue.record("not a trip edit card"); return }
  #expect(edit.key == "t1:4" && edit.state == .applied)
}
// AskLociControllerTests
@Test func theRequestSaysThisBuildDrawsTripEdits() async { /* the fake service's recorded request: capabilities == [.tripEdit] */ }
@Test func anAppliedEditIsHandedToTheApplierOnce() async { /* stream [tripEdited, done], `applied` injected -> applied.map(\.key) == ["t1:4"] */ }
@Test func aConfirmedReplacePlanSaysSo() async { /* a .replacePlan card confirmed, empty confirmation -> the note reads "Plan replaced." */ }
@Test func aRefusedRePlanKeepsTheCardWithTheLimitCopy() async {
  // confirm throws TripActionError(kind: .limit, message: "You've used today's AI re-plans. Try again tomorrow.")
  // state(ofCard:) == .limited(that message); the turn still holds the card
}
```

- [ ] **Step 2: Run `AskLociTurnTests` and `AskLociControllerTests`.** Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run both suites.** Expected: PASS.
- [ ] **Step 5: Lint, then commit** `feat(ask-loci): show the edit Ask Loci made`.

---

### Task 10: Recents

**Files:**
- Modify: `Features/Recents/Services/RecentsAPI.swift`, `Features/Recents/Model/ActivityEntry.swift`, `Features/Recents/Model/ActivityDestination.swift`, `Features/Recents/UI/RecentsView.swift`
- Test: `ActivityMappingTests.swift`, `ActivityDestinationTests.swift`

**Interfaces:**
- Produces: `RecentsAPI.historyRequest(userId:limit:) -> Loci_Recents_GetInteractionHistoryRequest` (the request `interactionHistory` now builds through); `ActivityKind.tripEdit = "trip_edit"`; `ActivityEntry.tripId: String` (default `""`); `ActivityDestination.trip(id: String)`; `ActivityTypeOption(id: "trip-edit", label: "Trip edits", kind: .tripEdit)` appended to `all`.

- `historyRequest` sets `includeTripEdits = true`; the other fields are today's.
- `ActivityFeed.entry`: kind `.tripEdit` gives `detail = "trip"` and `tripId = interaction.tripID`. The label is the server's description, unchanged. An empty kind is still `.prompt`.
- `ActivityDestination.init?`: `.tripEdit` gives `.trip(id: entry.tripId)`, or nil when the id is empty.
- `ActivityBadge`: `.tripEdit` is `("pencil", "Trip edit")`. **Owner decision (2026-12-04), badge word:** "Trip edit".
- `RecentsView`: a row whose destination is `.trip(id)` is a `Button` that calls `AppRouter.shared.open(.trip(id: id))`, not a `NavigationLink`, so it opens whatever the trip route is before and after live-day. `ActivityDestinationView`'s switch gets the case too (an `EmptyView`; it is not reached). `AppRouter.open` switches to the Calendar tab to show the trip; record that in the pull request.

- [ ] **Step 1: Write the failing tests**

```swift
// ActivityMappingTests
@Test func theFeedAsksForTripEdits() { #expect(RecentsAPI.historyRequest(userId: "u", limit: 40).includeTripEdits) }
@Test func aTripEditRowKeepsItsTripAndTheServersWords() {
  // metadata ["kind": "trip_edit"], tripID "t1", description "Edited Lisbon · 3 days"
  #expect(entry.kind == .tripEdit && entry.tripId == "t1" && entry.label == "Edited Lisbon · 3 days")
}
@Test func aRowWithNoKindIsStillAPrompt() {   // regression pin /* interactionType .editTrip but no metadata kind -> .prompt */ }
@Test func theTripEditsChipFilters() { /* ActivityFilter.apply(entries, typeId: "trip-edit", query: "") returns only the trip edit */ }
// ActivityDestinationTests
@Test func aTripEditOpensItsTrip() { #expect(ActivityDestination(tripEditEntry) == .trip(id: "t1")) }
@Test func aTripEditWithNoTripOpensNothing() { /* tripId "" -> nil */ }
```

- [ ] **Step 2: Run `ActivityMappingTests` and `ActivityDestinationTests`.** Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run both suites and `RecentsBucketsTests`.** Expected: PASS.
- [ ] **Step 5: Lint, then commit** `feat(recents): list trip edits and open the trip`.

---

### Task 11: Release check and docs

Each step records its result in the pull request description.

- [ ] **Step 1: Confirm the codec.** `grep -n "JSONCodec" loci/loci/Core/Network/ConnectTransport.swift`. Expected: both protocol clients use `JSONCodec()`. The app therefore sends the new capability as an enum *name* and the new fields as JSON keys, and an older server is safe only if its JSON decoding discards names and keys it does not know. Step 3 is the proof. Do not edit `ConnectTransport.swift` (fenced); record the dependency in `docs/ios/06-search.md` (Step 5).
- [ ] **Step 2: Find what is live.** Read the loci-api image SHA in `/Volumes/PortableSSD/Work/production/platform/infra/apps/loci/api/values-production.yaml` and note whether it is before or after server PR #194. Record it.
- [ ] **Step 3: One request per changed RPC against the live server, flags off**, from the simulator with the owner's account (hand this step to the owner if their credentials are not available; do not skip it):
  - Discover box, "2 days in Porto": the stream starts, the results page opens, and no `InvalidArgument` shows. This is `StreamChat` with `capabilities` holding `CLIENT_CAPABILITY_TRIP_EDIT`.
  - Ask Loci overlay, any question: an answer arrives. This is `AskAssistant` with `ASSISTANT_CAPABILITY_TRIP_EDIT`.
  - Recents: the feed loads. This is `GetInteractionHistory` with `include_trip_edits`.
  - If the live server is still v5.58, this is the old-server check. If it is already the Phase 3 build, say so, and run the same three against a local v5.58 build of `loci-connect-server` only if the owner asks.
- [ ] **Step 4: Manual pass against a server with the Phase 3 flags on** (a local API built from `.worktrees/server-edit-engine`):
  - "add X, Y to my latest saved itinerary" on Discover shows the card above the box, with no navigation; the same on the Ask Loci tab, in a results page follow-up, in the planner sheet and in the Ask Loci overlay;
  - Undo works from the card and from the toast, in the planner sheet and the overlay too;
  - "Search instead" runs a search; from the Discover and Ask Loci tab panels it pushes the results page exactly once; on a results page the card reads "Searched instead";
  - a message that names two trips shows the pick card, and a pick re-sends;
  - a follow-up on a results page opened from Recents keeps the itinerary on screen under the card;
  - background the app during an edit, return: the card appears and no search is charged;
  - Recents lists the edit and a tap opens the trip;
  - a follow-up edit on a results page shows the typed words as a user bubble above the card, once (not twice while the turn runs, and not on Discover, the Ask Loci tab or the planner);
  - the nested bubbles in the results transcript read acceptably;
  - with the Ask Loci overlay open, the toast shows once on the panel (the dimmed copy under the backdrop is accepted), and with it closed there is one toast, not two.
  - This pass also covers the simulator pass that loci-ios#129 never had (design risk 10): open, rename, keep and restore a trip once.
- [ ] **Step 5: Docs.** Add a "Trip edits" section to `docs/ios/06-search.md` (surfaces, the handled turn, re-send versus resume, the JSON dependency of Step 1) and to `docs/ios/07-trips.md` (the applier, Undo, highlights store); add the trip-edit row, chip and tap to `docs/ios/15-recents.md`; add the edited-trip card and the capability to the Ask Loci doc (find it with `grep -ril "ask loci" docs/ios`); and a line under the next version in `CHANGELOG.md` in its existing style.
- [ ] **Step 6: Run all tests and lint. Commit** `docs(ios): trip edits`.

---

### Task 12 (OPTIONAL, cuttable): "Add anyway" chip

Cut this task without touching any other. Places not found stay plain text.

**Files:**
- Modify: `Features/Trips/UI/TripEditCardView.swift`
- Test: `TripEditCardTests.swift`

**Interfaces:**
- Produces: `TripEditCardView` gains `addStop: TripEditCardView.AddStop = .live`, a closure `(_ tripID: String, _ dayID: String, _ name: String, _ baseVersion: Int64) async throws(TripRPCError) -> Loci_Trip_TripDraft`; `nonisolated static func offersAddAnyway(_ edit: TripEditModel, cached: Loci_Trip_TripDraft?) -> Bool`.

- The chip shows per not-found line only when `!edit.awaitsOwner` and the trip is in `LocalCache` (`.trip`).
- A named day adds to that day. No named day opens a `Picker` of "Day N" first.
- The call adds a stop with the query as its name and no place, at the cached trip's `version`, then hands the returned trip to the cache.
- The chip becomes the text "Added". A conflict (`isVersionConflict`) shows `TripEditorActions.staleMessage` ("This trip changed. Try again.").

- [ ] **Step 1: Confirm the server accepts a stop with a name and no place.** Read the `AddStop` validation in `.worktrees/server-edit-engine`, and how the trip editor's existing add call builds its request (`Features/Trips/Model/TripEditSession.swift`). If the server rejects an empty `poi_id`, stop: cut the task and report.
- [ ] **Step 2: Write the failing tests:** `offersAddAnywayOnlyToTheOwnerWithACachedTrip`, `addsANameOnlyStopToTheNamedDayAtTheCachedVersion`, `asksForADayWhenNoneWasNamed`, `aConflictSaysTheTripChanged`.
- [ ] **Step 3: Run them.** Expected: FAIL.
- [ ] **Step 4: Implement the chip.**
- [ ] **Step 5: Run `TripEditCardTests`, lint, commit** `feat(trips): add a place that was not found as a custom stop`.

---

### Task 13 (BLOCKED on the iOS `feat/live-day` merge): the fenced call sites

Do not start until `feat/live-day` is on `main`. This is the only task that may edit files in `ios-livedayfiles.txt`. Everything it needs was built in Tasks 3, 4 and 8; what is left is call-site lines in files live-day rewrites.

**Why blocked and not done small now:** live-day moves `TripEditorView.reload()`/`adopt()` and adds `onTrip` in the lines a highlight hook would touch; it replaces the `.trip` route's page with `TripScreen`, which decides between the Day and the Overview (so "open on the changed stops" cannot be designed on `main`); and it moves most of `SearchResultsView.body`. Until this task, an edit is fully usable: "Open trip" opens the trip without rings, an open trip page reloads through `AskLociController.changes`, and a results page shows the card above the itinerary it had.

Designed against `.worktrees/ios-live-day` @ 44f2e02. That worktree also has uncommitted changes in `TripScreen.swift` and `TripScreenModel.swift`: re-read both when this task starts.

**Files:**
- Modify: `Features/Trips/UI/TripEditorView.swift`, `Features/LiveDay/Model/TripScreenModel.swift`, `Features/Search/UI/SearchResultsView.swift`, `Features/Search/UI/Results/ResultsPage.swift`, `Core/Analytics/Analytics.swift`, `Features/Trips/Services/TripEditApplier.swift`, `Features/Trips/UI/TripTurnCards.swift`
- Test: `TripScreenModelTests.swift`, `TripEditorTrackingTests.swift`, `TripEditApplierTests.swift`

**Interfaces:**
- Consumes: `TripEditHighlights`, `StopRow(highlight:)` (Task 4).
- Produces: analytics events `tripEditApplied`, `tripEditUndone`, `tripEditSearchInstead`, `tripPickChosen` (the web names in snake case as the event strings).

- `TripEditorView`: pass `highlight: TripEditHighlights.shared.kind(tripID:stopID:)` to `StopRow`; scroll to `TripEditHighlights.shared.first(tripID)` once per appearance; clear the highlights when the shown trip's `version` differs from `TripEditHighlights.shared.version(tripID)` (the first edit after the AI's).
- `TripScreenModel`: when highlights are pending for the trip and no explicit tab or day was asked for, open on Overview.
- `SearchResultsView`: add the trip turn to the `day.load` busy predicate (`SearchSessionController.shared.tripTurn?.surface == .results(sessionId: sessionId)`), so a page with a card stays on the answer; and reload the day's trip on `AskLociController.shared.changes` (`day.trip?.store?.reload()`), because a handled turn leaves `ResultsDay.key` unchanged.
- `SearchTranscript` (in `SearchResultsView.swift`): draw the typed-text user bubble as a sibling of the agent bubble, placed just above it, from `TripTurnCards.typedText(turn, pageQuery: state.query)` for the turn of `.results(sessionId: state.sessionId)`. `MultiCityResults` then stops passing `pageQuery`, so the bubble is drawn in one place. The rule and its tests (Task 8) do not change.
- `ResultsPage`: call its existing `refreshTrip` on `AskLociController.shared.changes`, so the itinerary under the card shows the edit (design risk 9).
- Analytics: `tripEditApplied` and `tripEditUndone` in the applier and `TripEditUndo`, with `added`, `changed` and `unresolved` counts and no text; `tripEditSearchInstead` and `tripPickChosen` in `TripTurnCards`, with the surface's name.

- [ ] **Step 1: Rebase `feat/trip-edit-ios` on `main` with live-day merged. Run all tests.** Expected: PASS. Fix conflicts in this branch's own files only.
- [ ] **Step 2: Write the failing tests:** `TripScreenModelTests.opensOnOverviewWhenAnEditsStopsAreWaiting`, `TripScreenModelTests.aNamedDayStillWinsOverHighlights`, `TripEditorTrackingTests.theRingsGoWhenTheTripIsEditedAgain` (a pure `TripEditHighlights` version check), `TripEditApplierTests.reportsAnAppliedEditAndItsUndoWithCountsOnly` (an injected `capture` closure).
- [ ] **Step 3: Run them.** Expected: FAIL.
- [ ] **Step 4: Add the events to `Analytics.swift`, then the `capture` calls.**
- [ ] **Step 5: Pass, scroll and clear the highlights in `TripEditorView`; the Overview rule in `TripScreenModel`.**
- [ ] **Step 6: The two `SearchResultsView` lines and the `ResultsPage` line.**
- [ ] **Step 7: Run all tests and lint.** Expected: PASS.
- [ ] **Step 8: Manual check:** an edit from a results page keeps the page on the answer with the card, and the typed words are a bubble of their own above the answer, shown once; Open trip lands on Overview with the changed stops ringed and the first one in view.
- [ ] **Step 9: Commit** `feat(trips): highlight the stops an AI edit touched`.

---

## Owner decisions (2026-12-04)

The four questions this plan raised, as the owner answered them. Each is marked "Owner decision (2026-12-04)" where it applies.

| # | Question | Decision | Not chosen |
|---|---|---|---|
| 1 | A capable request in a continued session drops before any event (Task 7). It may have been an edit or a search that is still running. | Read the session once (free). If it has a new result, show it; if not, show "Try again". | Showing "Try again" at once, as web; polling as a search does. |
| 2 | How long the "Trip updated" toast stays (Task 4). | 6 s. | 8 s, as web. |
| 3 | After a handled follow-up on a results page, are the traveller's typed words shown (Task 8)? | Yes: a user bubble with the typed text above the card. Built and tested in Task 8; Task 13 only moves it out of the agent bubble. | Card only. |
| 4 | The word on a trip edit's Recents badge (Task 10). | "Trip edit", with a pencil. | Another word. |

## Risks

- **A first message that fails before any event** on a capable box still takes today's failure path, so a results page's rail offers "Run the search again", which is a search. It cannot be told from a search's own failure.
- **Proposal cards in a composer panel for a co-planner** show "Confirm" when no `trip_edit` came with them, because the panel does not know who owns the trip; the server refuses.
- **The controller is shared.** A trip turn in flight is replaced by any new search, as a search is today. The card of the replaced turn goes with it.
- **Until Task 13** there are no rings on the trip page and no analytics for edits, and after live-day merges but before Task 13 a results page can flip to the Day side over a card.
- **The proto symlink** points at `proto-live-day`. If that checkout moves, this worktree's build moves with it.
- **Simulator contention:** another session testing the same bundle id on the same simulator will interfere. Use the second simulator named in Global Constraints.
