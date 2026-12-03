# Trip Tracking Phase 2b (iOS) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the iOS app treat a Trip as the one saved itinerary.
- Saved → Itineraries lists kept trips.
- My trips gets Kept · Drafts · Recently deleted, with swipes and Undo.
- The trip editor can rename, add or remove days, take personal stop notes, and restore from history.
- Home shows "continue your latest trip".
- On a server without trip tracking, everything falls back to today's behaviour.

**Architecture:**
- A `TripTrackingStore` probes the server once and is re-checked on foreground while the answer is "old". Any Unimplemented flips it to old.
- A closure-struct `TripTrackingClient` wraps the new RPCs and can be faked in tests.
- `TripListCache` gives each filter its own LocalCache id, so the `.trips`/"all" entry read by four other features never changes meaning.
- A reusable `ActionToastCenter` provides Undo here and Phase 3's edit Undo later.

**Tech Stack:**
- SwiftUI (iOS 26) with `@Observable`.
- connect-swift, using the generated `LociConnectProto` from the local package `../../loci-connect-proto` (gen/swift, already generated for v5.58.0).
- Swift Testing in `lociTests`.

**Spec:** /Users/fernandocorreia/.claude/plans/synchronous-skipping-taco.md (Phase 2). The design and owner decisions are recorded under "Decisions" below.

## Global Constraints

- **Proto source.** Build against the local proto checkout. Before Task I1, check that `../../loci-connect-proto/gen/swift/loci/trip/trip.connect.swift` contains `setTripKept`, or check out the v5.58.0 tag. No project-file proto edits are needed.
- **Old server.** The app works unchanged against a server without trip tracking. That server answers Unimplemented on the new RPCs and ignores `ListTripsRequest.filter`.
  - `.old` and `.unknown` mean today's UI exactly, with no new controls.
- **Probe.** `listTripVersions` with `tripID = "00000000-0000-0000-0000-000000000000"`, page 1, size 1.
  - unimplemented → `.old`
  - notFound, invalidArgument, permissionDenied, failedPrecondition, or success → `.new`
  - anything else → stays `.unknown`
  - Never probe when signed out.
- **Owner-only.** Every new RPC is owner-only on the server, SetStopNote included.
  - Hide every new control unless `!trip.hasOwner`.
  - A co-planner or viewer sees a non-empty `userNote` read-only.
- **Notes.** `userNote` is at most 2000 characters and is saved on Done, never per keystroke. Each save writes one of the 50 history snapshots the server keeps per trip.
- **Version conflicts.** Detect them with `TripRPCError.isVersionConflict`. Reuse the editor's existing "This trip changed on another device" alert and Reload.
- **Auto-keep.** The server keeps a draft on any edit. After a mutation, if `hasSavedAt` changed, call `TripListCache.invalidateFiltered()`.
- **Days.** Add or remove a day only on single-city trips (`trip.cities.count <= 1`). Remove day is disabled when only one day is left.
- **The `.trips`/"all" cache.** Only the unfiltered `ListTrips` with `includeMember = true` writes it. Its readers are `DiscoverView.swift:284`, `TripPrefetch.swift:60,81`, `VisitLogger.swift:46` and `TasteFences.swift:83`.
- **Copy.** Inline English literals in sentence case. These strings are exact:
  - "Trip deleted" with the action "Undo"
  - "Deleted trips are removed after 30 days."
  - "Restore this version? Your current plan stays in history."
  - "This trip changed. Try again."
  - "Continue your latest trip"
  - "Older saves"
  - "Remove day \(n) and its \(m) stops?"
- **Hands off.** Do not touch the uncommitted `loci/loci.xcodeproj/project.pbxproj` diff on main. It belongs to someone else: a package reorder and MARKETING_VERSION 1.3. Do the work in a worktree.
- **Gate, every task, run from `loci/`:**
  - `xcodebuild test -project loci.xcodeproj -scheme "loci Beta" -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:lociTests -quiet CODE_SIGNING_ALLOWED=NO` passes.
  - `../scripts/format.sh --skip-install --lint-only` passes. Confirm the script path relative to `loci/`.

## Decisions (owner, 2026-12-02)

1. **Rollout.** Detect the server and fall back, so the app is safe in any deploy order.
2. **Saved → Itineraries.** Show kept trips (own only), which open the trip editor. Below them, show "Older saves": bookmarks matched to no kept or deleted trip. Older saves allow open (today's `SavedItineraryView`) and delete only.
3. **My trips.** Chips for Kept (the default), Drafts and Recently deleted. Delete shows an Undo toast. Recently deleted lists trips for 30 days, each with Restore.
4. **"Continue your latest trip".** It takes the fallback slot. Priority: Today, then the next upcoming trip, then the latest kept trip (newest `savedAt`). Never show two trip bands.
5. **Twins after delete.** A deleted trip's twin bookmark stays hidden for the 30 days. After the purge it may reappear under Older saves until Phase 5. This is accepted.
6. **Out of this phase.** Recents routing by trip_id (Phase 5) and hotel cards (they already have `StayTripPickerSheet`).

## Review Focus

1. **Delete from inside the editor.** The editor pops back to My trips, and the Undo toast must still show and still restore. Tested in I4 and I6.
2. **Stale cached lists, offline or slow network.** A deleted trip must not come back from a cached filtered list. The cached "all" list must still feed Today on Home and the other readers. Tested in I2 and I4.
3. **The server changes while the app runs.** Foregrounding re-probes while `.old`. The first Unimplemented flips `.new` to `.old`, and Saved shows bookmarks rather than an empty list. Tested in I1 and I5.
4. **Another device edits the trip during rename, note or day edits.** The stale version shows the conflict alert and reloads, and never drops the edit silently. Tested in I6.
5. **A co-planner opens a shared trip.** They see no owner actions, no swipes and no history, and see the owner's note read-only when the server returns it. Tested in I4 and I6.

---

### Task I1: Trip tracking capability

**Files:**
- Create: `loci/loci/Features/Trips/Services/TripTracking.swift`
- Modify: `loci/loci/Features/Main/UI/MainTabView.swift` (refresh on launch and on scene activation; confirm the path)
- Test: `loci/lociTests/TripTrackingTests.swift`

**Interfaces:**
- Produces:
  - `enum TripTrackingSupport: Equatable { case unknown, old, new }`
  - `@MainActor @Observable final class TripTrackingStore`
    - `static let shared`
    - `private(set) var support: TripTrackingSupport`
    - `init(probe: @escaping @Sendable () async throws(TripRPCError) -> Void, isSignedIn: @escaping () -> Bool)`
    - `func refresh() async`, which does nothing when signed out or when `support == .new`
    - `func noteUnimplemented()`
    - `func reset()`, called on sign-out
  - Model it on the `TripChecklistStore` availability pattern (`Model/TripChecklistStore.swift:18,97`).

- [ ] **Step 1: Write the failing tests.**
  - `unimplementedIsOld`
  - `notFoundIsNew`
  - `successIsNew`
  - `networkErrorStaysUnknown`
  - `noteUnimplementedFlipsToOld`
  - `newIsNotProbedAgain`
  - `oldIsProbedAgainOnRefresh`
  - `signedOutNeverProbes`
  - `resetReturnsToUnknown`
- [ ] **Step 2:** Run the gate. Expect FAIL.
- [ ] **Step 3:** Implement and wire `refresh()` in MainTabView (`.task` plus a `scenePhase == .active` change). Call `reset()` on sign-out.
- [ ] **Step 4:** Run the gate. Expect PASS.
- [ ] **Step 5:** Commit with `feat(trips): detect whether the server has trip tracking`.

### Task I2: Tracking client and list cache

**Files:**
- Create: `loci/loci/Features/Trips/Services/TripTrackingAPI.swift`
- Create: `loci/loci/Features/Trips/Services/TripListCache.swift`
- Test: `loci/lociTests/TripTrackingAPITests.swift`, `loci/lociTests/TripListCacheTests.swift` (inject a LocalCache root, as `LocalCacheTests` does)

**Interfaces:**
- Consumes: `TripAPI.call` and `TripRPCError` (`TripAPI.swift:8-52`), `LocalCache`.
- Produces `nonisolated struct TripTrackingClient: Sendable`. Each closure is `async throws(TripRPCError)`. `static let live` routes through `TripAPI.call`, and each closure calls `TripTrackingStore.shared.noteUnimplemented()` on unimplemented.

  | Closure | Parameters | Returns |
  |---|---|---|
  | `list` | `filter: Loci_Trip_TripListFilter, includeMember: Bool` | `[Loci_Trip_TripDraft]` |
  | `setKept` | `tripID: String, kept: Bool` | `Loci_Trip_TripDraft` |
  | `rename` | `tripID: String, title: String, baseVersion: Int64` | `Loci_Trip_TripDraft` |
  | `delete` | `tripID: String` | `Void` |
  | `restoreDeleted` | `tripID: String` | `Loci_Trip_TripDraft` |
  | `addDay` | `tripID: String, afterDayID: String?, baseVersion: Int64` | `Loci_Trip_TripDraft` |
  | `removeDay` | `tripID: String, dayID: String, baseVersion: Int64` | `Loci_Trip_TripDraft` |
  | `setStopNote` | `tripID: String, stopID: String, note: String, baseVersion: Int64` | `Loci_Trip_TripDraft` |
  | `versions` | `tripID: String` | `[Loci_Trip_TripVersion]` (page 1, size 50) |
  | `restoreVersion` | `tripID: String, version: Int64, baseVersion: Int64` | `Loci_Trip_TripDraft` |
  | `copy` | `tripID: String` | `Loci_Trip_TripDraft` (the existing CopyTrip) |

- Produces `enum TripListCache`:
  - `static func id(_ filter: Loci_Trip_TripListFilter, includeMember: Bool) -> String` returns:
    - `"all"` for unspecified with members
    - `"all-own"` for unspecified own-only
    - `"kept"` or `"kept-own"`
    - `"drafts"` or `"drafts-own"`
    - `"deleted"`
  - `static func evict(tripID: String, cache: LocalCache = .shared) async` rewrites every `.trips` entry without that trip and removes `.trip`/tripID.
  - `static func invalidateFiltered(cache: LocalCache = .shared) async` removes every `.trips` entry except `"all"`.
- The request builders are internal static funcs, for example `static func renameRequest(...) -> Loci_Trip_RenameTripRequest`, so tests can assert on them.

- [ ] **Step 1: Write the failing tests.**
  - `cacheIDsAreDistinctPerFilter`
  - `filteredListNeverWritesAll`
  - `evictRemovesTripFromEveryListAndDetail`
  - `invalidateFilteredKeepsAll`
  - `requestsCarryBaseVersion`, with one assertion each for rename, addDay, removeDay, setStopNote and restoreVersion
  - `listSendsFilterAndIncludeMember`
- [ ] **Step 2:** Run the gate. Expect FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the gate. Expect PASS.
- [ ] **Step 5:** Commit with `feat(trips): tracking client and per-filter list cache`.

### Task I3: Action toast

**Files:**
- Create: `loci/loci/Core/Theme/ActionToast.swift`
- Modify: `loci/loci/Features/Main/UI/MainTabView.swift` (mount the overlay)
- Test: `loci/lociTests/ActionToastTests.swift`

**Interfaces:**
- Produces:
  - `struct ActionToast: Identifiable, Equatable { let id: UUID; let message: String; let actionTitle: String?; let duration: Duration }`
  - `@MainActor @Observable final class ActionToastCenter`
    - `static let shared`
    - `private(set) var current: ActionToast?`
    - `init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) })`
    - `func show(_ message: String, actionTitle: String? = nil, duration: Duration = .seconds(6), action: (@MainActor () async -> Void)? = nil)`
    - `func dismiss()`
  - `struct ActionToastOverlay: View`, mounted with `.overlay(alignment: .bottom)` on MainTabView, styled with `.lociCard()`, `Color.lociInk` and `.lociBody`
  - `extension View { func actionToastHost() -> some View }`, for sheets that the tab overlay doesn't cover
- **Behaviour:**
  - A new toast replaces the current one and cancels its timer.
  - The action runs once, then the toast dismisses.
  - With VoiceOver running, the duration doubles and the message is announced (`AccessibilityNotification.Announcement`).
  - Honour Reduce Motion, as `PointsToastOverlay` does (`Progress/UI/MyProgressView.swift:193`).

- [ ] **Step 1: Write the failing tests.**
  - `dismissesAfterDuration`
  - `actionRunsOnceAndDismisses`
  - `newToastReplacesOldAndCancelsItsTimer`
  - `dismissClearsCurrent`
- [ ] **Step 2:** Run the gate. Expect FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the gate. Expect PASS.
- [ ] **Step 5:** Commit with `feat(ui): action toast with undo`.

### Task I4: My trips chips, swipes, Undo

**Files:**
- Modify: `loci/loci/Features/Trips/UI/TripsView.swift` (list at :53-58, rows at :22-37)
- Create: `loci/loci/Features/Trips/Model/TripsListStore.swift`
- Create: `loci/loci/Features/Trips/UI/RenameTripSheet.swift`
- Test: `loci/lociTests/TripsListStoreTests.swift`

**Interfaces:**
- Consumes: I1 `TripTrackingStore`, I2 `TripTrackingClient` and `TripListCache`, I3 `ActionToastCenter`.
- Produces `@MainActor @Observable final class TripsListStore`:
  - `enum Filter { case kept, drafts, deleted }`
  - `var filter: Filter`
  - `private(set) var trips: [Loci_Trip_TripDraft]`
  - `private(set) var notice: String?`
  - `init(client: TripTrackingClient, tracking: TripTrackingStore, toasts: ActionToastCenter, cache: LocalCache = .shared)`
  - Methods, all `async`:
    - `load()`
    - `rename(_ trip: Loci_Trip_TripDraft, to title: String)`
    - `duplicate(_ trip: Loci_Trip_TripDraft)`
    - `delete(_ trip: Loci_Trip_TripDraft)`
    - `restore(_ trip: Loci_Trip_TripDraft)`
    - `setKept(_ trip: Loci_Trip_TripDraft, _ kept: Bool)`
  - `RenameTripSheet(trip:onSave:)`: title trimmed, 1–120 characters.
- **When `.new`:**
  - A segmented picker shows Kept, Drafts and Recently deleted.
  - Kept and Drafts use `includeMember = true`. Own rows get a trailing swipe Delete, a leading swipe Rename, and a context menu with Duplicate plus "Keep" or "Move to drafts". Member rows show "Planning with …" and get no actions.
  - Recently deleted rows are not links. Each has a Restore swipe and the footer "Deleted trips are removed after 30 days."
  - `load()` also refreshes `"all"` (unfiltered, with members), so the Today band and the other readers stay current.
- **When `.old` or `.unknown`:** exactly today's view.
- **Delete:** call `client.delete`, then `TripListCache.evict`, remove the row, and show the toast "Trip deleted" with Undo. Undo calls `restoreDeleted`, then reloads.
- **Rename conflict:** reload, and set `notice` to "This trip changed. Try again."

- [ ] **Step 1: Write the failing tests.**
  - `oldServerLoadsAllAndHidesChips`
  - `keptFilterRequestsKept`
  - `deleteRemovesRowEvictsCacheAndUndoRestores`
  - `undoStillRestoresAfterTheEditorIsDismissed`: delete is called on a store with no attached view, then the toast action runs
  - `memberTripHasNoActions`
  - `renameConflictReloadsAndSetsNotice`
  - `loadAlsoRefreshesAll`
- [ ] **Step 2:** Run the gate. Expect FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the gate. Expect PASS.
- [ ] **Step 5:** Commit with `feat(trips): kept, drafts and recently deleted with undo`.

### Task I5: Saved → Itineraries shows kept trips and Older saves

**Files:**
- Modify: `loci/loci/Features/Saved/UI/SavedView.swift` (`loadItineraries` at :153-163, rows at :63-76, delete at :176-183, empty state at :87-88)
- Create: `loci/loci/Features/Saved/Model/SavedItineraries.swift`
- Test: `loci/lociTests/SavedItinerariesTests.swift`

**Interfaces:**
- Consumes: I1, I2 (`list(.kept, includeMember: false)` and `list(.deleted, includeMember: false)`, cache ids `kept-own` and `deleted`), I4's row swipes for kept trips.
- Produces: `enum SavedItineraries { static func older(bookmarks: [Loci_Itinerary_UserSavedItinerary], kept: [Loci_Trip_TripDraft], deleted: [Loci_Trip_TripDraft]) -> [Loci_Itinerary_UserSavedItinerary] }`.
  - **Rule 1:** drop the bookmark if its `id` equals a trip id.
  - **Rule 2:** drop it if its `sessionID` equals a trip's `sourceSessionID` or any `cities[].sessionID`.
  - **Rule 4:** drop it if it has no session id and its normalised title (lowercased, trimmed, whitespace collapsed) equals the trip's.
  - Rule 3 is web-only, so it isn't here.
- **When `.new`:**
  - A section of kept trips, each opening `AppRoute.trip(id:)`.
  - Then an "Older saves" section using today's `SavedItineraryView` and Delete.
  - The empty state shows only when both are empty.
- **When `.old` or `.unknown`:** exactly today's list.

- [ ] **Step 1: Write the failing tests.**
  - `rule1DropsBookmarkWithTripID`
  - `rule2DropsBySourceSession`
  - `rule2DropsByMultiCitySession`
  - `rule4DropsSessionlessByNormalisedTitle`
  - `deletedTripsBookmarkStaysHidden`
  - `unmatchedBookmarkIsOlder`
  - `oldServerShowsBookmarksUnchanged`
  - `flipToOldShowsBookmarksNotEmpty`
- [ ] **Step 2:** Run the gate. Expect FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the gate. Expect PASS.
- [ ] **Step 5:** Commit with `feat(saved): list kept trips with older saves below`.

### Task I6: Editor rename, days, notes, delete

**Files:**
- Modify: `loci/loci/Features/Trips/UI/TripEditorView.swift` (toolbar at :153-168, `daySection` at :245-315, swipes at :254-268, `apply`/`adopt` at :385-411, `enqueue` at :462-468)
- Modify: `loci/loci/Features/Trips/UI/StopRow.swift` (:26)
- Create: `loci/loci/Features/Trips/UI/StopNoteSheet.swift`
- Modify: `loci/loci/Features/Trips/Model/TripEditSession.swift` (`TripEditClient` at :8-33, `run()` at :134-156)
- Test: `loci/lociTests/TripEditorTrackingTests.swift`

**Interfaces:**
- Consumes: I1, I2, I3, I4 `RenameTripSheet`, I7 `TripHistorySheet`.
- Produces:
  - `TripEditClient` gains `setStopNote: @Sendable (String, String, String, Int64) async throws(TripRPCError) -> Loci_Trip_TripDraft`, with a `.live` entry.
  - `TripEditSession.setNote(stopID: String, note: String) async` goes through `run()`.
  - `StopNoteSheet(stop: Loci_Trip_TripStop, onSave: (String) -> Void)` shows a counter out of 2000, saves on Done, and does nothing when the text is unchanged.
- **Owner and `.new` only:**
  - The `.secondaryAction` menu gains Rename, History and Delete trip.
  - Edit mode, single-city only: "Add day" after the last section (`afterDayID` = the last day's id), and "Remove day" in each day header. Remove asks "Remove day \(n) and its \(m) stops?" and is disabled on the last day.
  - A leading swipe "Note" opens `StopNoteSheet`.
  - All edits use `enqueue` → `apply` → `adopt`, and day ids are read from the adopted trip.
- **Everyone:** `StopRow` shows a non-empty `userNote` under the AI caption, in `.lociBody` with `Color.lociInk`.
- **Delete:** a `.confirmationDialog`, then `client.delete`, then `TripListCache.evict`, then dismiss the view, then show the toast "Trip deleted" / Undo. Undo calls `restoreDeleted`.
- **Conflict:** the existing `hasConflict` alert.

- [ ] **Step 1: Write the failing tests.**
  - `setNoteSendsCurrentVersionAndAdopts`
  - `setNoteConflictReloadsAndSetsNotice`
  - `unchangedNoteSendsNothing`
  - `removeDayUsesDayIDFromAdoptedTrip`
  - `dayControlsHiddenOnMultiCityTrip`
  - `removeDayDisabledOnLastDay`
  - `coPlannerCannotEditNoteButSeesIt`
  - `oldServerHidesNewActions`
- [ ] **Step 2:** Run the gate. Expect FAIL.
- [ ] **Step 3:** Implement. Put the pure gating, such as `canEditDays(trip:support:)`, in testable static funcs.
- [ ] **Step 4:** Run the gate. Expect PASS.
- [ ] **Step 5:** Commit with `feat(trips): rename, days, notes and delete in the editor`.

### Task I7: History sheet

**Files:**
- Create: `loci/loci/Features/Trips/UI/TripHistorySheet.swift`
- Create: `loci/loci/Features/Trips/Model/TripHistoryStore.swift`
- Test: `loci/lociTests/TripHistoryStoreTests.swift`

**Interfaces:**
- Consumes: I2 `versions` and `restoreVersion`.
- Produces `@MainActor @Observable final class TripHistoryStore`:
  - `init(tripID: String, client: TripTrackingClient)`
  - `private(set) var rows: [Loci_Trip_TripVersion]`
  - `private(set) var notice: String?`
  - `func load() async`
  - `func restore(version: Int64, baseVersion: Int64) async -> Loci_Trip_TripDraft?`
  - `static func sourceLabel(_ source: String) -> String`. It maps `editor` to "Edited", `note` to "Note", `rename` to "Renamed", `restore` to "Restored" and `chat` to "Loci". Anything else is "Saved".
- `TripHistorySheet(tripID:currentVersion:onRestored:)`
  - Each row shows the summary (or "Version \(n)"), the label and `.formatted(.relative(presentation: .named))`.
  - The current version is tagged "Current" and has no Restore.
  - Restore asks via `.confirmationDialog`: "Restore this version? Your current plan stays in history."
  - On a conflict it reloads and sets `notice` to "This trip changed. Try again."
  - `onRestored` hands the new trip to the editor's `adopt`.

- [ ] **Step 1: Write the failing tests.**
  - `sourceLabelsMapKnownValuesAndDefault`
  - `emptySummaryShowsVersionN`
  - `currentVersionHasNoRestore`
  - `restoreReturnsTheNewTrip`
  - `conflictReloadsAndSetsNotice`
- [ ] **Step 2:** Run the gate. Expect FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the gate. Expect PASS.
- [ ] **Step 5:** Commit with `feat(trips): version history with restore`.

### Task I8: Continue your latest trip on Home

**Files:**
- Create: `loci/loci/Features/Discover/Model/ContinueTrip.swift`
- Create: `loci/loci/Features/Discover/UI/ContinueTripRow.swift`
- Modify: `loci/loci/Features/Discover/UI/DiscoverView.swift` (VStack at :32-61, `loadToday` at :283-286)
- Test: `loci/lociTests/ContinueTripTests.swift`

**Interfaces:**
- Consumes: the cached `.trips`/"all" list that `loadToday` already reads. Its trips carry `savedAt` on a new server, so no extra RPC is needed.
- Produces: `struct ContinueTrip: Equatable { enum Kind { case upcoming, latestKept }; let trip: Loci_Trip_TripDraft; let kind: Kind; static func pick(trips: [Loci_Trip_TripDraft], now: Date, calendar: Calendar) -> ContinueTrip? }`.
  - Own trips only.
  - The next upcoming trip (start date after today) beats the latest kept trip. Latest kept means the newest `savedAt`.
  - Returns nil when there are only drafts, or when no trip has a `savedAt` (an old server).
- `ContinueTripRow` shows only when `today == nil`, placed after the hero. Its title is "Continue your latest trip" (or "Next trip" when the kind is upcoming), and it opens `AppRoute.trip(id:)`.

- [ ] **Step 1: Write the failing tests.**
  - `upcomingBeatsLatestKept`
  - `latestKeptIsNewestSavedAtNotUpdatedAt`
  - `nilWhenOnlyDrafts`
  - `nilOnOldServerData`
  - `memberTripsAreIgnored`
- [ ] **Step 2:** Run the gate. Expect FAIL.
- [ ] **Step 3:** Implement. Hiding the row when `today` is present is enforced in DiscoverView. Add a test there if the view logic is extracted.
- [ ] **Step 4:** Run the gate. Expect PASS.
- [ ] **Step 5:** Commit with `feat(home): continue your latest kept trip`.

### Task I9: Add to trip gaps

**Files:**
- Modify: `loci/loci/Features/Search/UI/Results/StopCard.swift` (context menu at :69)
- Modify: `loci/loci/Features/Nearby/UI/NearbyView.swift` and `loci/loci/Features/Gastronomy/UI/GastronomyView.swift`, but only if their row models hold or can build a `Loci_Poi_POIDetailedInfo`. Check first, and record skips in the report.
- Modify: the `AddToTripSheet` store (`AddToTripSheet.swift`; confirm the store type)
- Test: `loci/lociTests/AddToTripTests.swift`

**Interfaces:**
- Consumes: I2 `TripListCache.invalidateFiltered()`.
- Already covered through `PlaceDetailView` (`PlaceDetailSheet.swift:33,211`): results, the map card, packs, shared content, saved places, list entries, reviews and recents.
- **Changes:**
  - The sheet sorts kept trips first.
  - The sheet calls `TripListCache.invalidateFiltered()` after an add.
  - StopCard's context menu gains "Add to trip".
- Hotel cards are excluded (decision 6).

- [ ] **Step 1: Write the failing tests.**
  - `keptTripsSortFirst`
  - `addInvalidatesFilteredLists`
- [ ] **Step 2:** Run the gate. Expect FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the gate. Expect PASS.
- [ ] **Step 5:** Commit with `feat(trips): add to trip from more place cards`.

---

**Order:** I1, then I2, then I3. After that: I4, I5, I7, I6, I8, I9.
- I5 reuses I4's swipes.
- I6 opens I7's sheet.

**Docs:** in the same task as each behaviour change, update `docs/ios/07-trips.md` (I4, I6, I7) and `docs/ios/09-saved.md` (I5).
