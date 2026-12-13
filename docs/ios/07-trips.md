# Slice 7: Trips

| iOS | Web | Service | RPC → fields sent |
|---|---|---|---|
| My trips (Calendar tab › list) | `/trips` | `TripService` | `ListTrips{pagination{1, 50}}` |
| Editor | `/trips/:id` | `TripService` | `GetTrip{tripId}` |
| Reorder (Edit › drag) | drag | | `ReorderStops{tripId, dayId, orderedStopIds, baseVersion}` |
| Rename (swipe) | | | `RenameStop{tripId, stopId, name, baseVersion}` |
| Duration stepper (Edit) | | | `EditStopDuration{tripId, stopId, startMinute?, durationMinutes, baseVersion}` |
| Preferences (pace, budget, mobility, day window) | `TripPreferences` | | `SetConstraint{tripId, constraints{…merged patch}, baseVersion}` (see `17-trip-extras.md`) |
| Add a place (Edit › search) | `PlacePicker` | `PoiService` + `TripService` | `SearchPOI{query, cityName, searchType: "semantic"}` then `AddStop{tripId, dayId, stop{id, poiId, orderIndex, name, notes}, baseVersion}` |
| Replace (swipe) | | | `ReplaceStop{tripId, stopId, replacement, baseVersion}` |
| Remove (swipe) | | | `RemoveStop{tripId, stopId, baseVersion}` |
| Share | | | `ShareTrip{tripId, isPublic: true}` → `ShareLink` with the URL |
| Export | `TripExportMenu` | | `ExportTrip{tripId, format: ics/pdf/markdown}` → file, `ShareLink` |
| Checklists (suggestions, packing, expenses) | `TripChecklists` | | `SuggestPacking`, `GetTripChecklist`, `UpsertChecklistItem`, `DeleteChecklistItem`, `DismissPackingSuggestion` (see `17-trip-extras.md`) |
| Add to Apple Calendar | | EventKit | existing `AppleCalendar.writeTrip` |
| History (editor toolbar menu) | | `TripService` | `ListTripVersions{tripId, pagination{1, 50}}`, `RestoreTripVersion{tripId, version, baseVersion}` |

Every edit adopts the `TripDraft` the server returns; its `version` is the next `baseVersion`, so a conflicting edit from another device fails instead of merging. Pro-only export limits are enforced by the server; the page applies the same gate first (`TripExportGate`, `17-trip-extras.md`). A stale `baseVersion` raises "This trip changed on another device" with a reload.

## History

`TripHistorySheet` lists the trip's saved versions, newest first: the summary (or "Version n"), what wrote it (`editor` Edited, `note` Note, `rename` Renamed, `restore` Restored, `chat` Loci, anything else Saved) and a relative time. The newest version is tagged "Current" and has no Restore. Restore asks "Restore this version? Your current plan stays in history." and sends `RestoreTripVersion` against the editor's current version, then hands the restored `TripDraft` to the editor's `adopt`. The list reloads each time the sheet opens. A version conflict reloads the list and says "This trip changed. Try again."; the retry uses the newest version the reload found. Other failures show in an alert. Owner-only, like every tracking RPC.

## Rename, days, notes and delete

Owner-only, on a server with trip tracking (`TripTrackingStore.support == .new`), and only on a copy the server has confirmed; an old or unknown server, a co-planner and a viewer see none of it (`TripEditorGate`). All of it runs through the editor's serial `enqueue`, and each edit reads the trip as it stands when it runs (`TripEditorActions`), so a day id or `baseVersion` always comes from the trip just adopted.

| iOS | RPC → fields sent |
|---|---|
| Rename (toolbar menu › `RenameTripSheet`) | `RenameTrip{tripId, title, baseVersion}`; the title is trimmed, 1 to 120 characters, and an unchanged title sends nothing |
| Add day (Edit › after the last day) | `AddDay{tripId, afterDayId: last day, baseVersion}` |
| Remove day (Edit › day header) | `RemoveDay{tripId, dayId, baseVersion}`; asks "Remove day n and its m stops?" ("stop" when m is 1); disabled on the last day |
| Note (leading swipe › `StopNoteSheet`) | `SetStopNote{tripId, stopId, note, baseVersion}`; up to 2000 characters with a counter, saved on Done, nothing sent when unchanged |
| History (toolbar menu) | see History above |
| Delete trip (toolbar menu) | `DeleteTrip{tripId}` after a confirmation ("Deleted trips are removed after 30 days."); then the trip leaves the cached lists, the page closes and the toast "Trip deleted" offers Undo (`RestoreDeletedTrip`, then the filtered lists are dropped; a failed Undo says "Could not restore the trip") |

Add day and Remove day show on single-city trips only (`cities.count <= 1`). A non-empty `userNote` shows under the AI caption in `StopRow` for every role; only the owner can edit it, counted in Unicode scalars (the server counts runes). A version conflict reloads the trip and raises the existing "This trip changed on another device" alert, and a note or day that is no longer on the trip reloads it and says "This trip changed. Try again." A note or title that failed to save comes back in its sheet, seeded with what was typed, once the alert is dismissed; a swipe down cannot discard changed text (Cancel does). When an edit changes `hasSavedAt` (the server keeps a draft on any edit) the filtered list caches are dropped. The editor writes the trip's own cached copy before it tells the lists.

`TripListChanges.shared` is a counter bumped by every mutation that changes list membership: delete, Undo, restore, keep, duplicate, rename, the editor's history restore and an editor edit that changes `hasSavedAt`. Each mutation drops the filtered list caches where membership can change, awaits `TripListCache.refreshAll` (which writes "all"), then bumps once. The bump is the only thing that reloads a screen: My trips and Saved reload their lists (a row action in `TripsListStore` does not reload its own rows), and Home re-reads "all". Delete and Undo live in one helper (`TripDeletion`) used by `TripsListStore` and the editor, so an Undo after an editor delete brings the trip back to the lists. A delete also ends the Live Activity when it runs a day of that trip (`TripDayActivityController.runningTripID`, the adopted day or the one recorded before a relaunch); Undo does not restart it. The Add to trip sheet hosts the toast itself (`actionToastHost`), since the tab bar's host is hidden behind it, and sign-out dismisses any toast still showing, Undo included.

Home owns the freshness of "all": many edits never refresh it (results-page edits, bookmarks, Compare, packs, shared copies), and an install from before trip tracking has a copy with no `savedAt`. So Discover shows its trip band (Today, else "Continue your latest trip") from the cached "all" at once, refreshes "all" alongside the page load and on pull to refresh, then shows it again (`HomeTripBand`); offline the cached band stays. On the bump it only re-reads the cache.

My trips' row actions: Delete is a trailing swipe and Rename a leading one; Duplicate and Keep (or Move to drafts) are in the context menu and are also VoiceOver actions on the row. A Recently deleted row opens nothing, so it has a visible Restore button as well as the trailing swipe. While the support is still `.unknown` (the launch probe runs alongside the other launch refreshes), My trips and Saved probe before they load; a probe that cannot tell keeps today's UI.

Add to trip (`AddToTripStore`) lists kept trips first, then drafts, each group in the server's order. After an add, or a new trip made from the sheet, it calls `TripListCache.invalidateFiltered()`, awaits `refreshAll`, then bumps `TripListChanges` once, because the server auto-keeps a draft on any edit and the trip can move into Kept. StopCard's context menu and its accessibility actions offer "Add to trip" on every card but hotels (which keep `StayTripPickerSheet`), and Nearby rows offer it from a long press. Gastronomy rows are city guide content, not places, so they have no action.

## AI trip edits

Edits made by chat ("add X to my latest saved itinerary", see `06-search.md`) arrive as a `trip_edit` payload with the updated `TripDraft`. Three pieces turn it into app state (`Features/Trips/Services/TripEditApplier.swift`):

- **`TripEditApplier`** runs on every applied edit. It writes the payload trip to the trip's cached copy only when no copy exists or the payload `version` is not older than the cached one (a replay must not roll the cache back). Then it awaits `TripListCache.refreshAll`, bumps `TripListChanges` once and tells `AskLociController.tripChanged()`. It checks Undo's status again after the fetch: only if the edit was not undone meanwhile does it set the highlights and show the toast "Trip updated" with Undo. A replay after Undo, or after the toast went, shows nothing again.
- **`TripEditUndo`** restores the version before the edit: `RestoreTripVersion{tripId, version: priorVersion, baseVersion: appliedVersion}`. It sets `.undoing` before its first `await`, so Undo from the card and from the toast sends one restore, and the card stays "Undone". A version conflict (read from the Connect code) reads "stale" with its own toast; other errors let the card offer Undo again. Undo is offered to the owner only; a co-planner's edit is a suggestion (`awaitsOwner`).
- **`TripEditHighlights`** (`@Observable`, one entry per trip) holds the added and changed stop ids for 10 minutes. `StopRow(highlight:)` draws a 2 pt ring (green for added, coral for changed) and the accessibility value "Added by Loci" or "Changed by Loci". Rings go when the time runs out without anything redrawing, when the trip is edited again (the Day clears them when `trip.version` changes), and on Undo. A newer edit keeps its own rings when an older entry expires.

`TripScreen` opens on Overview when an edit's stops are waiting and no day was named, and scrolls to the first edited stop. A named day wins, and so does today's Day on a trip's live day, since the Day draws the rings too. Opening a trip from an edit card, a toast or Recents goes through `AppRouter.open(.trip(id:))`, which switches to the Calendar tab. The trip page's re-plan limit shows "See Pro plans".
