import Foundation
import PostHog

/// Product analytics, kept behind one typed seam (web: src/lib/analytics.ts).
///
/// Event names are shared with web on purpose: the funnel is one dataset, and
/// an iOS signup must count in the same "strangers" number as a web one.
/// Adding a case here is a deliberate act — an event nobody reads is noise.
enum AnalyticsEvent: String {
  /// A stranger finished sign-up. Metric: stranger signups.
  case signupCompleted = "signup_completed"
  /// A search reached COMPLETE. Metric: finished first itinerary (first per person, in PostHog).
  case itineraryFinished = "itinerary_finished"
  /// A place went into a list (`surface: "list"`, `content_type`), as web's
  /// useAddToListMutation sends it. Metric: saves per active user.
  case poiSaved = "poi_saved"
  /// A City Pack's page loaded ({slug}). Web has no equivalent yet.
  case packViewed = "pack_viewed"
  /// A pack was opened as the caller's own trip ({slug}). Web has no equivalent yet.
  case packClaimed = "pack_claimed"
  /// A review was posted or edited (`rating`, `is_edit`); web sends the same
  /// name from its reviews page. Metric: contributions per active user.
  case reviewSubmitted = "review_submitted"
  case reviewReported = "review_reported"
  /// A trip export reached the share sheet. Properties: format (ics|pdf|markdown), day_count.
  case tripExported = "trip_exported"
  /// A trip got a link (SetTripVisibility to friends, link or public). Properties: content_type ("trip").
  case shareLinkCreated = "share_link_created"
  /// A list item's note, day or time was edited. Properties: has_note, has_day, has_time.
  case listItemEdited = "list_item_edited"
  case passwordReset = "password_reset"
  case emailChangeRequested = "email_change_requested"
  case emailChangeConfirmed = "email_change_confirmed"
  /// A `lociai.fyi/share/<code>` link opened in the app. Properties: content_type.
  case sharedContentOpened = "shared_content_opened"
  /// A field report was filed (`field` as the proto enum name, `status`,
  /// `poiId`, `answers`), as web's ClaimForm sends it. Metric: contributions per active user.
  case placeClaimSubmitted = "place_claim_submitted"
  /// A missing place was proposed (`city`), as web's AddPlaceForm sends it.
  case placeSubmitted = "place_submitted"
  /// The first-run questionnaire closed: saved the default travel profile
  /// (`skipped: false`) or was skipped (`skipped: true`), with the `step` it
  /// closed on (budget, pace, getting_around, interests).
  case onboardingCompleted = "onboarding_completed"
  /// A place went into a trip from its detail (`source: "place_detail"`, and
  /// `new_trip` when it started one). Web's AddToTripButton sends nothing yet.
  case tripStopAdded = "trip_stop_added"
  /// A shared trip was saved as the caller's own (`via`: link | friend), as web's useCopyTrip sends it.
  case tripCopied = "trip_copied"
  /// A friendship started (`via`: request | invite | contacts | profile).
  case friendAdded = "friend_added"
  /// A trip invite link was opened (`signed_in`). Joins are counted server-side. Same name as web.
  case tripInviteOpened = "trip_invite_opened"
  /// The caller followed someone (`state`: following | requested, `friends`, `back`). Same name as web.
  case follow
  /// The caller cheered a feed item (`kind`). Same name as web.
  case cheer
  /// The one-time reveal of backfilled achievements showed (`count`). Same name as web.
  case achievementsRevealed = "achievements_revealed"
  /// An action earned points (`kind`: check_in | visit | trip_day, `points`).
  /// Metric: returning, active travellers.
  case pointsAwarded = "points_awarded"
  /// Places were read from a shared link (`source`, `places`, `resolved`). Same name as web.
  case linkImported = "link_imported"
  /// The Discord invite was opened (`surface`: settings). Same name as web (footer | support).
  case discordLinkClicked = "discord_link_clicked"
  /// The Find flights sheet opened. Properties: source, destination_iata?. Same names as web.
  case flightSearchOpened = "flight_search_opened"
  /// A flight search was built. Properties: source, origin_iata?, destination_iata?, has_return, passengers, cabin.
  case flightSearchBuilt = "flight_search_built"
  /// A partner flight link was opened. Properties: source, provider, origin_iata?, destination_iata?.
  case flightLinkClicked = "flight_link_clicked"
  /// A stop's Google Maps page was opened from an itinerary. Properties: source.
  case itineraryGoogleLinkOpened = "itinerary_google_link_opened"
  /// A stop was moved or removed on an itinerary page. Properties: action (move | move_day | remove).
  case itineraryStopEdited = "itinerary_stop_edited"
  /// A place was added on an itinerary page. Properties: method (search | link | named | eat_nearby | suggestion), known_place.
  case itineraryStopAdded = "itinerary_stop_added"
  /// "Eat nearby" was opened for a stop. Properties: result_count, has_coords.
  case eatNearbyOpened = "eat_nearby_opened"
  /// A hotel comparison report was drawn. Properties: surface (chat | overlay | planner),
  /// hotels, identified, has_verdict, has_recommendation, web_search_used, sources, has_trip.
  case hotelReportShown = "hotel_report_shown"
  /// "Add … to trip" was tapped on a report. Properties: surface, via (proposal | picker), option, recommended.
  case hotelReportAddTapped = "hotel_report_add_tapped"
  /// A compared hotel became a trip's stay. Properties: surface, via, identified, has_coordinates.
  case staySetFromReport = "stay_set_from_report"
  /// "Getting around from …" was shown on a trip. Properties: status, stops, routed_stops, day_starts, has_airport.
  case stayTransportViewed = "stay_transport_viewed"
  /// A directions link from the stay was opened. Properties: target (day | airport), provider (apple | google), source, suggested_mode?.
  case stayDirectionsOpened = "stay_directions_opened"
  /// The live day screen was shown for a trip day. Properties: access (owner | read_only),
  /// stops, open, mode, start. Same names as web for all four live day events.
  case liveDayOpened = "live_day_opened"
  /// A stop was ticked, skipped or reopened on the live day. Properties: status, via (row).
  case liveDayStopMarked = "live_day_stop_marked"
  /// The live day's travel mode was changed. Properties: mode.
  case liveDayModeChanged = "live_day_mode_changed"
  /// The live day's start was picked. Properties: kind (my_location | hotel | stop | place | map_point | default).
  case liveDayStartChanged = "live_day_start_changed"
  /// "Food & sights" was turned on or off on the day's map. Properties: on.
  case liveDayPlacesToggled = "live_day_places_toggled"
  /// The day's next leg was handed to Apple Maps. Properties: mode. iOS only;
  /// Google's hand-off is `itinerary_google_link_opened` with surface "live_day".
  case liveDayAppleMapsOpened = "live_day_apple_maps_opened"
  /// An AI edit went into a trip. Properties: added, changed, unresolved (counts only, no text).
  /// The four trip-edit names follow the web 4a plan; web has not shipped them yet.
  case tripEditApplied = "trip_edit_applied"
  /// That edit was undone, from its card or its toast. Properties: as `trip_edit_applied`.
  case tripEditUndone = "trip_edit_undone"
  /// "Search instead" sent the words as a search. Properties: surface (discover | assistant | results | planner).
  case tripEditSearchInstead = "trip_edit_search_instead"
  /// A trip was picked for an edit that named none. Properties: surface.
  case tripPickChosen = "trip_pick_chosen"
  /// A Fix my day chip ran, as web names it. Properties: reason (running_late | raining | closed | cut_one),
  /// role (owner | co_planner).
  case fixDayTapped = "fix_day_tapped"
  /// That run ended, as web names it. Properties: reason, outcome (applied | nothing | sent | cap | conflict |
  /// off | refused | failed, and iOS's own offline), changes (a count). Never a role, a position or any text.
  case fixDayFinished = "fix_day_finished"
}

@MainActor enum Analytics {
  private static var isActive = false

  /// Start analytics. Debug builds stay silent: AppConfig carries a fallback
  /// token, and simulator runs would otherwise land in the launch funnel.
  static func start(config: AppConfig = .shared) {
    guard !isActive, config.environment != .local, !config.postHogProjectToken.isEmpty else { return }
    let options = PostHogConfig(projectToken: config.postHogProjectToken, host: config.postHogHost)
    // UIKit screen names here are hosting controllers, not screens anyone would read.
    options.captureScreenViews = false
    PostHogSDK.shared.setup(options)
    isActive = true
  }

  static func capture(_ event: AnalyticsEvent, _ properties: [String: Any]? = nil) {
    guard isActive else { return }
    PostHogSDK.shared.capture(event.rawValue, properties: properties)
  }

  /// A screen was shown (PostHog `$screen`; web gets `$pageview` for free).
  /// Automatic screen capture is off, so each screen names itself.
  static func screen(_ name: String, _ properties: [String: Any]? = nil) {
    guard isActive else { return }
    PostHogSDK.shared.screen(name, properties: properties)
  }

  /// Attach later events to the server-issued user id, as web does on sign-in.
  static func identify(userId: String?, username: String? = nil) {
    guard isActive, let userId, !userId.isEmpty else { return }
    var properties: [String: Any] = [:]
    if let username, !username.isEmpty { properties["username"] = username }
    PostHogSDK.shared.identify(userId, userProperties: properties)
  }

  /// Forget the current user on sign-out so two people on one phone do not merge.
  static func reset() {
    guard isActive else { return }
    PostHogSDK.shared.reset()
  }
}
