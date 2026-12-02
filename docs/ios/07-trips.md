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
