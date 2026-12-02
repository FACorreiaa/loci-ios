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

Add day and Remove day show on single-city trips only (`cities.count <= 1`). A non-empty `userNote` shows under the AI caption in `StopRow` for every role; only the owner can edit it. A version conflict reloads the trip and raises the existing "This trip changed on another device" alert. When an edit changes `hasSavedAt` (the server keeps a draft on any edit) the filtered list caches are dropped. The result page's `TripEditSession.setNote` sends the same RPC through `TripEditClient.setStopNote`, which delegates to `TripTrackingClient.live`.
