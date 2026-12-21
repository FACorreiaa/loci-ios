# Trip progress, Phase 4 (iOS) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A kept trip on iOS shows how much of it has been seen, carries a lasting Finished stamp, lists what it earned, offers "Been here" and one-tap "Mark them seen", and opens a "Pick up where you left off" Walk of only the open and skipped stops of one city; the trip page's Walk keeps ticks, and a finish is said once.

**Architecture:**
- **Derived on the phone.** Progress, the card line and the stamp are pure functions of the `Loci_Trip_TripDraft` the app already holds (`TripProgress`, `TripProgressText`). The server adds four read-only fields and one owner-only read (`GetTripProgress`).
- **Leftovers is a Walk, not a new screen.** `WalkDay.leftovers(trip:city:order:)` builds the day; a `LeftoverWalk` session freezes the stops, their order and the "skipped comes back" set when it opens, and hands `StopWalk` a per-stop `WalkTicks`. Every tick goes through the trip screen's one `LiveDayStore` and its outbox, with the stop's real day id.
- **One store per trip screen.** `TripScreenModel` already owns the `LiveDayStore`. Overview (`TripEditorView`) takes a small value from it (`TripOverviewLive`) for shown ticks, the Walk's ticks and Pick up. No second store is built.
- **One switch.** `Entitlements.tripProgress`, read through `EntitlementsStore` with its own Unimplemented hold, and handed to the trip screen as `LiveDayEnvironment.tripProgress` so design previews and tests set it.

**Tech Stack:** Swift 6 (default `MainActor` isolation), SwiftUI, Observation, connect-swift, SwiftProtobuf (`LociConnectProto` local package at proto v5.64.0), CoreLocation, MapKit, Swift Testing, XCTest (UI).

**Spec:**
- Approved plan (binding; owner decisions 1–9 are final): `/Users/fernandocorreia/.claude/plans/ethereal-humming-quilt.md`. Sections: Leftovers walk → "iOS: reuse Walk", UI, Contract, Phase 4.
- Full design, with older file:line citations: `/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/phase3-issue-drafts/trip-progress-design.md`. Where it and the approved plan differ, the approved plan wins.
- The web sibling, whose behaviour and copy iOS matches: plan `/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/trip-progress-web/docs/superpowers/plans/2026-12-17-trip-progress-web.md`; merged code in that worktree (`src/lib/trips/progress.ts`, `src/lib/liveday/leftovers.ts`, `src/lib/dashboard/next-trip.ts`, `src/lib/trips/mark-toast.ts`, `src/components/liveday/controller.ts`); rulings in `/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/phase3-issue-drafts/trip-progress-web-ledger.md` and `trip-progress-web-final-findings.md`.
- Repo conventions: `PRODUCT.md`, `docs/ios/ARCHITECTURE.md` §3 (synchronized folders, isolation, SwiftLint rules) and §11 (testing).

Work in `/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/tp/trip-progress-ios` (branch `feat/trip-progress-ios`, base `90f124b`). Source paths are relative to `loci/loci/`; test paths to `loci/lociTests/`; UI tests to `loci/lociUITests/`.

## Global Constraints

- **Proto:** `../../loci-connect-proto` from `loci/` resolves to the detached sibling `.worktrees/tp/loci-connect-proto`, already at tag `v5.64.0`. Never edit, regenerate or move it, and never touch the owner's `Loci/loci-connect-proto`. CI checks out proto `main`, which contains v5.64.0.
- **Project file:** `loci/loci`, `loci/lociTests` and `loci/lociUITests` are synchronized root groups. A new `.swift` file joins its target with no pbxproj edit. Do not commit `project.pbxproj`.
- **Test command** ("run the suite" means this with that suite; "run all tests" means `-only-testing:lociTests`):

  ```bash
  cd /Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/tp/trip-progress-ios/loci && \
  xcodebuild test -project loci.xcodeproj -scheme "loci Beta" \
    -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.2' \
    -derivedDataPath /Volumes/PortableSSD/.cache/dd-tp-ios \
    -only-testing:lociTests/<Suite>
  ```

  If that simulator is missing or busy, pick another iOS 26.2+ iPhone from `xcrun simctl list devices available`.
- **Lint:** at the end of every task, run `./scripts/format.sh --skip-install --lint-only` from the worktree root and get zero findings (`swiftlint --strict`). The rules that bite: `force_unwrapping`, `trailing_comma` (mandatory), `type_body_length` (500) and `file_length` (900).
  - `Features/Trips/UI/TripEditorView.swift` is 876 lines. This plan may add at most 14 lines to it; everything else Overview gains lives in new files. If a task would pass 890, first move the nested `PendingDraft` and `PickerTarget` enums into `extension TripEditorView` in a new `Features/Trips/UI/TripEditorView+Types.swift`.
  - `Features/LiveDay/Model/LiveDayStore.swift` is 796 lines and `Features/Walk/Services/StopWalk.swift` 546 with a type body near the cap: new code there goes in `extension` blocks in the same file, so it keeps `private` access and does not count toward the type cap.
  - `lociTests/LiveDayStoreTests.swift` (899) and `StopWalkTests.swift` (825) take no new tests: new suites go in the new files each task names.
- **Isolation:** types are `MainActor` by default. Pure values and helpers are `nonisolated`. Suites that build main-actor types are `@MainActor`.
- **Tests:** Swift Testing only (UI test: XCTest). No network: every client, store directory, `UserDefaults` suite, clock, pause and position is injected. No real API key.
- **No new dependencies:** no SPM package, no reachability monitor. "Offline" is `LiveDayStore.isOffline`, Overview's `isConfirmed`, and the offline-class codes of a failed call.
- **Switch.** `Entitlements.tripProgress` is the only switch; no build flag. With it false, or after any trip-progress call answers `Unimplemented`, every surface in this plan draws nothing and sends nothing, and the app is what it is on `main` today. Three things are not behind it, because they are fixes or wire-only: the trip page's Walk keeps ticks (Task 7), every tick sends `marked_at` (Task 4), and a flushed tick's points chip is no longer lost (Task 4).
- **Owner only.** `GetTripProgress`, `MarkSeenStops`, Pick up, the leftovers walk, "Been here" and "Seen before" are for the trip's owner (`!trip.hasOwner`). Never infer history from anything but `TripStop.fromHistory`.
- **Copy, verbatim** (held once in `TripProgressCopy`, Task 2):
  - Card: `7 of 12 seen` / `Finished 3 Mar` / `Every stop`. Nothing with no ticks.
  - Band: `5 left` and `Pick up where you left off`.
  - Header: `7 of 12 seen · last walked 3 Mar`, button `Pick up where you left off`.
  - Stamp: `Finished 3 Mar · over 2 visits`, tail `3 left` or `1 new stop` / `2 new stops`, link `Pick up`; `Every stop · 12 Apr · over 3 visits`. Drawn upper case, mono, tracked.
  - `Earned here: Unfinished Business · Trailhead Silver` (track tier joined by a space, not iOS's `AchievementText.label` middle dot).
  - `Been here · Mar 2026`; `Seen before`; `You've already seen 3 of these places.` with `Mark them seen` (one place: `Mark it seen`); accessibility label `Mark 3 places you've already seen` / `Mark the place you've already seen`; toast `3 marked seen` with `Undo`; failure `We couldn't mark those places. Nothing was changed.`
  - Walk: title `Left to see · Lisbon`, count `5 left`, `skipped last time`, `Not now`, `All seen in Lisbon`, `Done for now in Lisbon`, `3 left in Porto`, `Nothing left to see`, `Ordering your stops…`.
  - Chips: `Every stop · {trip title}`, `Trip finished`, `Day 2 finished`.
- **Dates.** Every formatter takes `now: Date` and a `TimeZone`, and formats with the fixed locale `en_GB` (`DateFormatter.setLocalizedDateFormatFromTemplate`). Tests pass UTC and never depend on the machine's zone or locale. The web prints `3 Sept`; Task 2 pins that on the simulator.
- **Quiet.** No rings, no bars, no new colours. Stamps and meta use `.lociCoord` upper case with tracking, as `CheckStamp` does. 44 pt targets (`LociTheme.minTapTarget`), VoiceOver labels, Dynamic Type. Read `PRODUCT.md` before any UI step.
- **Positions.** A device position goes only into the `SuggestStopOrder` request, the city choice and the Walk itself: never to `Logger`, `print`, `Analytics.capture` or a toast. Pick up asks for location only where `WalkDayView` already does.
- **Commits:** one per task. Stage only that task's files. End every message with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never `--no-verify`. Never push.

### Decisions taken in this plan

Carried from the web run (owner answers and controller rulings; not reopened):

- **P1.** A signed-out reader sees the stamp whenever the server sent a finish; a signed-in one follows the switch (`TripProgressGate.stampShown`, Tasks 1 and 12).
- **P2.** "Unfinished" means no `finishedAt`: a finished trip with skipped leftovers never takes the Continue band (Task 6).
- **P3.** Every tick sends `marked_at`, online or kept, with no client clamp (Task 4).
- **P4.** The stamp goes on `SharedTripView` (`/t/…` and friends' trips). The `/share` and `/j` pages wait for the follow-up proto change (see Follow-up).
- The walk waits up to 3 s for the order, including while the stop-order probe is `.unknown`; a later answer is dropped. Offline opens in trip order at once with no call.
- "Not now" on a come-back stop sends nothing only while the server still has it skipped and no tick for it is unsent; otherwise it is a normal tick.
- No false `Nothing left to see` and no `0 left` while ordering.
- The finish heal runs once per trip screen, only for the owner with the switch on, and only from a trip the server just answered with, never from a tick written into the copy in hand.
- The Continue band and "last walked" count only walked ticks (`done && !fromHistory`).
- " · over N visits" shows only when `walkVisits >= 2`; a date in another year carries the year; one call that both finishes the trip and makes every stop done says only `Every stop · {trip}`; `MarkSeenStops` raises no per-day chip; member trips keep the card line.

Mine, for iOS:

- A tick from the leftovers walk does not move the Day tab: `LiveDayStore.markAnywhere` ticks a stop on its own day without `select(dayID:)` (which would reset mode and origin and re-fire `live_day_opened`).
- The finish chips (`Day 2 finished`, `Trip finished`, `Every stop · …`) are new on iOS and sit behind the switch. Off, a tick shows today's `+8 · Stop done` and nothing else.
- A leftovers walk the app lost when it was killed reopens on the same city and is ordered again from where the phone is now; the order is not stored.
- The start of a leftovers walk is where the phone is. The spec's stored start `left:<cityKey>` has no Walk equivalent and is not built.
- With location denied, or no fix within the 3 s wait, Pick up still opens the walk screen on the first city in trip order, and `WalkDayView` says what it says today ("Allow location in Settings to walk this day").
- A city whose leftovers all lack a position has nothing to walk: the screen says `Done for now in {city}` with the existing "Skipping N stops with no location" line, and offers the next city.
- My trips and Saved learn of ticks when the trip screen goes away, not on every tick: one `ListTrips` per visit.
- No iOS link parses `?view=left`; a web link to the walk opens the trip (see Follow-up).
- (owner) The Home band's Pick up row opens the trip on Overview; only the header's button starts the walk.
- No new analytics events.

### Where the design is wrong or silent against the code (90f124b)

| Design says | Code says | This plan |
|---|---|---|
| Id `trip:<id>:left:<city>` | `WalkDay.tripID` and `tripDayID` want exactly three parts (`WalkStop.swift:27-38`), so the walk would read as "not a trip walk" and `StopWalk.rebuild` would return at once | Task 3: `tripID` also reads the four-part form; `tripDayID` stays nil for it; new `leftCityKey`. City keys hold only `a-z0-9` and spaces, and may be empty |
| Per-stop `WalkTicks` calls `store.mark(stopID:onDay:)` | That calls `select(dayID:)` (`LiveDayStore.swift:458-461`, `:246-254`): the Day tab flips, mode and origin reset, the route refetches, `LiveDayAnalytics.opened` fires again | Task 4: `markAnywhere(stopID:_:)` |
| "Check how `WalkResume`'s `dayID` is consumed" | `LiveDayView.resumeWalk` (`:351-357`) looks the id up in `trip.days` and finds nothing; `StopWalk.start` saves `ticks.dayID`; `WalkStopPrompt.userInfo` sends `ticks.dayID` as the tick's day (`WalkStopPrompt.swift:39-45`), so a Lock Screen Done would send `left:…` | Task 9: `WalkTicks.dayOf` gives the real day to the prompt; `WalkStopPrompt.mark(from:)` refuses a `left:` day; Task 10 resumes from `TripScreenModel` |
| Build a `LiveDayStore` in `TripEditorView` for its Walk | `TripScreen` already owns one (`TripScreenModel.store`); two would each keep their own `unsent` and `confirmed` | Task 7: `TripOverviewLive` from the model |
| Read the finish flags at `LiveDayView.swift:~496` | `LiveDayFeedback` watches `store.lastMark`: `sendKept` confirms in a loop so only the last answer is seen (`LiveDayStore.swift:603-611`); the modifier is not mounted under a walk pushed from Overview; `PointsFeedback.show` drops 0 points (`PointsFeedback.swift:28-30`) | Task 4: the store calls `celebrate` once per answer; `PointsFeedback.say` for a chip with no points |
| Stamp and heal from the trip in hand | `ReorderQueue.noteStatus` (`:212-226`) writes a tick with no `completedAt`, `finishedAt` or `fromHistory` | Task 5: a finishing answer re-reads the trip; the heal runs only after a fresh read; `noteStatus` clears `fromHistory` |
| Switch "following the `fix_my_day` wiring" | `EntitlementsStore.held` is one Bool for Fix my day (`EntitlementsStore.swift:21`) | Task 1: a second hold, so one feature's Unimplemented never switches the other off |
| Leftovers "mode of the day screen" end states | The Walk has no list to tick from: a stop is ticked on arrival ("Done?") or from the Lock Screen; a walk ends with stops left open (`leftOpen`); stops with no coordinate are left out (`WalkDay.withoutLocation`); `StopWalk.start` goes idle on an empty day | Task 10: the end reads `All seen in …` only when every leftover of the city is done, else `Done for now in …`; an empty session shows `Nothing left to see` and never starts a walk. (owner: keep the Walk as it is) |
| `WalkDayView` takes a ready day | It fetches the fix itself in `begin()`, but the city choice and the order need the fix first | Task 9: `LeftoverWalk.open` reads the fix, chooses, orders, then hands `WalkDayView` the day |
| Card line on `TripRowLabel` | One `HStack` of city, days and date (`TripRowActions.swift:46-63`) | Task 6: its own mono line under it, as the web card does |
| "Earned here" uses the achievement label | `AchievementText.label` gives `Trailhead · Silver` (`AchievementText.swift:43-45`) | Task 2: `earnedLine` joins title and tier with a space |
| "Seen before" on done rows; "Been here" suffix on stop rows | Overview's `StopRow` draws no tick state at all | Task 11: one mono note line under the name. (owner: the full note) |
| Lists show progress | `syncLists` refreshes "all" only on a kept/draft flip (`TripEditorGate.swift:100-110`) | Task 5: `TripScreenModel.left()` refreshes once after ticks |

## Review Focus

1. **A Pick up that should not open the walk.** The switch is off or not yet answered at a cold launch, a call answers `Unimplemented`, the reader is not the owner, or the trip has no days. Expected: no button, no walk and no error; a cut-off leftovers walk is not brought back; and the Home band never starts a walk or GPS: its row opens the trip on Overview (Tasks 6 and 10).
2. **The trip is read again or edited while the walk runs.** A tick's re-read, a fix, an AI edit. Expected: the list keeps its stops and order; a stop marked done elsewhere is settled, not removed; a stop that left the trip is passed over, and when it was the one being walked to the walk moves on instead of navigating to nowhere (Task 9).
3. **Offline, a slow or failed order, or a killed app.** Expected: offline opens in trip order with no call; a tick is kept and later sent with its stop's real day id and its `marked_at`, never `left:…`, including a Done tapped on the Lock Screen after the app was killed (Tasks 4 and 9).
4. **A finish that pays nothing, or one answered in a flush of kept ticks.** Points off, a trip finished only from history, three kept ticks sent together. Expected: `Trip finished` / `Day 2 finished` show with no "+0", each answer is celebrated, and each finish is said once (Task 4).
5. **"Mark them seen" when the server marks fewer, or none.** Expected: the toast counts what the server marked; with none there is no toast and the line is read again; Undo reopens exactly the marked stops (Task 11).

---

### Task 1: The switch

**Files:**
- Modify: `Core/Entitlements/Entitlements.swift`, `Core/Entitlements/EntitlementsStore.swift`
- Create: `Features/Trips/Model/TripProgressGate.swift`
- Modify: `Features/LiveDay/UI/TripScreen.swift` (`LiveDayEnvironment`)
- Test: `lociTests/EntitlementsTests.swift`, create `lociTests/TripProgressGateTests.swift`

**Interfaces:**
- Produces:
  - `Entitlements.tripProgress: Bool` (init gains a trailing `tripProgress: Bool = false`; `.free` is false; `init(_ proto:)` reads `proto.tripProgress`).
  - `EntitlementsStore.tripProgress: Bool`, which is `current.tripProgress && !progressHeld`.
  - `EntitlementsStore.noteTripProgressUnavailable()`.
  - `nonisolated enum TripProgressGate { static func stampShown(accountID: String?, switchOn: Bool) -> Bool; static func isOwner(_ trip: Loci_Trip_TripDraft) -> Bool }`. `stampShown` is true for a nil or empty account, else `switchOn`. `isOwner` is `!trip.hasOwner`.
  - `LiveDayEnvironment.tripProgress: @MainActor @Sendable () -> Bool`, default `{ EntitlementsStore.shared.tripProgress }`.

- [ ] **Step 0: Verify the proto precondition**

```bash
P=/Volumes/PortableSSD/Work/production/apps/Loci/.worktrees/tp/loci-connect-proto
git -C $P describe --tags --exact-match                                   # v5.64.0
grep -n "public var tripProgress: Bool" $P/gen/swift/loci/entitlement/v1/entitlement.pb.swift
grep -n "public var fromHistory\|public var finishedAt\|public var walkVisits" $P/gen/swift/loci/trip/trip.pb.swift
grep -n "public var markedAt\|public var everyStop\|public var seenBefore\|public var markedStopIds" $P/gen/swift/loci/gamification/gamification.pb.swift
grep -n "public var finishedOn\|public var visits" $P/gen/swift/loci/recap/*.pb.swift
grep -n 'func `getTripProgress`\|func `markSeenStops`' $P/gen/swift/loci/gamification/gamification.connect.swift
```

Expected: the tag prints `v5.64.0` and every grep finds its line. If any check fails, stop and report. Do not edit the proto.

- [ ] **Step 1: Write the failing tests**

In `EntitlementsTests` (reuse its fetch double; give it a second answer field for `tripProgress`):

```swift
@Test func protoMapsTripProgress() {
  var p = proto(plan: "free"); p.tripProgress = true
  #expect(Entitlements(p).tripProgress)
  #expect(!Entitlements.free.tripProgress)
}

@MainActor @Test func eachSwitchHasItsOwnHold() async {
  // fetch answers fixMyDay = true and tripProgress = true
  await store.refresh(userID: "u-1")
  store.noteTripProgressUnavailable()
  #expect(!store.tripProgress)
  #expect(store.fixMyDay, "a trip-progress refusal leaves Fix my day on")
  store.noteFixMyDayUnavailable()
  await store.refresh(userID: "u-1")          // a fresh answer
  #expect(store.tripProgress && store.fixMyDay, "a fresh answer lifts both")
}

@MainActor @Test func resetAndAnAccountSwitchClearTheProgressHold() async {
  await store.refresh(userID: "u-1"); store.noteTripProgressUnavailable()
  await store.refresh(userID: "u-2");  #expect(store.tripProgress)
  store.noteTripProgressUnavailable(); store.reset()
  #expect(!store.tripProgress)                 // free, no user
  await store.refresh(userID: "u-2");  #expect(store.tripProgress)
}
```

`TripProgressGateTests`:

```swift
@Test func aSignedOutReaderAlwaysSeesTheStamp() {          // P1
  #expect(TripProgressGate.stampShown(accountID: nil, switchOn: false))
  #expect(TripProgressGate.stampShown(accountID: "", switchOn: false))
  #expect(!TripProgressGate.stampShown(accountID: "u-1", switchOn: false))
  #expect(TripProgressGate.stampShown(accountID: "u-1", switchOn: true))
}
```

- [ ] **Step 2: Run both suites to verify they fail.** Expected: compile errors for `tripProgress`, `noteTripProgressUnavailable`, `TripProgressGate`.

- [ ] **Step 3: Implement.** In the store, `progressHeld` is cleared exactly where `held` is: an account switch inside `refresh`, a `.fresh` result, and `reset()`.

- [ ] **Step 4: Run both suites.** Expected: PASS. Run lint.

- [ ] **Step 5: Commit**

```bash
git add loci/loci/Core/Entitlements loci/loci/Features/Trips/Model/TripProgressGate.swift loci/loci/Features/LiveDay/UI/TripScreen.swift loci/lociTests/EntitlementsTests.swift loci/lociTests/TripProgressGateTests.swift
git commit -m "feat(trip-progress): the server switch, with its own hold"
```

---

### Task 2: Progress counts and copy

**Files:**
- Create: `Features/Trips/Model/TripProgress.swift`, `Features/Trips/Model/TripProgressCopy.swift`
- Test: create `lociTests/TripProgressTests.swift`

**Interfaces:**
- Produces (all `nonisolated`; the web's `progress.ts` is the reference for every rule):

```swift
struct TripProgress: Equatable, Sendable {
  var total: Int, seen: Int, open: Int, skipped: Int
  var left: Int { open + skipped }
  var walked: Int                 // done and not fromHistory
  var lastWalkedAt: Date?         // latest statusAt among done, not fromHistory
  var everyStop: Bool             // hasFinishedAt, total > 0, seen == total
  var everyStopAt: Date?          // latest statusAt of any stop, when everyStop
  /// `statusOf` is the shown tick for a stop (an unsent or just-answered one); nil means the trip's own.
  init(_ trip: Loci_Trip_TripDraft, statusOf: (String) -> LiveStopStatus? = { _ in nil })
  static func unstampedDays(_ trip: Loci_Trip_TripDraft) -> [(dayID: String, stopsDone: Int)]
  static func dayID(ofStop stopID: String, in trip: Loci_Trip_TripDraft) -> String?
}
struct TripStamp: Equatable, Sendable { var text: String; var tail: String? }
enum TripProgressText {
  static func stampDate(_ date: Date, now: Date, timeZone: TimeZone) -> String        // "3 Mar", "3 Mar 2025"
  static func cardLine(_ trip: Loci_Trip_TripDraft, now: Date, timeZone: TimeZone) -> String?
  static func progressLine(_ p: TripProgress, now: Date, timeZone: TimeZone) -> String?
  static func stampText(finishedAt: Date?, everyStop: Bool, everyStopAt: Date?, visits: Int, now: Date, timeZone: TimeZone) -> String?
  static func stamp(_ trip: Loci_Trip_TripDraft, _ p: TripProgress, now: Date, timeZone: TimeZone) -> TripStamp?
  static func beenHere(_ visitedAt: Date?, timeZone: TimeZone) -> String              // "Been here · Mar 2026" or "Been here"
  static func earnedLine(_ earned: [Loci_Achievement_AchievementSummary]) -> String?
  static func finishOnLine(finishedOn: String, visits: Int, everyStop: Bool, now: Date) -> String?
  static func stopNote(_ stop: Loci_Trip_TripStop, shown: LiveStopStatus, seenAt: Date??, isOwner: Bool, timeZone: TimeZone) -> String?
}
enum TripProgressCopy { /* every string in Global Constraints → Copy, as static lets and small functions */ }
```

- `TripProgressCopy` names used by later tasks: `pickUp`, `pickUpShort` ("Pick up"), `left(_ n: Int)` ("5 left"), `newStops(_ n: Int)`, `leftIn(_ n: Int, _ city: String)`, `leftToSee(_ city: String)`, `allSeen(_ city: String)`, `doneForNow(_ city: String)`, `nothingLeft`, `ordering`, `skippedLastTime`, `notNow`, `seenBefore`, `walked`, `skipped`, `alreadySeen(_ n: Int)`, `markSeenButton(_ n: Int)`, `markSeenSpoken(_ n: Int)`, `markedSeen(_ n: Int)`, `undo`, `markSeenFailed`, `everyStop(_ title: String)`, `tripFinished`, `dayFinished(_ n: Int)`, `stopDone`.

**Rules the tests pin** (each mirrors the web function of the same name):
- `unstampedDays`: empty when the trip has `finishedAt`, has no stops, or any stop is open by the trip's own status (skipped is not open); else the days with stops and no `completedAt`, each with its done count. It never takes a `statusOf` overlay: it reads server marks only.
- `cardLine`: with `finishedAt`, `Every stop` or `Finished 3 Mar`; else nil with `seen == 0`; else `7 of 12 seen`.
- `progressLine`: nil with `seen == 0`; the "last walked" half only when `lastWalkedAt` is set.
- `stamp` tail: `open > 0` gives `1 new stop` / `N new stops`; else `skipped > 0` gives `N left`; else none.
- `finishOnLine`: `finishedOn` is `YYYY-MM-DD`, read by its parts at noon UTC and formatted in UTC; anything else gives nil.
- `stopNote` (owner: the full note on every row):
  - done: `Seen before` when `isOwner && stop.fromHistory`, else `Walked`;
  - skipped: `Skipped`, plus ` · Been here · Mar 2026` when `isOwner` and `seenAt` is set;
  - open: the Been here label when `isOwner` and `seenAt` is set, else nil.
  - `seenAt` is `Date??`: nil means no match; `.some(nil)` a match with no date (`Been here`).

- [ ] **Step 1: Write the failing tests** (`TripProgressTests`, UTC, `now` = 2026-06-01T12:00Z; build trips with `LiveDayFixtures`, setting `status`, `statusAt`, `fromHistory`, `finishedAt`, `walkVisits`, `completedAt` on the protos)

```swift
@Test func countsSeenOpenAndSkippedAndTheLastRealWalk() {
  // d1: s1 done 3 Mar (walked), s2 done 9 Mar fromHistory, s3 skipped; d2: s4 open
  let p = TripProgress(trip)
  #expect((p.total, p.seen, p.open, p.skipped, p.left, p.walked) == (4, 2, 1, 1, 2, 1))
  #expect(p.lastWalkedAt == mar3)             // the history tick is not a walk
  #expect(!p.everyStop)
}
@Test func aShownTickCountsOverTheTrips() {
  #expect(TripProgress(trip, statusOf: { $0 == "s4" ? .done : nil }).seen == 3)
}
@Test func everyStopNeedsAFinishAndEveryStopDone() {
  #expect(!TripProgress(allDoneNoFinish).everyStop)
  let p = TripProgress(allDoneFinished);  #expect(p.everyStop);  #expect(p.everyStopAt == apr12)
  #expect(!TripProgress(finishedNoStops).everyStop)
}
@Test func datesAreEnGBAndCarryAnotherYear() {
  #expect(TripProgressText.stampDate(mar3, now: now, timeZone: utc) == "3 Mar")
  #expect(TripProgressText.stampDate(mar3_2025, now: now, timeZone: utc) == "3 Mar 2025")
  #expect(TripProgressText.stampDate(sep3, now: now, timeZone: utc) == "3 Sept")
  #expect(TripProgressText.beenHere(sep3, timeZone: utc) == "Been here · Sept 2026")
  #expect(TripProgressText.beenHere(nil, timeZone: utc) == "Been here")
}
@Test func theCardLine() {
  #expect(TripProgressText.cardLine(noTicks, now: now, timeZone: utc) == nil)
  #expect(TripProgressText.cardLine(sevenOfTwelve, now: now, timeZone: utc) == "7 of 12 seen")
  #expect(TripProgressText.cardLine(finishedWithSkips, now: now, timeZone: utc) == "Finished 3 Mar")
  #expect(TripProgressText.cardLine(allDoneFinished, now: now, timeZone: utc) == "Every stop")
}
@Test func theStampAndItsTail() {
  #expect(stamp(finished, visits: 2, skipped: 3) == TripStamp(text: "Finished 3 Mar · over 2 visits", tail: "3 left"))
  #expect(stamp(finished, visits: 1, open: 1) == TripStamp(text: "Finished 3 Mar", tail: "1 new stop"))
  #expect(stamp(finished, visits: 1, open: 2, skipped: 1)?.tail == "2 new stops")
  #expect(stamp(allDoneFinished, visits: 3) == TripStamp(text: "Every stop · 12 Apr · over 3 visits", tail: nil))
  #expect(stamp(notFinished) == nil)
}
@Test func earnedHereJoinsTitleAndTierWithASpace() {
  // Unfinished Business (moment), Trailhead (track, silver)
  #expect(TripProgressText.earnedLine(earned) == "Earned here: Unfinished Business · Trailhead Silver")
  #expect(TripProgressText.earnedLine([]) == nil)
}
@Test func theRecapLineReadsAPlainDate() {
  #expect(TripProgressText.finishOnLine(finishedOn: "2026-03-03", visits: 2, everyStop: false, now: now) == "Finished 3 Mar · over 2 visits")
  #expect(TripProgressText.finishOnLine(finishedOn: "", visits: 0, everyStop: false, now: now) == nil)
}
@Test func daysToStampOnlyWhenNothingIsOpenAndTheTripIsNotFinished() {
  #expect(TripProgress.unstampedDays(doneAndSkippedNoStamps).map(\.dayID) == ["d1", "d2"])
  #expect(TripProgress.unstampedDays(doneAndSkippedNoStamps).first?.stopsDone == 2)
  #expect(TripProgress.unstampedDays(oneOpen).isEmpty)
  #expect(TripProgress.unstampedDays(allDoneFinished).isEmpty)
  #expect(TripProgress.unstampedDays(noStops).isEmpty)
}
@Test func aStopsNote() {
  #expect(note(doneFromHistory, .done, owner: true) == "Seen before")
  #expect(note(doneFromHistory, .done, owner: false) == "Walked")
  #expect(note(doneFromHistory, .open, owner: true) == nil)      // an unsent reopen stops saying it
  #expect(note(open, .open, seenAt: .some(mar2026), owner: true) == "Been here · Mar 2026")
  #expect(note(open, .open, seenAt: .some(mar2026), owner: false) == nil)
  #expect(note(skipped, .skipped, seenAt: .some(nil), owner: true) == "Skipped · Been here")
}
```

- [ ] **Step 2: Run the suite to verify it fails.**

- [ ] **Step 3: Implement.** One private `formatter(template:timeZone:)` with `Locale(identifier: "en_GB")`; the year test compares the year in `timeZone`. If the simulator's ICU prints `3 Sep`, stop and report: do not hand-map month names.

- [ ] **Step 4: Run the suite.** Expected: PASS. Run lint.

- [ ] **Step 5: Commit**

```bash
git add loci/loci/Features/Trips/Model/TripProgress.swift loci/loci/Features/Trips/Model/TripProgressCopy.swift loci/lociTests/TripProgressTests.swift
git commit -m "feat(trip-progress): progress counts, the stamp's words and the copy"
```

---

### Task 3: The leftovers model

**Files:**
- Create: `Features/Walk/Model/Leftovers.swift`
- Modify: `Features/Walk/Model/WalkStop.swift` (`WalkDay.tripID`, `leftCityKey`, `leftovers`)
- Test: create `lociTests/LeftoversTests.swift`

**Interfaces:**
- Consumes: `TripProgressCopy.leftToSee`, `TripProgress.dayID(ofStop:in:)` (Task 2); `TripOrder.stops(of:)`, `DayTimeline.place(of:cityName:)`, `StopOrder.maxPoints`.
- Produces (all `nonisolated`; the web's `leftovers.ts` is the reference):

```swift
struct LeftoverStop: Equatable, Sendable {
  var id: String, dayID: String, cityKey: String, cityName: String
  var isSkipped: Bool
  var latitude: Double?, longitude: Double?          // nil: nowhere to walk to
}
struct LeftoverCity: Equatable, Sendable, Identifiable { var key: String; var name: String; var count: Int; var id: String { key } }
struct LeftoverOrderPlan: Equatable, Sendable {
  var request: Loci_Trip_SuggestStopOrderRequest?    // nil: fewer than two placed stops
  var tripOrder: [String]                            // every leftover of the city, in trip order
}
struct LeftoverEnd: Equatable, Sendable { var title: String; var next: LeftoverCity? }
enum Leftovers {
  static let cityRadiusKm = 30.0
  static let dayPrefix = "left:"
  static func dayID(_ cityKey: String) -> String                    // "left:<cityKey>"
  static func cityKey(fromDayID id: String) -> String?              // nil unless it starts with "left:"
  static func key(_ cityName: String) -> String                     // NFD, no marks, lower case, non [a-z0-9] runs → one space, trimmed
  static func stops(in trip: Loci_Trip_TripDraft, statusOf: (String) -> LiveStopStatus? = { _ in nil }) -> [LeftoverStop]
  static func cities(_ left: [LeftoverStop]) -> [LeftoverCity]
  static func chooseCity(_ left: [LeftoverStop], asked: String?, fix: CLLocationCoordinate2D?) -> String?
  static func comeBackIDs(_ left: [LeftoverStop], cityKey: String) -> Set<String>
  static func orderPlan(_ left: [LeftoverStop], cityKey: String, origin: CLLocationCoordinate2D?) -> LeftoverOrderPlan
  static func order(_ plan: LeftoverOrderPlan, answer: [String]?) -> [String]
  static func shown(_ status: LiveStopStatus, isComeBack: Bool, isNotNow: Bool) -> LiveStopStatus
  static func end(cityName: String, statuses: [LiveStopStatus], others: [LeftoverCity], walkIsOver: Bool) -> LeftoverEnd?
}
extension WalkDay {
  var leftCityKey: String?                                           // for "trip:<id>:left:<key>"
  static func leftovers(trip: Loci_Trip_TripDraft, city: String, order: [String]) -> WalkDay
}
```

**Rules:**
- `stops`: days by `dayNumber`, each day's stops by `TripOrder.stops(of:)`; done stops are left out; a stop's city is its day's `cityName`, else the trip's; `cityName` for display falls back to the trip's title when both are empty.
- `chooseCity`: `asked` when it has leftovers; else the city of the leftover nearest `fix` when that is within 30 km; else the first in trip order; nil with no leftovers.
- `orderPlan`: only placed stops go in the request, each `fixed = false`; more than 25 keeps the 25 nearest `origin` (the first 25 with no origin); `origin` is set on the request when given.
- `order`: the answer counts only when it holds exactly the ids asked about, once each; the stops not asked about follow in trip order; otherwise trip order.
- `shown`: skipped, a come-back, and not put away gives `.open`; anything else is unchanged.
- `end` (iOS: the Walk ends with stops left open, so the end is decided when the walk is over): nil unless `walkIsOver` and `statuses` is not empty; every status done gives `All seen in {city}`, else `Done for now in {city}`; `next` is `others.first`.
- `WalkDay.tripID` also answers for exactly four parts with `parts[2] == "left"` (split with `maxSplits: 3`, keeping empty parts); `tripDayID` stays nil for that form; `leftCityKey` is `parts[3]`, which may be empty.
- `WalkDay.leftovers`: id `trip:<trip.id>:left:<city>`; title `Left to see · {cityName}`, the name from the first day of that city; stops are `order` mapped through each stop's own day and city (as `WalkDay.from(trip:day:)` builds one), skipping ids the trip no longer has and stops with no coordinate; `withoutLocation` counts the latter.

- [ ] **Step 1: Write the failing tests** (`LeftoversTests`; fixture: Lisbon d1 `[a done, b open, c skipped]`, Porto d2 `[d open, e open (no coordinate)]`, Lisbon d3 `[f open]`)

```swift
@Test func openAndSkippedStopsInTripOrderWithTheirOwnDay() {
  let left = Leftovers.stops(in: trip)
  #expect(left.map(\.id) == ["b", "c", "d", "e", "f"])
  #expect(left.map(\.dayID) == ["d1", "d1", "d2", "d2", "d3"])
  #expect(left[1].isSkipped)
  #expect(Leftovers.cities(left) == [.init(key: "lisbon", name: "Lisbon", count: 3), .init(key: "porto", name: "Porto", count: 2)])
}
@Test func aShownTickMovesAStopOutOrIn() {
  #expect(Leftovers.stops(in: trip, statusOf: { $0 == "b" ? .done : nil }).map(\.id) == ["c", "d", "e", "f"])
}
@Test func theCityIsTheOneAskedThenTheNearestWithin30KmThenTheFirst() {
  #expect(Leftovers.chooseCity(left, asked: "porto", fix: lisbonFix) == "porto")
  #expect(Leftovers.chooseCity(left, asked: "faro", fix: portoFix) == "porto")
  #expect(Leftovers.chooseCity(left, asked: nil, fix: madridFix) == "lisbon")
  #expect(Leftovers.chooseCity(left, asked: nil, fix: nil) == "lisbon")
  #expect(Leftovers.chooseCity([], asked: nil, fix: nil) == nil)
}
@Test func theKeyFoldsMarksCaseAndPunctuation() {
  #expect(Leftovers.key("São  Paulo!") == "sao paulo")
  #expect(Leftovers.key("") == "")
}
@Test func theOrderRequestHoldsOnlyPlacedStopsAndAtMost25() {
  let plan = Leftovers.orderPlan(left, cityKey: "porto", origin: portoFix)
  #expect(plan.request == nil)                              // one placed stop
  #expect(plan.tripOrder == ["d", "e"])
  let big = Leftovers.orderPlan(thirtyPlaced, cityKey: "lisbon", origin: lisbonFix)
  #expect(big.request?.points.count == 25)
  #expect(big.request?.points.allSatisfy { !$0.fixed && $0.hasPosition } == true)
  #expect(big.request?.hasOrigin == true)
  #expect(big.tripOrder.count == 30)
}
@Test func anAnswerLeadsAndTheRestFollowInTripOrder() {
  let plan = Leftovers.orderPlan(left, cityKey: "lisbon", origin: nil)     // asks about b, c, f
  #expect(Leftovers.order(plan, answer: ["f", "b", "c"]) == ["f", "b", "c"])
  #expect(Leftovers.order(plan, answer: ["f", "b"]) == ["b", "c", "f"])     // not the stops asked about
  #expect(Leftovers.order(plan, answer: ["f", "f", "b"]) == ["b", "c", "f"])
  #expect(Leftovers.order(plan, answer: nil) == ["b", "c", "f"])
}
@Test func aSkippedStopComesBackUntilPutAway() {
  #expect(Leftovers.shown(.skipped, isComeBack: true, isNotNow: false) == .open)
  #expect(Leftovers.shown(.skipped, isComeBack: true, isNotNow: true) == .skipped)
  #expect(Leftovers.shown(.skipped, isComeBack: false, isNotNow: false) == .skipped)
  #expect(Leftovers.shown(.done, isComeBack: true, isNotNow: false) == .done)
}
@Test func theEndIsSaidOnlyOnceTheWalkIsOver() {
  #expect(Leftovers.end(cityName: "Lisbon", statuses: [.done, .open], others: [], walkIsOver: false) == nil)
  #expect(Leftovers.end(cityName: "Lisbon", statuses: [], others: [], walkIsOver: true) == nil)
  #expect(Leftovers.end(cityName: "Lisbon", statuses: [.done, .done], others: [porto], walkIsOver: true) == LeftoverEnd(title: "All seen in Lisbon", next: porto))
  #expect(Leftovers.end(cityName: "Lisbon", statuses: [.done, .open], others: [], walkIsOver: true)?.title == "Done for now in Lisbon")
  #expect(Leftovers.end(cityName: "Lisbon", statuses: [.done, .skipped], others: [], walkIsOver: true)?.title == "Done for now in Lisbon")
}
@Test func theWalkDayForACity() {
  let day = WalkDay.leftovers(trip: trip, city: "porto", order: ["e", "d", "gone"])
  #expect(day.id == "trip:\(trip.id):left:porto")
  #expect(day.title == "Left to see · Porto")
  #expect(day.stops.map(\.id) == ["d"]);  #expect(day.withoutLocation == 1)
  #expect(day.tripID == trip.id);  #expect(day.tripDayID == nil);  #expect(day.leftCityKey == "porto")
  #expect(WalkDay.leftovers(trip: noCityTrip, city: "", order: ["x"]).leftCityKey == "")
  #expect(WalkDay.from(trip: trip, day: trip.days[0]).leftCityKey == nil)   // an ordinary day is unchanged
  #expect(Leftovers.cityKey(fromDayID: "left:porto") == "porto");  #expect(Leftovers.cityKey(fromDayID: "d1") == nil)
}
```

- [ ] **Step 2: Run the suite to verify it fails.**
- [ ] **Step 3: Implement.** Distances with `CLLocation.distance(from:)`.
- [ ] **Step 4: Run `LeftoversTests`, `TripWalkTests` and `StopWalkTests`.** Expected: PASS. Run lint.
- [ ] **Step 5: Commit**

```bash
git add loci/loci/Features/Walk/Model/Leftovers.swift loci/loci/Features/Walk/Model/WalkStop.swift loci/lociTests/LeftoversTests.swift
git commit -m "feat(trip-progress): the leftovers model and its walk day"
```

---

### Task 4: Ticks: the time, any day, and a finish said once

**Files:**
- Modify: `Features/LiveDay/Services/StopMarkAPI.swift` (`request(for:)`)
- Modify: `Features/LiveDay/Model/ReorderQueue.swift:212-226` (`noteStatus`)
- Modify: `Features/LiveDay/Model/LiveDayStore.swift` (init, `mark`, `confirm`, a new `extension`)
- Create: `Features/Progress/Services/FinishToast.swift`
- Modify: `Features/Progress/Services/PointsFeedback.swift` (`say`)
- Modify: `Features/LiveDay/UI/LiveDayView.swift:480-502` (`LiveDayFeedback`)
- Test: create `lociTests/TickProgressTests.swift`; `lociTests/StopMarkOutboxTests.swift` (one case)

**Interfaces:**
- Consumes: `TripProgressCopy` (Task 2).
- Produces:
  - `StopMarkAPI.request(for:)` sets `request.markedAt = .init(date: mark.markedAt)` on every tick.
  - `noteStatus` also sets `fromHistory = false` on the stop, whatever the status.
  - `nonisolated struct TickAnswer: Equatable, Sendable { var mark: StopMark; var response: Loci_Gamification_MarkStopResponse; var dayNumber: Int?; var tripTitle: String }`
  - `LiveDayStore.init` gains `celebrate: @escaping @MainActor (TickAnswer) -> Void = { _ in }`, called from `confirm` once per answered tick, after `lastMark` is set.
  - `LiveDayStore.markAnywhere(stopID: String, _ status: LiveStopStatus) async`: a tick on a stop of any day, on that day's id, without selecting it.
  - `LiveDayStore.isUnsent(_ stopID: String) -> Bool`.
  - `nonisolated enum FinishToast { struct Chip: Equatable, Sendable { var label: String; var points: Int }; static func chip(dayFinished: Bool, tripFinished: Bool, everyStop: Bool, points: Int, dayNumber: Int?, tripTitle: String, progressOn: Bool) -> Chip? }`
  - `enum TickCelebration { static func show(_ answer: TickAnswer, progressOn: Bool, feedback: PointsFeedback = .shared); static func finish(tripFinished: Bool, everyStop: Bool, points: Int, tripTitle: String, feedback: PointsFeedback = .shared) }` (in `FinishToast.swift`).
  - `PointsFeedback.say(_ label: String)`: a chip with no points (symbol `flag.checkered`), announced to VoiceOver, bumping `revision`.

**Rules:**
- `FinishToast.chip`, first match wins:
  1. `progressOn` false: `Chip("Stop done", points)` when `points > 0`, else nil. This is today's behaviour.
  2. `everyStop` and a non-empty title: `Chip("Every stop · {title}", 0)`.
  3. `tripFinished`: `Chip("Trip finished", points)`.
  4. `dayFinished` with a day number: `Chip("Day {n} finished", points)`.
  5. `points > 0`: `Chip("Stop done", points)`. Else nil.
- `TickCelebration.show`: a chip with points goes to `feedback.show(points:label:)`, one without to `feedback.say`; then `feedback.unlocked(answer.response.unlocked)` as today.
- `LiveDayFeedback.celebrate` and its `.onChange(of: store.lastMark)` are removed: the store's `celebrate` is the one path, so a tick answered under a walk pushed from Overview, and each tick of a flush, is said.
- `markAnywhere`: split today's `mark(stopID:_:)` into a private `tick(_ stop: LiveStop, dayID: String, _ status: LiveStopStatus)`; `mark` passes the shown day's stop and `dayID`; `markAnywhere` finds the stop's day in `queue.trip`, reads the stop from `LiveDayModel(trip:dayID:statuses:)` built with the same shown statuses `model` uses, and returns without sending when `status(ofStop:)` already equals `status`, when `canEdit` is false or when the stop is being added. Nothing else in `mark(stopID:_:onDay:)` changes.

- [ ] **Step 1: Write the failing tests** (`TickProgressTests`, `@MainActor`; a `StopMarkClient` that records marks and answers from a queue; a temp `StopMarkOutbox`)

```swift
@Test func everyTickCarriesTheTimeItWasMade() {
  let request = StopMarkAPI.request(for: mark(at: t0), timezone: "UTC")
  #expect(request.hasMarkedAt);  #expect(request.markedAt.date == t0)
}
@Test func aTickOnAnotherDayKeepsTheDayShownAndSendsItsOwnDay() async {
  // store shows d1; "f" is on d3
  await store.markAnywhere(stopID: "f", .done)
  #expect(store.dayID == "d1")
  #expect(sent.last?.dayID == "d3");  #expect(sent.last?.stopID == "f")
  #expect(store.status(ofStop: "f") == .done)
}
@Test func aTickThatChangesNothingSendsNothing() async {
  await store.markAnywhere(stopID: "a", .done)        // already done
  #expect(sent.isEmpty)
}
@Test func aRealTickClearsSeenBeforeOnTheCopyInHand() async {
  // "h" is done fromHistory; reopen, then done
  await store.markAnywhere(stopID: "h", .open)
  #expect(stop("h", in: store.queue.server).fromHistory == false)
}
@Test func everyAnswerOfAFlushIsCelebrated() async {          // Review Focus 4
  // offline: tick b and c on d1; then the server answers both, the first with dayFinished
  var seen: [TickAnswer] = []     // via celebrate
  await store.flushTicks()
  #expect(seen.count == 2)
  #expect(seen.first?.response.dayFinished == true);  #expect(seen.first?.dayNumber == 1)
}
@Test func aKeptTickIsLaterSentWithItsOwnDayAndTime() async {  // Review Focus 3
  // the client refuses with .unavailable, then answers
  await store.markAnywhere(stopID: "f", .done)          // made at t0
  #expect(store.isUnsent("f"))
  clock.advance(by: 3600);  await store.flushTicks()
  #expect(sent.last?.dayID == "d3");  #expect(sent.last?.markedAt == t0);  #expect(!store.isUnsent("f"))
}
@Test func theChipForATick() {
  let c = FinishToast.chip
  #expect(c(false, false, false, 8, 1, "Lisbon", false) == .init(label: "Stop done", points: 8))
  #expect(c(true, true, true, 0, 1, "Lisbon", false) == nil)                         // switch off: as today
  #expect(c(true, true, true, 20, 2, "Lisbon", true) == .init(label: "Every stop · Lisbon", points: 0))
  #expect(c(true, true, false, 0, 2, "Lisbon", true) == .init(label: "Trip finished", points: 0))   // pays nothing
  #expect(c(true, false, false, 12, 2, "Lisbon", true) == .init(label: "Day 2 finished", points: 12))
  #expect(c(false, false, false, 0, 2, "Lisbon", true) == nil)
}
@Test func aChipWithNoPointsIsStillShown() {
  let feedback = PointsFeedback()
  TickCelebration.show(answer(tripFinished: true, points: 0), progressOn: true, feedback: feedback)
  #expect(feedback.current?.label == "Trip finished");  #expect(feedback.current?.points == 0)
}
```

- [ ] **Step 2: Run the suite to verify it fails.**
- [ ] **Step 3: Implement.** Keep `LiveDayStore.swift` under 900 lines.
- [ ] **Step 4: Run `TickProgressTests`, `LiveDayStoreTests`, `StopMarkOutboxTests`, `StopWalkTests`.** Expected: PASS (fix any `toEqual`-style request comparison in existing tests by pinning `markedAt`). Run lint.
- [ ] **Step 5: Commit**

```bash
git add loci/loci/Features/LiveDay loci/loci/Features/Progress/Services loci/lociTests/TickProgressTests.swift loci/lociTests/StopMarkOutboxTests.swift
git commit -m "feat(trip-progress): marked_at, a tick on any day, and a finish said once per answer"
```

---

### Task 5: The progress calls, the heal, and the trip screen's wiring

**Files:**
- Create: `Features/Trips/Services/TripProgressClient.swift`
- Create: `Features/Trips/Model/TripProgressModel.swift`, `Features/Trips/Model/FinishHeal.swift`
- Modify: `Features/LiveDay/UI/TripScreen.swift` (`LiveDayEnvironment`, `.onDisappear`)
- Modify: `Features/LiveDay/Model/TripScreenModel.swift` (`makeStore`, `load`)
- Test: create `lociTests/TripProgressModelTests.swift`, `lociTests/FinishHealTests.swift`; `lociTests/TripScreenModelTests.swift` (exists; add to it)

**Interfaces:**
- Consumes: `TickAnswer`, `TickCelebration` (Task 4); `TripProgress.unstampedDays` (Task 2); `LiveDayEnvironment.tripProgress`, `TripProgressGate.isOwner` (Task 1).
- Produces:

```swift
nonisolated struct TripProgressClient: Sendable {
  var get: @Sendable (_ tripID: String) async throws(TripRPCError) -> Loci_Gamification_GetTripProgressResponse
  var markSeen: @Sendable (_ tripID: String, _ stopIDs: [String]) async throws(TripRPCError) -> Loci_Gamification_MarkSeenStopsResponse
  var completeDay: @Sendable (_ tripID: String, _ dayID: String, _ stopsDone: Int) async throws(TripRPCError) -> Loci_Gamification_CompleteTripDayResponse
  static let live: TripProgressClient                    // TripAPI.call(...) on GamificationServiceClient
  static func markSeenRequest(tripID: String, stopIDs: [String], timezone: String = TimeZone.current.identifier) -> Loci_Gamification_MarkSeenStopsRequest
}

@MainActor @Observable final class TripProgressModel {
  enum Marked: Equatable { case marked(Loci_Gamification_MarkSeenStopsResponse), none, failed, off }
  private(set) var seenBefore: [String: Date?]            // stop id → when, nil date when the server gave none
  private(set) var earned: [Loci_Achievement_AchievementSummary]
  private(set) var isMarking: Bool
  init(tripID: String, client: TripProgressClient = .live, switchOn: @escaping @MainActor () -> Bool,
       noteOff: @escaping @MainActor () -> Void = { EntitlementsStore.shared.noteTripProgressUnavailable() })
  func load(isOwner: Bool) async            // asks once; again only after invalidate()
  func invalidate()
  func markSeen(_ stopIDs: [String]) async -> Marked
}

@MainActor final class FinishHeal {
  init(completeDay: @escaping @Sendable (_ tripID: String, _ dayID: String, _ stopsDone: Int) async throws(TripRPCError) -> Loci_Gamification_CompleteTripDayResponse)
  /// Stamps the days of a trip with nothing open and no finish. At most once for the life of this object.
  /// Answers the finishing call's points when a call finished the trip, else nil.
  func heal(_ trip: Loci_Trip_TripDraft) async -> Int?
}
```

- `LiveDayEnvironment` gains `progress = TripProgressClient.live` and `refreshLists: @MainActor @Sendable () async -> Void` (default: `TripListCache.refreshAll(using: .live, cache: .shared)` then `TripListChanges.shared.bump()`; `{}` in previews).
- `TripScreenModel` gains `let progress: TripProgressModel`, `private(set) var hasTicked: Bool`, and `func left() async`.

**Rules:**
- `TripProgressModel.load`: no call unless `isOwner && switchOn()`. `Unimplemented` calls `noteOff()` and empties both lists; any other failure leaves them empty and lets the next `load` ask again.
- `markSeen`: `.off` with no call when the switch is off; `isMarking` true for the call; an empty `markedStopIds` gives `.none`; `Unimplemented` gives `.off` after `noteOff()`; any other error `.failed`. After `.marked` or `.none`, `invalidate()` and `load(isOwner: true)`.
- `FinishHeal.heal`: nothing for a trip with no `unstampedDays`, and that trip can still heal later; otherwise it marks itself used before the first call, calls `completeDay` for each day in turn, stops at the first error, and answers the points of the response whose `tripCompleted` is true.
- `TripScreenModel.makeStore` passes `celebrate:`: `TickCelebration.show(answer, progressOn: environment.tripProgress())`; sets `hasTicked`; calls `progress.invalidate()`; and, when `response.dayFinished || response.tripFinished || response.everyStop`, starts `store.reload()` so the stamp is read from the server.
- `TripScreenModel.load`: after a fresh answer only (`loaded.staleSince == nil`), for the owner with the switch on, `await progress.load(isOwner: true)`, then run the heal; when it answers points, `TickCelebration.finish(tripFinished: true, everyStop: false, points:, tripTitle:)` and `store.reload()`. The no-cache branch (`tripCache == nil`) heals only when `loadTrip` answered.
- `left()`: when `hasTicked` and the switch is on, clear `hasTicked` and `await environment.refreshLists()`. `TripScreen` calls it from `.onDisappear`.

- [ ] **Step 1: Write the failing tests**

```swift
// TripProgressModelTests (@MainActor)
@Test func nothingIsAskedForAMemberOrWithTheSwitchOff() async {
  await model(switchOn: false).load(isOwner: true);  await model(switchOn: true).load(isOwner: false)
  #expect(calls.isEmpty)
}
@Test func readsWhatWasSeenBeforeAndWhatTheTripEarned() async {
  await model.load(isOwner: true)
  #expect(model.seenBefore["b"] == .some(mar2026));  #expect(model.earned.map(\.title) == ["Unfinished Business"])
  await model.load(isOwner: true);  #expect(calls.count == 1)
  model.invalidate();  await model.load(isOwner: true);  #expect(calls.count == 2)
}
@Test func unimplementedSwitchesTheFeatureOff() async {
  await failing(.unimplemented).load(isOwner: true)
  #expect(notedOff == 1);  #expect(model.seenBefore.isEmpty)
}
@Test func markSeenAnswersWhatTheServerMarked() async {       // Review Focus 5
  #expect(await model.markSeen(["b", "c", "d"]) == .marked(response(marked: ["b", "c"])))
  #expect(await answeringNone.markSeen(["b"]) == .none)
  #expect(await failing(.internalError).markSeen(["b"]) == .failed)
  #expect(await failing(.unimplemented).markSeen(["b"]) == .off)
  #expect(TripProgressClient.markSeenRequest(tripID: "t", stopIDs: ["b"], timezone: "Europe/Lisbon").timezone == "Europe/Lisbon")
}
// FinishHealTests (@MainActor)
@Test func stampsEachUnstampedDayOnceAndSaysWhatTheFinishPaid() async {
  #expect(await heal.heal(doneAndSkippedNoStamps) == 30)       // d2's answer: tripCompleted, 30 points
  #expect(calls.map(\.dayID) == ["d1", "d2"])
  #expect(await heal.heal(doneAndSkippedNoStamps) == nil);  #expect(calls.count == 2)
}
@Test func asksNothingWhileAStopIsOpenAndCanStillHealLater() async {
  #expect(await heal.heal(oneOpen) == nil);  #expect(calls.isEmpty)
  _ = await heal.heal(doneAndSkippedNoStamps);  #expect(calls.count == 2)
}
@Test func anErrorEndsTheRun() async { /* d1 fails → one call, nil */ }
// TripScreenModelTests (@MainActor; environment with a temp LocalCache and fakes)
@Test func aFinishingTickSendsNoHeal() async {
  // loaded trip: one open stop. Tick it; the server answers tripFinished. loadTrip is held shut.
  #expect(completeDayCalls.isEmpty)       // the copy in hand looks "nothing open, not finished"; it is not healed
}
@Test func aTripReadFromTheServerAllDoneButUnstampedHealsOnce() async {
  await model.load();  #expect(completeDayCalls.count == 2)
  await model.load();  #expect(completeDayCalls.count == 2)
}
@Test func aStaleCopyAMemberAndTheSwitchOffHealNothing() async { /* three models → no calls */ }
@Test func leavingAfterATickRefreshesTheListsOnce() async {
  await tick();  await model.left();  await model.left()
  #expect(listRefreshes == 1)
}
```

- [ ] **Step 2: Run the three suites to verify they fail.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run the three suites and `TickProgressTests`.** Expected: PASS. Run lint.
- [ ] **Step 5: Commit**

```bash
git add loci/loci/Features/Trips/Services/TripProgressClient.swift loci/loci/Features/Trips/Model/TripProgressModel.swift loci/loci/Features/Trips/Model/FinishHeal.swift loci/loci/Features/LiveDay loci/lociTests/TripProgressModelTests.swift loci/lociTests/FinishHealTests.swift loci/lociTests/TripScreenModelTests.swift
git commit -m "feat(trip-progress): the progress calls, the finish heal and list freshness"
```

---

### Task 6: The card line and the Continue band

**Files:**
- Modify: `Features/Trips/UI/TripRowActions.swift:46-63` (`TripRowLabel`)
- Modify: `Features/Discover/Model/ContinueTrip.swift`, `Features/Discover/Model/HomeTripBand.swift`, `Features/Discover/UI/ContinueTripRow.swift`
- Modify: `Core/Routing/AppRoute.swift` (`.trip`)
- Test: `lociTests/ContinueTripTests.swift`; create `lociTests/TripCardLineTests.swift`; `lociTests/TripScreenModelTests.swift`

**Interfaces:**
- Consumes: `TripProgressText.cardLine`, `TripProgress`, `TripProgressCopy` (Task 2).
- Produces:
  - `TripRowLabel.progressOn: Bool` (default `EntitlementsStore.shared.tripProgress`) and `static func progressLine(_ trip: Loci_Trip_TripDraft, progressOn: Bool, now: Date, timeZone: TimeZone) -> String?`.
  - `ContinueTrip.Kind.pickUp`; `ContinueTrip.pick(trips:now:calendar:progress: Bool = false)`; `ContinueTrip.left: Int` (open + skipped).
  - `HomeTripBand.init(trips:now:calendar:progress:)`, with `cached` and `load` passing `EntitlementsStore.shared.tripProgress`.
  - `AppRoute.trip(id: String, dayID: String? = nil, showsOverview: Bool = false)`, which builds `TripScreen(tripID: id, opensOn: showsOverview ? .overview : nil, dayID: dayID)`.
  - `ContinueTripRow.route(for pick: ContinueTrip) -> AppRoute` (static): `.trip(id:, showsOverview: true)` for `.pickUp`, `.trip(id:)` otherwise.

**Rules:**
- The card line is one more `lociCoordStyle(10)` line under the city/days/date row, for owner and member trips alike, only with the switch on.
- `pick`: an upcoming trip still wins. Else, with `progress`: among own kept trips (`hasSavedAt && !hasOwner`) with no `finishedAt`, `walked > 0` and `left > 0`, the one whose latest walked tick (`done && !fromHistory`, by `statusAt`) is newest, ties by `updatedAt`; kind `.pickUp`. Else the latest kept, as today.
- `ContinueTripRow` for `.pickUp`: kicker `Pick up where you left off`, the title, then a mono `5 left` line; VoiceOver reads all three as one. (owner) The row opens the trip on its Overview tab, where the header's `Pick up where you left off` button starts the walk. The band itself never starts the walk or GPS, and the trip must land on Overview, not Day 1: the row is `NavigationLink(value: Self.route(for: pick))`.

- [ ] **Step 1: Write the failing tests**

```swift
// ContinueTripTests
@Test func anUpcomingTripStillWins() throws { /* upcoming + walked unfinished, progress: true → .upcoming */ }
@Test func theMostRecentlyWalkedUnfinishedTripTakesTheBand() throws {
  let pick = try #require(ContinueTrip.pick(trips: [walkedMar3, walkedMar9, newestKeptNoTicks], now: try at(20), calendar: utc, progress: true))
  #expect(pick.kind == .pickUp);  #expect(pick.trip.id == "walked-mar9");  #expect(pick.left == 5)
}
@Test func aFinishedTripWithSkippedStopsNeverTakesIt() throws { /* P2 → .latestKept */ }
@Test func ticksFromHistoryAloneDoNotCount() throws { /* only fromHistory done stops → .latestKept */ }
@Test func aSharedTripOrADraftNeverTakesIt() throws { /* hasOwner; no savedAt */ }
@Test func withTheSwitchOffTheBandIsAsBefore() throws { /* progress: false → .latestKept */ }
@Test func thePickUpRowOpensTheTripOnOverviewAndNeverTheWalk() {      // owner
  #expect(ContinueTripRow.route(for: pickUpPick) == .trip(id: "walked-mar9", showsOverview: true))
  #expect(ContinueTripRow.route(for: upcomingPick) == .trip(id: "soon"))
  #expect(ContinueTripRow.route(for: latestKeptPick) == .trip(id: "newer"))
}
// TripScreenModelTests (@MainActor)
@Test func aTripOpenedFromTheBandLandsOnOverviewNotDayOne() async {    // owner
  // a past trip whose opening rule says Day 1 (LiveDayFormat.opening == .day)
  let model = TripScreenModel(tripID: trip.id, opensOn: .overview, environment: environment)
  await model.load()
  #expect(model.tab == .overview);  #expect(model.leftovers == nil, "nothing starts the walk")
  #expect(model.store != nil, "the Day is still one tab away")
}
// TripCardLineTests
@Test func theCardLineFollowsTheSwitch() {
  #expect(TripRowLabel.progressLine(sevenOfTwelve, progressOn: true, now: now, timeZone: utc) == "7 of 12 seen")
  #expect(TripRowLabel.progressLine(sevenOfTwelve, progressOn: false, now: now, timeZone: utc) == nil)
  #expect(TripRowLabel.progressLine(memberTrip, progressOn: true, now: now, timeZone: utc) == "2 of 4 seen")
}
```

- [ ] **Step 2: Run both suites to verify they fail.**
- [ ] **Step 3: Implement.** Update every `case let .trip(id, dayID)` match for the new value. `model.leftovers` in the last test exists from Task 10; until then leave that one `#expect` out and add it in Task 10 Step 1 (`grep -rn "\.trip(" loci/loci`).
- [ ] **Step 4: Run both suites.** Expected: PASS. Run lint.
- [ ] **Step 5: Commit**

```bash
git add loci/loci/Features/Trips/UI/TripRowActions.swift loci/loci/Features/Discover loci/loci/Core/Routing/AppRoute.swift loci/lociTests/ContinueTripTests.swift loci/lociTests/TripCardLineTests.swift
git commit -m "feat(trip-progress): progress on trip rows and Pick up on the Continue band"
```

---

### Task 7: The trip page's Walk keeps ticks

**Files:**
- Create: `Features/Trips/Model/TripOverviewLive.swift`
- Modify: `Features/LiveDay/Model/TripScreenModel.swift` (`overviewLive`)
- Modify: `Features/LiveDay/UI/TripScreen.swift:118-124` (`overview`)
- Modify: `Features/Trips/UI/TripEditorView.swift` (init, `:247`)
- Test: `lociTests/TripScreenModelTests.swift`

**Interfaces:**
- Consumes: `LiveDayStore.markAnywhere`, `status(ofStop:)` (Task 4); `TripProgressModel` (Task 5); `WalkTicks(store:dayID:accountID:)`.
- Produces:

```swift
/// What Overview takes from the Day beside it: the ticks as shown, the Walk's ticks, and Pick up.
struct TripOverviewLive {
  var trip: () -> Loci_Trip_TripDraft            // the store's trip: ticks, `fromHistory` and the finish as last read
  var reload: () async -> Void                   // `store.reload()`, and notes that the lists are stale
  var status: (String) -> LiveStopStatus?
  var ticks: (WalkDay) -> WalkTicks?
  var markAnywhere: (String, LiveStopStatus) async -> Void
  var progressOn: () -> Bool
  var progress: TripProgressModel
  var onPickUp: (() -> Void)?          // set by Task 10
}
```

  - `TripScreenModel.overviewLive: TripOverviewLive?` (nil while there is no store).
  - `TripEditorView.init` gains `live: TripOverviewLive? = nil`.

**Rules:**
- `ticks` answers nil unless the store can edit, an account is signed in, and the day is this trip's (`day.tripID == trip.id`, `day.tripDayID != nil`): the same guard as `LiveDayView.ticks(for:)`.
- `TripEditorView`: `.navigationDestination(item: $walkingDay) { WalkDayView(day: $0, ticks: live?.ticks($0)) }`. Nothing else: Overview does not reload when the walk pops.
- **Why no reload.** Overview's own `reload()` runs `syncLists(rebuildsWalk: true)`, which hands the trip to a running walk and, through `ticks.adopt`, to `adoptEdited` on the store the walk is now bound to. That is the wind-back `LiveDayEnvironment.liveDaySync` warns of. So everything this plan draws in Overview from ticks reads `live.trip()` and `live.status`, never Overview's `@State trip`, and a re-read after a tick or a bulk mark is `live.reload()` (the store's own `reload()`, which keeps unsent ticks on top).
- `reload` also sets the model's `hasTicked`, so a bulk mark refreshes the lists on leaving, as a tick does.
- The offline design-preview branch (`environment.overviewTrip`) passes no `live`.
- Not behind the switch: this is the gap the spec names.

- [ ] **Step 1: Write the failing tests** (`TripScreenModelTests`)

```swift
@Test func overviewsWalkGetsTheDayScreensTicks() async throws {
  await model.load()
  let live = try #require(model.overviewLive)
  let day = WalkDay.from(trip: trip, day: trip.days[0])
  let ticks = try #require(live.ticks(day))
  #expect(ticks.tripID == trip.id);  #expect(ticks.dayID == "d1")
  await ticks.mark("b", .done)
  #expect(sent.last?.stopID == "b");  #expect(live.status("b") == .done)
  #expect(live.trip().id == trip.id)
}
@Test func reloadingFromOverviewReadsThroughTheStoreAndMarksTheListsStale() async {
  await model.load();  await model.overviewLive?.reload()
  #expect(tripReads == 2);  #expect(model.hasTicked)
}
@Test func noTicksForAMemberASignedOutPhoneOrAnotherTripsDay() async { /* three cases → nil */ }
```

- [ ] **Step 2: Run the suite to verify it fails.**
- [ ] **Step 3: Implement.** `TripEditorView.swift` gains at most 5 lines here.
- [ ] **Step 4: Run `TripScreenModelTests` and `TripWalkTests`.** Expected: PASS. Run lint.
- [ ] **Step 5: Commit**

```bash
git add loci/loci/Features/Trips/Model/TripOverviewLive.swift loci/loci/Features/LiveDay loci/loci/Features/Trips/UI/TripEditorView.swift loci/lociTests/TripScreenModelTests.swift
git commit -m "fix(walk): a walk started from the trip page keeps its ticks"
```

---

### Task 8: The trip header: progress, the Finished stamp and "Earned here"

**Files:**
- Create: `Features/Trips/UI/TripProgressHeader.swift`, `Features/Trips/UI/TripStampLine.swift`
- Modify: `Features/Trips/UI/TripEditorView.swift` (after the `TripHero` section, `:109-113`)
- Test: create `lociTests/TripProgressHeaderTests.swift`

**Interfaces:**
- Consumes: `TripProgress`, `TripProgressText`, `TripStamp`, `TripProgressCopy` (Task 2); `TripOverviewLive` (Task 7); `TripProgressGate` (Task 1); `AppRoute.achievements(userID:name:)`.
- Produces:

```swift
nonisolated struct TripProgressHeaderModel: Equatable, Sendable {
  var line: String?           // "7 of 12 seen · last walked 3 Mar"
  var stamp: TripStamp?
  var left: Int
  var earned: String?
  var offersPickUp: Bool      // left > 0 and the reader may walk it
  var isEmpty: Bool           // nothing to draw
  init(trip: Loci_Trip_TripDraft, statusOf: (String) -> LiveStopStatus?, earned: [Loci_Achievement_AchievementSummary],
       isOwner: Bool, progressOn: Bool, canPickUp: Bool, now: Date, timeZone: TimeZone)
}
struct TripProgressHeader: View { init(live: TripOverviewLive, isOwner: Bool) }       // draws from live.trip()
/// The stamp alone, for a page that holds only the three facts.
struct TripStampLine: View { init(text: String, onHero: Bool = false) }
```

**Rules:**
- (owner) The header sits in Overview only, as its own `Section` straight after `TripHero`, clear row background. A past or undated trip still opens on Day 1 of the Day tab; Home's band opens such a trip on Overview (Task 6), so the button is in front of the reader there.
- With the switch off the model is empty and the section is not drawn.
- Under way (no `finishedAt`): `line`, and the button `Pick up where you left off` when `offersPickUp`.
- Finished: the stamp text in `TripStampLine`, then the tail and a `Pick up` text button on the same row when `offersPickUp`; no `line`.
- `earned` shows only for the owner; it is a `NavigationLink(value: AppRoute.achievements(userID: "", name: ""))` with a 44 pt minimum height. Check `AchievementsView`'s own call sites for what an empty `name` draws and pass what they pass.
- `canPickUp` is `isOwner && live.onPickUp != nil`. A member sees the line and the stamp, never the button or "Earned here".
- `TripStampLine`: `.lociCoord(10)`, upper case, tracking 1.2, `Color.lociMutedInk`; `onHero` uses `LociTheme.stampInk.opacity(0.75)`. `accessibilityIdentifier("trip-stamp")`. The header's root is `accessibilityIdentifier("trip-progress")`, the button `trip-pick-up`.
- The view calls `live.progress.load(isOwner:)` in a `.task`, and reads `live.status` in `body`, so a tick made in the Walk or the Day moves the count without a reload.

- [ ] **Step 1: Write the failing tests** (`TripProgressHeaderTests`; `m(...)` builds the model in UTC)

```swift
@Test func nothingToSayDrawsNothing() {
  #expect(m(noTicks).isEmpty);  #expect(m(sevenOfTwelve, progressOn: false).isEmpty)
}
@Test func underWayTheCountTheLastWalkAndPickUp() {
  let h = m(sevenOfTwelve)
  #expect(h.line == "7 of 12 seen · last walked 3 Mar");  #expect(h.stamp == nil);  #expect(h.left == 5);  #expect(h.offersPickUp)
}
@Test func aShownTickMovesTheCount() {
  #expect(m(sevenOfTwelve, statusOf: { $0 == "s8" ? .done : nil }).line?.hasPrefix("8 of 12 seen") == true)
}
@Test func noPickUpWithNothingLeftOrForSomeoneWhoCannotWalkIt() {
  #expect(!m(twelveOfTwelveNoFinish).offersPickUp)
  #expect(!m(sevenOfTwelve, isOwner: false).offersPickUp)
  #expect(!m(sevenOfTwelve, canPickUp: false).offersPickUp)
}
@Test func finishedTheStampWhatIsLeftAndNoCountLine() {
  let h = m(finishedThreeSkipped)
  #expect(h.stamp == TripStamp(text: "Finished 3 Mar · over 2 visits", tail: "3 left"));  #expect(h.line == nil);  #expect(h.offersPickUp)
}
@Test func earnedHereIsTheOwnersOnly() {
  #expect(m(finished, earned: earned).earned == "Earned here: Unfinished Business · Trailhead Silver")
  #expect(m(finished, earned: earned, isOwner: false).earned == nil)
}
```

- [ ] **Step 2: Run the suite to verify it fails.**
- [ ] **Step 3: Implement.** `TripEditorView.swift` gains at most 3 lines: `if let live { TripProgressHeader(live: live, isOwner: isOwner) }` inside its own `Section`.
- [ ] **Step 4: Run the suite; build.** Expected: PASS. Run lint.
- [ ] **Step 5: Commit**

```bash
git add loci/loci/Features/Trips/UI/TripProgressHeader.swift loci/loci/Features/Trips/UI/TripStampLine.swift loci/loci/Features/Trips/UI/TripEditorView.swift loci/lociTests/TripProgressHeaderTests.swift
git commit -m "feat(trip-progress): the trip header's progress, stamp and Earned here"
```

---

### Task 9: The leftovers session

**Files:**
- Create: `Features/Walk/Services/LeftoverWalk.swift`
- Modify: `Features/Walk/Model/WalkTicks.swift` (`dayOf`)
- Modify: `Features/Walk/Services/WalkStopPrompt.swift:39-45`, `:57-62`
- Modify: `Features/Walk/Services/StopWalk.swift` (`rebuild(from:)`, in its extension)
- Test: create `lociTests/LeftoverWalkTests.swift`

**Interfaces:**
- Consumes: `Leftovers`, `WalkDay.leftovers`, `leftCityKey` (Task 3); `LiveDayStore.markAnywhere`, `isUnsent`, `status(ofStop:)`, `isOffline`, `orders`, `capability` (Task 4 and existing).
- Produces:

```swift
@MainActor @Observable final class LeftoverWalk {
  enum Phase: Equatable { case ordering, ready(WalkDay), nothingLeft }
  static let orderWait: Duration = .seconds(3)
  private(set) var phase: Phase
  private(set) var cityKey: String?
  private(set) var cityName: String
  /// Every leftover of the city as the walk opened, placed or not, in walking order.
  private(set) var stopIDs: [String]
  init(store: LiveDayStore,
       fix: @escaping @Sendable () async -> CLLocationCoordinate2D?,
       accountID: @escaping () -> String = { AuthSessionManager.shared.currentUserID ?? "" },
       pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) })
  func open(city asked: String? = nil) async
  /// The fix the walk opened with, for `WalkDayView` to start from. Nil when none came in time.
  private(set) var startFix: CLLocationCoordinate2D?
  /// Ready, but no leftover of the city has a position: there is nothing to walk to.
  var isUnwalkable: Bool
  var ticks: WalkTicks?                       // nil until ready
  var cities: [LeftoverCity]                  // from shown ticks, so counts fall as stops are seen
  var leftCount: Int                          // open, as shown, among stopIDs
  func status(_ stopID: String) -> LiveStopStatus?
  func isComeBack(_ stopID: String) -> Bool   // skipped when the walk opened and still shown open
  func end(walkIsOver: Bool) -> LeftoverEnd?
}
```

  - `WalkTicks.dayOf: ((String) -> String?)?` (nil for a day walk).
  - `WalkStopPrompt.userInfo` uses `ticks.dayOf?(stopID) ?? ticks.dayID`; `WalkStopPrompt.mark(from:)` answers nil for a day id that starts with `Leftovers.dayPrefix`.

**How `open` goes** (the order the tests pin):
1. `phase = .ordering`; the Not-now set is emptied. One deadline, `orderWait` from here, covers both the fix and the order.
2. `left = Leftovers.stops(in: store.trip, statusOf: store.status(ofStop:))`. With no leftovers: `phase = .nothingLeft`, stop, and `fix()` is never called. Else race `fix()` against the deadline (`CurrentLocation.fetch` alone may take 15 s); no fix in time is no fix, and its late answer is dropped. `startFix` is what came. `cityKey = Leftovers.chooseCity(left, asked:, fix:)`.
3. Freeze `comeBack = Leftovers.comeBackIDs(left, cityKey:)` and `plan = Leftovers.orderPlan(left, cityKey:, origin: fix)`.
4. The order, decided once:
   - no request, or `store.isOffline`: trip order, no call, no wait;
   - `store.capability.support == .old`: trip order, no call;
   - no fix came by the deadline: trip order, no call;
   - otherwise race one task against what is left of the deadline: the task first runs `store.capability.refresh(using: store.orders)` when support is `.unknown`, and if support is then `.new`, calls `store.orders.suggest(request)`; `Unimplemented` calls `store.capability.noteUnimplemented()`. Whichever ends first decides; an answer after the wait is dropped.
5. `stopIDs = Leftovers.order(plan, answer:)`; `phase = .ready(WalkDay.leftovers(trip: store.trip, city: cityKey, order: stopIDs))`.
6. A second `open` while one runs supersedes it: only the newest sets `phase`.

**The ticks it hands the walk:**
- `tripID` the trip's; `dayID` is `Leftovers.dayID(cityKey)`; `accountID` from the closure; `doubtful`, `trip` and `adopt` as `WalkTicks(store:dayID:accountID:)` sets them; `fixHost` nil (no Fix my day on this walk); `dayOf` is `TripProgress.dayID(ofStop:in: store.trip)`.
- `status`: nil when the trip no longer has the stop, else `Leftovers.shown(store.status(ofStop:), isComeBack:, isNotNow:)`.
- `mark(stopID, status)`:
  - on a come-back stop: put it in Not-now when `status == .skipped`, take it out otherwise. If `status != .done`, the store shows it `.skipped`, and `!store.isUnsent(stopID)`, send nothing.
  - otherwise `await store.markAnywhere(stopID: stopID, status)`.
- `ticks` is nil when the store cannot edit or no account is signed in.

**`StopWalk.rebuild(from:)`:** after `ticks?.adopt?(trip)`, a walk whose day has a `leftCityKey` keeps its day and order. If the stop being walked to (phase `.walking`) is now settled or gone, it walks to `nextIndex(after: index, …)` or finishes; arrived, it runs `arrived()` again. It then returns. Day walks are unchanged.

- [ ] **Step 1: Write the failing tests** (`LeftoverWalkTests`, `@MainActor @Suite(.serialized)`; the Task 3 fixture; a `StopOrderClient` double with a `Gate`; `pause` in the test's hands; `StopOrderCapability()` set per test; `StopWalk(navigator:, live: false, sessions:)` with a temp defaults suite)

```swift
@Test func opensOnTheNearestCityInTheServersOrder() async {
  capability.set(.new);  orderAnswer = ["f", "b", "c"]
  await walk.open()
  #expect(walk.cityKey == "lisbon");  #expect(walk.stopIDs == ["f", "b", "c"])
  guard case .ready(let day) = walk.phase else { Issue.record("not ready"); return }
  #expect(day.id == "trip:\(trip.id):left:lisbon");  #expect(day.stops.map(\.id) == ["f", "b", "c"])
  #expect(orderRequests.first?.points.allSatisfy { !$0.fixed } == true)
}
@Test func offlineOpensInTripOrderWithNoCall() async {        // Review Focus 3
  store.setOffline(true);  await walk.open()
  #expect(walk.stopIDs == ["b", "c", "f"]);  #expect(orderRequests.isEmpty)
}
@Test func aSlowOrderIsDroppedAfterTheWait() async {
  capability.set(.new);  await gate.hold()
  async let opened: Void = walk.open();  await pauses.fire()        // the 3 s pass
  await opened;  #expect(walk.stopIDs == ["b", "c", "f"])
  await gate.open();  #expect(walk.stopIDs == ["b", "c", "f"], "no reshuffle")
}
@Test func anUnknownProbeIsAskedInsideTheSameWait() async {
  capability.set(.unknown)          // the probe answers InvalidArgument, so .new
  await walk.open();  #expect(walk.stopIDs == ["f", "b", "c"])
}
@Test func anOldServerAFailedOrderAndOnePlacedStopOpenInTripOrder() async { /* .old; throws .internalError; porto */ }
@Test func noFixByTheWaitOpensTheFirstCityInTripOrder() async {
  capability.set(.new);  await fixGate.hold()          // fix() never answers
  async let opened: Void = walk.open();  await pauses.fire();  await opened
  #expect(walk.cityKey == "lisbon");  #expect(walk.stopIDs == ["b", "c", "f"])
  #expect(walk.startFix == nil);  #expect(orderRequests.isEmpty)
}
@Test func aCityWithNoPlacedLeftoverIsReadyButUnwalkable() async {
  await unplacedPortoWalk.open(city: "porto")           // Porto's leftovers have no coordinate
  #expect(unplacedPortoWalk.isUnwalkable)
  #expect(unplacedPortoWalk.end(walkIsOver: true)?.title == "Done for now in Porto")
  await walk.open();  #expect(!walk.isUnwalkable)
}
@Test func nothingLeftIsItsOwnState() async {
  await allDoneWalk.open();  #expect(allDoneWalk.phase == .nothingLeft);  #expect(allDoneWalk.ticks == nil)
}
@Test func aSkippedStopComesBackAndNotNowOnItSendsNothing() async {
  await walk.open();  let ticks = try #require(walk.ticks)
  #expect(ticks.status("c") == .open);  #expect(walk.isComeBack("c"))
  await ticks.mark("c", .skipped)
  #expect(sent.isEmpty);  #expect(ticks.status("c") == .skipped);  #expect(!walk.isComeBack("c"))
  await ticks.mark("c", .open)                      // StopWalk.jump: wanting it after all
  #expect(sent.isEmpty);  #expect(ticks.status("c") == .open)
}
@Test func notNowOnAnOpenStopIsANormalSkipOnItsOwnDay() async {
  await ticks.mark("f", .skipped)
  #expect(sent.last?.status == .skipped);  #expect(sent.last?.dayID == "d3")
}
@Test func doneOnAComeBackStopIsSentOnItsOwnDay() async {
  await ticks.mark("c", .done);  #expect(sent.last?.dayID == "d1");  #expect(ticks.status("c") == .done)
}
@Test func aBroughtBackStopThatIsThenSkippedIsSent() async {
  // "c" came back; a tick for it is still unsent (offline done → then Not now)
  /* → the skip is sent, not swallowed */
}
@Test func notNowOnTheComeBackStopThatIsNextSendsNothingAndMovesOn() async {
  // offline, so the order is b, c, f; "c" is the come-back stop
  await stopWalk.start(day, from: lisbon, ticks: walk.ticks)
  #expect(stopWalk.index == 0)
  await arrive(at: "b");  #expect(stopWalk.phase == .arrived)      // two fixes on its pin, as StopWalkTests does
  await stopWalk.answer(done: false);  #expect(stopWalk.upcoming == 1)
  await stopWalk.skip()                                             // the card's "Not now"
  #expect(sent.isEmpty);  #expect(stopWalk.skipped.contains(1));  #expect(stopWalk.upcoming == 2)
}
@Test func theSessionAndTheLockScreenNeverCarryALeftDayToTheServer() async {   // Review Focus 3
  #expect(sessions.stored()?.dayID == "left:lisbon")
  let info = WalkStopPrompt.userInfo(ticks: try #require(walk.ticks), stopID: "f", fix: nil)
  #expect(info[WalkStopPrompt.Key.dayID] as? String == "d3")
  #expect(WalkStopPrompt.mark(from: [WalkStopPrompt.Key.tripID: "t", WalkStopPrompt.Key.dayID: "left:lisbon",
                                     WalkStopPrompt.Key.stopID: "f", WalkStopPrompt.Key.accountID: "u"]) == nil)
}
@Test func theTripReadAgainKeepsTheListAndOrder() async {        // Review Focus 2
  await stopWalk.start(day, from: lisbon, ticks: walk.ticks)      // walking to "f"
  await stopWalk.rebuild(from: tripWithout("f"))
  #expect(stopWalk.stops.map(\.id) == ["f", "b", "c"], "frozen");  #expect(stopWalk.index == 1, "moved on from the stop that left")
  await stopWalk.rebuild(from: tripWith("b", .done))
  #expect(stopWalk.visited.contains(1));  #expect(stopWalk.phase != .idle)
}
@Test func countsAndTheEndFollowShownTicks() async {
  #expect(walk.cities.map(\.count) == [3, 2]);  #expect(walk.leftCount == 3)
  await ticks.mark("b", .done)
  #expect(walk.cities.first?.count == 2);  #expect(walk.leftCount == 2)
  #expect(walk.end(walkIsOver: false) == nil)
  #expect(walk.end(walkIsOver: true)?.title == "Done for now in Lisbon");  #expect(walk.end(walkIsOver: true)?.next?.key == "porto")
}
```

- [ ] **Step 2: Run the suite to verify it fails.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run `LeftoverWalkTests`, `StopWalkTests`, `TripWalkTests`.** Expected: PASS. Run lint.
- [ ] **Step 5: Commit**

```bash
git add loci/loci/Features/Walk loci/lociTests/LeftoverWalkTests.swift
git commit -m "feat(trip-progress): the leftovers walk session: city, order once, skipped comes back"
```

---

### Task 10: The leftovers screen, Pick up and resume

**Files:**
- Create: `Features/Walk/UI/LeftoversWalkView.swift`
- Modify: `Features/Walk/UI/WalkDayView.swift`, `Features/Walk/UI/WalkDayCard.swift`, `Features/Walk/UI/WalkStopList.swift`
- Modify: `Features/Walk/Services/WalkSessionStore.swift` (`WalkResume.leftCity`)
- Modify: `Features/LiveDay/Model/TripScreenModel.swift` (`leftovers`, `pickUp`, `load`), `Features/LiveDay/UI/TripScreen.swift` (init, the destination, `LiveDayEnvironment.leftoverFix`)
- (`Core/Routing/AppRoute.swift` is not touched here: Task 6 made its one change)
- Modify: `Features/LiveDay/UI/LiveDayPreview.swift` (a `leftovers` variant), `Core/DesignPreview.swift` if the variant needs a case
- Test: `lociTests/TripScreenModelTests.swift`; create `lociTests/LeftoverCardTests.swift`; create `lociUITests/PickUpUITests.swift`

**Interfaces:**
- Consumes: `LeftoverWalk` (Task 9); `TripOverviewLive.onPickUp` (Task 7); `TripProgressText.stamp`, `TripProgressCopy` (Task 2).
- Produces:
  - `struct LeftoverRoute: Identifiable, Hashable { var city: String?; var id: String }`.
  - `TripScreenModel.leftovers: LeftoverRoute?` (settable, for the binding), `func pickUp(city: String? = nil)`. Its init gains one seam for tests: `resumeLeftCity: @escaping @MainActor (String) -> String? = { WalkResume.leftCity(toResumeIn: $0) }`. No route opens the walk: the only callers of `pickUp` are the header's button and the resume.
  - `LiveDayEnvironment.leftoverFix: @Sendable () async -> CLLocationCoordinate2D?`, default `{ try? await CurrentLocation.fetch() }`.
  - `WalkResume.leftCity(toResumeIn tripID: String, walk:sessions:accountID:) -> String?`: the city key when the cut-off walk of this trip was a leftovers walk.
  - `LeftoversWalkView(store: LiveDayStore, city: String?, fix:)`.
  - `nonisolated struct LeftoverCard: Equatable, Sendable { var count: String; var endTitle: String?; var next: LeftoverCity?; var stamp: String? }`, built by `LeftoverCard.init(walk: LeftoverWalk, walkIsOver: Bool, trip:, now:, timeZone:)`.
  - `WalkDayView.init` gains `leftovers: LeftoverWalk? = nil`, `onCity: ((String) -> Void)? = nil` and `from: CLLocationCoordinate2D? = nil` (when set, `begin()` starts from it and does not fetch again); `WalkDayCard` gains `leftovers: LeftoverCard? = nil` and `onNext: ((LeftoverCity) -> Void)? = nil`; `WalkStopList` gains `note: (String) -> String? = { _ in nil }`.

**Rules:**
- **Opening.** `model.pickUp(city:)` sets `leftovers` only when there is a store, the reader is the owner and the switch is on. `overviewLive.onPickUp` is `{ self.pickUp() }` under the same three conditions, else nil. (owner) Nothing else opens the walk: not a route, not the Home band.
- **Resume.** In `load()`, once the store exists: `if let key = resumeLeftCity(tripID) { pickUp(city: key) }`. `LiveDayView.resumeWalk` is unchanged: it already finds no day for a `left:` id.
- **The destination** is on `TripScreen`, once, for both tabs: `.navigationDestination(item: $model.leftovers) { LeftoversWalkView(store:, city: $0.city, fix: environment.leftoverFix) }`.
- **`LeftoversWalkView`** holds one `LeftoverWalk` in `@State` and calls `open(city:)` in `.task` once.
  - `.ordering`: `ProgressView(TripProgressCopy.ordering)`, `accessibilityIdentifier("left-ordering")`. No count is drawn.
  - `.nothingLeft`: `LociEmptyState(title: TripProgressCopy.nothingLeft, …)`; the back button is the way out. No walk starts.
  - `.ready(day)`: `WalkDayView(day: day, ticks: walk.ticks, leftovers: walk, onCity: { key in Task { await walk.open(city: key) } }, from: walk.startFix).id(day.id)`, so another city is a new walk (`StopWalk.start` ends the one before).
  - `.ready` and `walk.isUnwalkable`: no `WalkDayView` (its card would offer a "Start walking" that does nothing). `LociEmptyState` titled `Done for now in {city}` with the existing line "Skipping N stops with no location" as its message, and under it the `N left in {city}` button when another city has leftovers. `accessibilityIdentifier("left-unwalkable")`.
- **`WalkDayView` with `leftovers`:**
  - (my call) The city switcher is a capsule over the top of the map, built like `LiveDaySwitcher`, one button per city reading `Lisbon 4`, the walked city selected; drawn only when `leftovers.cities.count >= 2`. Not asked of the owner. `accessibilityIdentifier("left-city-<key>")`.
  - The card's chips slot shows the count `5 left` (`leftovers.leftCount`) in `lociCoordStyle(10)` in place of Fix my day chips.
  - `WalkStopList(walk:, note: { leftovers.isComeBack($0) ? TripProgressCopy.skippedLastTime : nil })`: the note replaces the empty status text of a row.
- **`WalkDayCard` with `leftovers`:** the arrived card's second button reads `Not now` instead of `Skip`; the done card's title is `endTitle` (falling back to `Day walked`), and under it either a bordered button `3 left in Porto` calling `onNext`, or, with no `next` and a `stamp`, `TripStampLine(text: stamp)`.
- **`LeftoverCard`:** `stamp` is `TripProgressText.stamp(trip, TripProgress(trip), …)?.text` only when that progress is `everyStop`; `endTitle` and `next` come from `walk.end(walkIsOver:)`.
- (owner: keep as is) Ticks in this walk happen as in every Walk, on arrival or from the Lock Screen, and stops with no position are left out under the existing "Skipping N stops with no location" line, so such a city ends `Done for now in …`.

- [ ] **Step 1: Write the failing tests**

```swift
// TripScreenModelTests                                              Review Focus 1
@Test func theHeadersButtonOpensTheWalkForTheOwnerWithTheSwitchOn() async {
  await model.load();  #expect(model.leftovers == nil, "loading opens no walk")
  try #require(model.overviewLive?.onPickUp)()
  #expect(model.leftovers != nil);  #expect(model.leftovers?.city == nil)
}
@Test func noButtonAndNoWalkWithTheSwitchOffForAMemberOrWithNoDays() async {
  for m in [model(switchOn: false), memberModel(), noDaysModel()] {
    await m.load();  m.pickUp()
    #expect(m.leftovers == nil);  #expect(m.overviewLive?.onPickUp == nil);  #expect(m.tab != nil)
  }
}
@Test func aCutOffLeftoversWalkIsNotBroughtBackWithTheSwitchOff() async {
  // resumeLeftCity answers "porto"; switch off
  await model(switchOn: false).load();  #expect(model.leftovers == nil)
}
@Test func aCutOffLeftoversWalkReopensOnItsCity() async {
  sessions.save(WalkSession(accountID: "u-1", tripID: trip.id, dayID: "left:porto", startedAt: now, touchedAt: now))
  await model.load();  #expect(model.leftovers?.city == "porto")       // through the resumeLeftCity seam
}
@Test func aCutOffDayWalkIsNotALeftoversWalk() {
  #expect(WalkResume.leftCity(toResumeIn: trip.id, walk: idleWalk, sessions: withDay("d1"), accountID: "u-1") == nil)
}
// LeftoverCardTests (@MainActor)
@Test func theCardWhileWalkingAndAtTheEnd() async {
  #expect(LeftoverCard(walk: walk, walkIsOver: false, trip: trip, now: now, timeZone: utc) == .init(count: "3 left", endTitle: nil, next: nil, stamp: nil))
  // every Lisbon leftover done; Porto still has two
  let end = LeftoverCard(walk: walk, walkIsOver: true, trip: tripLisbonDone, now: now, timeZone: utc)
  #expect(end.endTitle == "All seen in Lisbon");  #expect(end.next?.name == "Porto");  #expect(end.stamp == nil)
}
@Test func theLastCityOfAFinishedTripShowsTheStamp() async {
  let end = LeftoverCard(walk: lastCityWalk, walkIsOver: true, trip: allDoneFinished, now: now, timeZone: utc)
  #expect(end.next == nil);  #expect(end.stamp == "Every stop · 12 Apr · over 3 visits")
}
```

`lociUITests/PickUpUITests.swift` (its own copy of `LiveDayUITests`' private `launch` and `element` helpers; variant `leftovers`: the Barcelona preview trip with stops done, open and skipped in two cities, the environment's `tripProgress` returning true, `leftoverFix` a point in Barcelona, an in-memory `TripProgressClient`):

```swift
@MainActor func testPickUpOpensTheLeftoversWalk() throws {
  let app = try launch("leftovers")
  // Overview → the header
  app.segmentedControls.buttons["Overview"].tap()
  XCTAssertTrue(element("trip-progress", in: app).waitForExistence(timeout: 10))
  element("trip-pick-up", in: app).tap()
  XCTAssertTrue(app.navigationBars["Left to see · Barcelona"].waitForExistence(timeout: 15))
}
```

- [ ] **Step 2: Run the unit suites to verify they fail.**
- [ ] **Step 3: Implement.** The count line carries `accessibilityIdentifier("left-count")`. The UI test asserts only what does not need a walk under way (the header, the tap, the walk's title): the simulator may give no location, and the card's count shows only while walking.
- [ ] **Step 4: Run `TripScreenModelTests`, `LeftoverCardTests`, `TripWalkTests`, then the UI test** (`-only-testing:lociUITests/PickUpUITests`; it skips on a build with no design previews, as `LiveDayUITests` does). Expected: PASS. Run lint.
- [ ] **Step 5: Commit**

```bash
git add loci/loci/Features/Walk loci/loci/Features/LiveDay loci/loci/Core loci/lociTests/TripScreenModelTests.swift loci/lociTests/LeftoverCardTests.swift loci/lociUITests/PickUpUITests.swift
git commit -m "feat(trip-progress): Pick up where you left off: the leftovers walk screen"
```

---

### Task 11: "Been here" and "Mark them seen"

**Files:**
- Create: `Features/Trips/UI/SeenBeforeLine.swift`
- Modify: `Features/Trips/UI/StopRow.swift` (`progressNote`)
- Modify: `Features/Trips/Model/TripOverviewLive.swift` (`note(for:isOwner:)`)
- Modify: `Features/Trips/UI/TripEditorView.swift` (above `ForEach(trip.days…)` at `:162`, and the `StopRow` call at `:312-319`)
- Test: create `lociTests/SeenBeforeTests.swift`

**Interfaces:**
- Consumes: `TripProgressModel.seenBefore`, `markSeen`, `isMarking` (Task 5); `TripProgressText.stopNote` (Task 2); `TickCelebration.finish` (Task 4); `ActionToastCenter`.
- Produces:
  - `StopRow.progressNote: String?` (default nil): one `.lociCoord(10)` upper-case muted line under the name, part of the row's accessibility value.
  - `TripOverviewLive.note(for stop: Loci_Trip_TripStop, isOwner: Bool) -> String?`: nil with the switch off; else `stopNote` on the same stop as `trip()` has it (falling back to the one given), with `shown = status(stop.id) ?? LiveStopStatus(stop.status)` and `seenAt = isOwner ? progress.seenBefore[stop.id] : nil`.
  - `nonisolated enum SeenBefore { static func stopIDs(trip: Loci_Trip_TripDraft, seen: [String: Date?], statusOf: (String) -> LiveStopStatus?) -> [String] }`: the matched stops still open or skipped as shown, in trip order.
  - `SeenBeforeLine(live:isOwner:isOnline:)`, with `@MainActor static func mark(_ ids: [String], live: TripOverviewLive, toasts: ActionToastCenter) async -> String?` (the error to show, or nil).

**Rules:**
- The line draws only for the owner, with the switch on, when `SeenBefore.stopIDs` is not empty: `You've already seen 3 of these places.` and a bordered button `Mark them seen` (`Mark it seen` for one), 44 pt, disabled while `live.progress.isMarking` or `!isOnline`. `accessibilityIdentifier("seen-before")`.
- `mark`:
  - `.marked(r)`: `await live.reload()` (Task 7's rule: through the store, never Overview's own reload); `toasts.show("N marked seen", actionTitle: "Undo") { for id in r.markedStopIds { await live.markAnywhere(id, .open) } }` with N = `r.markedStopIds.count`; `TickCelebration.finish(tripFinished: r.tripFinished, everyStop: r.everyStop, points: 0, tripTitle: live.trip().title)`; `PointsFeedback.shared.unlocked(r.unlocked)`. No per-day chip.
  - `.none`: no toast; the model has already read the line again.
  - `.failed`: answers `We couldn't mark those places. Nothing was changed.`, which the view puts in an `.errorAlert`.
  - `.off`: nothing; the line is gone with the switch.
- `TickCelebration.finish` follows `FinishToast` rules 2 and 3 with the switch on, and says nothing when both flags are false.
- The line and the offered ids are built from `live.trip()`. `TripEditorView.swift` gains at most 4 lines: the `SeenBeforeLine` call and `progressNote: live?.note(for: stop, isOwner: isOwner)`.
- Not drawn on `SharedTripView`, which passes no note.

- [ ] **Step 1: Write the failing tests** (`SeenBeforeTests`, `@MainActor`; an `ActionToastCenter` with injected `sleep`)

```swift
@Test func onlyStopsStillOpenOrSkippedAsShownAreOffered() {
  let seen: [String: Date?] = ["a": mar2026, "b": mar2026, "c": nil, "gone": mar2026]   // a is done
  #expect(SeenBefore.stopIDs(trip: trip, seen: seen, statusOf: { _ in nil }) == ["b", "c"])
  #expect(SeenBefore.stopIDs(trip: trip, seen: seen, statusOf: { $0 == "b" ? .done : nil }) == ["c"])
}
@Test func theNoteFollowsTheSwitchAndTheOwner() {
  #expect(live(progressOn: false).note(for: stop("b"), isOwner: true) == nil)
  #expect(live().note(for: stop("b"), isOwner: true) == "Been here · Mar 2026")
  #expect(live().note(for: stop("b"), isOwner: false) == nil)
  #expect(live().note(for: historyDone, isOwner: true) == "Seen before")
  #expect(live(status: [historyDone.id: .open]).note(for: historyDone, isOwner: true) == nil)
}
@Test func theToastCountsWhatTheServerMarkedAndUndoReopensExactlyThose() async {   // Review Focus 5
  // asked b, c, d; the server marks b and c
  let error = await SeenBeforeLine.mark(["b", "c", "d"], live: live, toasts: toasts)      // live.reload counts
  #expect(error == nil);  #expect(reloads == 1)
  #expect(toasts.current?.message == "2 marked seen");  #expect(toasts.current?.actionTitle == "Undo")
  await toasts.performAction()
  #expect(reopened == ["b", "c"])
}
@Test func noneMarkedIsNoToast() async { /* .none → toasts.current == nil, error nil */ }
@Test func aFailureSaysNothingWasChanged() async {
  #expect(await SeenBeforeLine.mark(["b"], live: failingLive, toasts: toasts) == "We couldn't mark those places. Nothing was changed.")
  #expect(toasts.current == nil)
}
@Test func aBulkMarkThatFinishesTheTripSaysItOnceAndNoDay() async {
  // response: tripFinished, daysFinished 2 → one chip "Trip finished"
}
```

- [ ] **Step 2: Run the suite to verify it fails.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run `SeenBeforeTests`, `TripProgressModelTests`; build.** Expected: PASS. Run lint; confirm `TripEditorView.swift` is under 900 lines.
- [ ] **Step 5: Commit**

```bash
git add loci/loci/Features/Trips loci/lociTests/SeenBeforeTests.swift
git commit -m "feat(trip-progress): Been here, Seen before and one-tap Mark them seen"
```

---

### Task 12: The stamp on shared trips and the recap line

**Files:**
- Modify: `Features/Social/UI/SharedTripView.swift:19-21`
- Modify: `Features/Recap/UI/RecapCardView.swift:355-385` (`DaysCardView`)
- Create: `Features/Trips/Model/SharedStamp.swift`
- Test: create `lociTests/SharedStampTests.swift`

**Interfaces:**
- Consumes: `TripProgressText.stampText`, `finishOnLine`, `TripProgress` (Task 2); `TripProgressGate.stampShown` (Task 1); `TripStampLine` (Task 8).
- Produces: `nonisolated enum SharedStamp { static func text(_ trip: Loci_Trip_TripDraft, accountID: String?, switchOn: Bool, now: Date, timeZone: TimeZone) -> String?; static func recapLine(_ card: Loci_Recap_DaysCard, accountID: String?, switchOn: Bool, now: Date) -> String? }`.

**Rules:**
- `SharedTripView`: `TripStampLine(text:)` as a row straight under the hero's section, when `SharedStamp.text` answers. Only the stamp text: never the tail, never Pick up, never a stop note.
- `DaysCardView`: one more `Text` in `k.body(4.1)` under `card.headline`, when `recapLine` answers.
- Both read `AuthSessionManager.shared.currentUserID` and `EntitlementsStore.shared.tripProgress` at the call site.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func aSharedTripsStampFollowsP1() {
  #expect(SharedStamp.text(finishedTwoVisits, accountID: nil, switchOn: false, now: now, timeZone: utc) == "Finished 3 Mar · over 2 visits")
  #expect(SharedStamp.text(finishedTwoVisits, accountID: "u-1", switchOn: false, now: now, timeZone: utc) == nil)
  #expect(SharedStamp.text(allDoneFinished, accountID: "u-1", switchOn: true, now: now, timeZone: utc) == "Every stop · 12 Apr · over 3 visits")
  #expect(SharedStamp.text(notFinished, accountID: nil, switchOn: true, now: now, timeZone: utc) == nil)
}
@Test func theRecapLine() {
  var card = Loci_Recap_DaysCard();  card.finishedOn = "2026-03-03";  card.visits = 2
  #expect(SharedStamp.recapLine(card, accountID: "u-1", switchOn: true, now: now) == "Finished 3 Mar · over 2 visits")
  #expect(SharedStamp.recapLine(card, accountID: "u-1", switchOn: false, now: now) == nil)
  #expect(SharedStamp.recapLine(Loci_Recap_DaysCard(), accountID: nil, switchOn: true, now: now) == nil)
}
```

- [ ] **Step 2: Run the suite to verify it fails.**
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run the suite and `RecapRulesTests`; build.** Expected: PASS. Run lint.
- [ ] **Step 5: Commit**

```bash
git add loci/loci/Features/Social/UI/SharedTripView.swift loci/loci/Features/Recap/UI/RecapCardView.swift loci/loci/Features/Trips/Model/SharedStamp.swift loci/lociTests/SharedStampTests.swift
git commit -m "feat(trip-progress): the Finished stamp on shared trips and the recap"
```

---

### Task 13: The full check

**Files:**
- Modify: `CHANGELOG.md` (one entry under the unreleased heading, in the file's existing style)

- [ ] **Step 1: Run all tests** (`-only-testing:lociTests`). Expected: PASS. A failure in a suite this plan did not touch is checked against `90f124b` before it is called pre-existing.
- [ ] **Step 2: Run the UI tests this plan touches:** `-only-testing:lociUITests/PickUpUITests -only-testing:lociUITests/LiveDayUITests`.
- [ ] **Step 3: Lint:** `./scripts/format.sh --skip-install --lint-only`, zero findings. `wc -l` on `TripEditorView.swift`, `LiveDayStore.swift`, `StopWalk.swift`: each under 900.
- [ ] **Step 4: Audit the switch.**

```bash
grep -rn "tripProgress\|progressOn" loci/loci --include="*.swift" | grep -v "^loci/loci/Core/Entitlements"
```

Expected: every new surface (the card line, the band's Pick up, the header, `onPickUp`, the resume, Been here and its line, the stop note, the finish chips, the heal, the list refresh, the shared stamp, the recap line) reads the switch through one of these. A surface not on the list is a bug: gate it and add its "switch off" test to the task that owns it. The three always-on changes are the ones Global Constraints names.

- [ ] **Step 5: Audit positions.** `grep -rn "leftoverFix\|chooseCity\|orderPlan" loci/loci --include="*.swift"`: no result sits next to a `Logger`, `print` or `Analytics.capture`.
- [ ] **Step 6: Write the owner's device checklist into the PR description** (not run by an agent; it needs the server switch on and a phone):
  1. Tick across two days, leave, reopen: the header reads `N of M seen · last walked …`; My trips and Saved show the line.
  2. Home's band opens the trip on Overview and starts no walk; Pick up from the header there: only open and skipped stops of one city, the skipped ones marked `skipped last time`; `Not now` on one sends nothing.
  3. Airplane mode in the walk: Done on arrival is kept; back online it syncs, and the Day tab did not jump to another day.
  4. Lock Screen Done after killing the app: the stop is done on its own day.
  5. Finish the trip: one chip, then the stamp; `Earned here` opens Achievements.
  6. A walk started from Overview's Walk button keeps its ticks.
  7. Mark them seen, then Undo.
  8. With the switch off: none of the above shows; ticks still work.
- [ ] **Step 7: Commit**

```bash
git add CHANGELOG.md
git commit -m "docs(changelog): trip progress on iOS"
```

---

## Follow-up (not in this plan)

- **The stamp on `/share` and `/j` equivalents** (`AppLink.shared(code:)`, `AppLink.tripInvite(code:)`): they wait for the same proto and server change the web's do (P4). `TripStampLine` takes only a text built from `finishedAt`, `everyStop` and `visits`, so they adopt it with no rework.
- **`?view=left` links.** `AppLink` reads `view=overview` only (`AppRouter.swift:203-206`). Not built: the owner's answer for the Home band is that only the header's button starts the walk, so a link that did would need its own decision.
- **Old bookmarks** (`SavedItineraryView`, `SavedView.swift:294`) have no trip or stop ids and stay as they are until loci-connect-api #196.
