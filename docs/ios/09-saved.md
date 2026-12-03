# Slice 9: Saved

| iOS | Web | Service | RPC → fields sent |
|---|---|---|---|
| Saved › Places | `/saved?view=places` (`/favorites` redirects) | `FavoritesService` | `GetFavorites{userId, limit: 1000}` (userId must be non-empty for validation; the server uses the token), `RemoveFromFavorites{userId, itemId, contentType}` |
| Saved › Itineraries | `/saved?view=itineraries` (`/bookmarks` redirects) | `ItineraryService` | `GetUserItineraries{pagination{1, 100}}` (100 is the validation cap), `DeleteBookmark{itineraryId}` |
| Saved › Itineraries, server with trip tracking | same | `TripService` | `ListTrips{filter: KEPT, includeMember: false}` (rows open the trip editor), plus `DELETED` and `DRAFTS` own lists (cache ids `kept-own`, `deleted`, `drafts-own`) used only to hide twin bookmarks |
| Saved itinerary page | | — | Markdown content, share, and a link to the session that made it |

Web's offline IndexedDB copy has no counterpart yet (Phase 2, SwiftData).

## Itineraries with trip tracking

When the server has trip tracking (`TripTrackingStore.support == .new`), Saved › Itineraries lists the user's own kept trips first. They open the trip editor (`AppRoute.trip`) and carry My trips' row actions (delete with Undo, rename, duplicate, keep or move to drafts). Below them, under "Older saves", come the bookmarks that no trip stands in for, opened with `SavedItineraryView` and removable with Delete only. The empty state shows only when both lists are empty and the kept list loaded: when it fails with no copy on the phone, Saved raises the error alert instead, even if places and bookmarks loaded. Drafts are never listed. A row action, here or on another page, reloads Saved only through `TripListChanges`.

A bookmark is hidden when it matches a kept, deleted or draft trip (`SavedItineraries.older`):

1. its id is a trip id;
2. its session id is a trip's `sourceSessionID` or one of its `cities[].sessionID`;
3. (web only);
4. it has no session id and its title, lowercased, trimmed and whitespace-collapsed, equals a kept or deleted trip's title. Drafts never hide a bookmark by title.

A deleted trip's twin bookmark stays hidden for the 30 days the trip is kept; after the purge it may reappear under Older saves.

On an old or unknown server, or after the first Unimplemented flips the support to `.old`, Saved shows exactly the bookmark list it showed before (bare rows, with no section), never an empty one, and an Unimplemented kept list is not an error.
