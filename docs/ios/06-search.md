# Slice 6: streaming search, results, Ask Loci

| iOS screen | Web route | Service | RPC → fields sent |
|---|---|---|---|
| Composer (Ask Loci, results follow-ups; Discover and Nearby next) | Dashboard hero, `/chat` | `ChatService` | `StreamChat{message, cityName?, profileId, userLocation?, requestId, sessionId? (follow-up)}` |
| Default profile lookup before a search | `DeskHero` | `ProfileService` | `GetUserPreferenceProfiles{}`. If there is no profile, a sheet opens Settings › Travel profiles, as web does |
| Reattach after the background | `resume-live.ts` | `ChatService` | `StreamChat{sessionId, resumeToken: lastEventId, message, requestId, …}` |
| Reconcile or restore | `restoreOrHydrateSession` | `ChatService` | `GetChatSession{sessionId}` → `session.currentItinerary` |
| Result page `/itinerary`, `/hotels`, `/restaurants`, `/activities` | same | — | Live state from the stream |
| Save (itinerary) | `/itinerary` Save | `ItineraryService` | `BookmarkItinerary{primaryCityName, title, description, tags: [], isPublic: false, sessionId}` |
| Ask Loci list | `/chat` | `ChatService` | `GetChatSessions{pagination{page:1, pageSize:25}}` (web also sends `userId`; the server ignores it) |

Code: `Features/Search/` — `SearchState` (reducer), `SearchEnvelope` / `SearchStore` (persistence), `ChatStreamClient`, `SearchNotifier`, `SearchSessionController`, and the UI (`SearchComposer`, `SearchResultsView`, `Chat/UI/AssistantView`).

Order change: this slice shipped before Discover (4) and Nearby (5), because both of them start searches through it.

The notification and resume design is in `../ios-search-notifications.md`.

## Trip edits

"Add X and Y to my latest saved itinerary", typed in any chat box, can be answered as an edit to a trip instead of a search. The app opts in by sending a capability, and the server decides per message. An edit costs one edit unit and no search quota.

| Surface (`TripTurnSurface`) | Box | Where the card shows |
|---|---|---|
| `.discover` | Discover | Above the box, no navigation |
| `.assistant` | Ask Loci tab (`SearchComposer`) | Above the box, no navigation |
| `.results(sessionId:)` | Follow-up on a results page | In the transcript, under the typed words |
| `.planner(tripId:)` | Planner sheet on a trip | In the sheet |
| Ask Loci overlay | `AskLociController` (unary `AskAssistant`) | A card in the panel; see below |

The first four go through `StreamChat` with `capabilities = [CLIENT_CAPABILITY_TRIP_EDIT]`. A request with no surface (`NearbyView`, `rerun`, `runAgain`) sends no capability and behaves exactly as before. Cards are keyed by the request id the client sent. Several composers share one `SearchSessionController`, so each panel shows only its own surface's turn (`TripTurnCards.turn(_:for:)`).

**The handled turn.** A turn is "handled" when every event so far is a trip event (`trip_edit`, `trip_pick`, `action_proposal`, `complete`, `error`; `TripTurn.onlyTripEvents`, stored on the envelope as `tripOnly`) and the `complete` carries no `loadFromSession`. A handled turn ends as a card, not as a search: it saves no result, leaves the previous search state and the results page alone, and charges no search. Any other event (`start`, `progress`, ...) makes it a search, and the usual search path takes over. The card shows the edited trip, what was added and changed, and the places the server could not find.

- Places not found are plain text. The card has no "Add anyway" chip: `UnresolvedPlace` carries only query, city and day, and the server fills it for a failed remove, move or replace as well as a failed add, so the client cannot tell them apart without reading message text. The chip waits on a server field that names the edit kind.
- Search instead sends the same words as a search (`searchInstead()`, guarded, one search per card). The applied edit stays; the card reads "Searched instead" with "Your trip keeps this change. Undo it if you didn't want it." while Undo is possible. From a Discover or Ask Loci panel the search pushes the results page once; on a results page the card changes in place.
- A message that names two trips returns a pick card; a pick re-sends the request with the chosen trip (`pick(tripID:)`).
- A follow-up on a results page keeps the itinerary on screen under the card (`SearchResultsView.keepsAnswer`) and shows an in-flight bubble. The page scrolls to the turn once when its bubble, its answer or a new notice first shows (`SearchResultsView.turnScroll`), since the follow-up box sits under a long itinerary. The typed words show once as a user bubble above the card, only on a results page.

**Re-send versus resume.** After a trip event the stored `lastEventId` is the edit's, so the usual resume would send it as a resume token and could charge a search. A trip-only turn is therefore re-sent with the same request id and no token, in `streamEnded`, `streamFailed` and the foreground `resume` (`recovery(for:)`). The background refresh (`reconcileInBackground`) leaves it for the foreground, since a session read there could only finish it as a search. A drop after a search event resumes as today. Retries:

- `Aborted` (server still working on the same request) is retried at 2, 4 and 8 seconds, then shown as a notice.
- A drop after a trip event re-sends at 2 and 4 seconds, then settles with the cards shown.
- A drop after only cards (`action_proposal`) is an answer: no notice, no Try again.
- A drop before any answer shows "Try again" with the same request id. It is never re-sent automatically. In a continued session one free session read comes first: only an assistant reply posted since the start (not a proactive one) means the request ran as a search and finishes it. A handled trip turn writes no session message, and `updated_at` moves for watch runs and other devices.
- On return to the app, a trip-only request older than 10 minutes (`generationDeadline`, from `startedAt`) is not re-sent: it shows "Try again" with the same request id, or, when its cards already show, settles on them. Past the server's 48-hour edit log a re-send would be routed afresh, applied again and charged.

Limits and conflicts come from the Connect code and the `X-Loci-Quota-Reason` header (in a stream, its trailers), never from message text (`TripStreamError`, `QuotaReason`). The edit and re-plan limits show a notice with "See Pro plans" for every plan.

**Ask Loci overlay.** `AskAssistant` is sent with `ASSISTANT_CAPABILITY_TRIP_EDIT`. When the server applies an add, the reply carries a `trip_edit` and the overlay draws the same edited-trip card (`AskLociCard.tripEdit`), without Search instead. The panel hosts its own toast (`actionToastHost`), because the overlay is drawn above the tab bar's toast host; "Open trip" closes the overlay, then opens the trip.

**JSON dependency.** `ConnectTransport` builds both protocol clients with `JSONCodec()` (`ConnectTransport.swift`), so the capability goes out as an enum name and the new fields (`include_trip_edits`, ...) as JSON keys. A server older than loci-api 0a8b946 (server PR #194) is safe only if its JSON decoding discards names and keys it does not know; the owner's optional pass against the pre-trip-edit server (e008d54) is the proof (`.superpowers/sdd/2026-12-04-trip-edit-phase4b-ios/owner-checklist.md`). The proto checkout used here is v5.59.0-3.

**Analytics.** `trip_edit_applied`, `trip_edit_undone` (counts only: added, changed, unresolved), `trip_edit_search_instead` and `trip_pick_chosen` (surface). Names follow the web 4a plan; web has not shipped them yet.

Code: `Features/Search/Model/TripTurn.swift` (`TripTurn`, `TripEditModel`, `TripEditCopy`, `TripTurnSurface`), the `// MARK: - Trip turn` and `// MARK: - Trip recovery` extensions in `SearchSessionController.swift`, `Features/Trips/UI/TripTurnCards.swift`, `TripEditCardView.swift`.
