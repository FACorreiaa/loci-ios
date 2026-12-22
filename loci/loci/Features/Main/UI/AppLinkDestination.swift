import SwiftUI

/// The page an `AppLink` opens, pushed by the tab that owns it
/// (`AppRouter.tab(for:)`). Trips, Recents, Lists, packs and Contribute are real; the rest are placeholders until
/// their phase of the parity plan lands (`docs/ios/14-you-hub-and-app-links.md`).
struct AppLinkDestination: View {
  let link: AppLink

  var body: some View {
    switch link {
    case let .trip(id, swapStopID, showsOverview, fix):
      TripScreen(
        tripID: id,
        opensOn: showsOverview ? .overview : nil,
        swapStopID: swapStopID,
        fix: FixPreselect(link: fix, swapStopID: swapStopID)
      )
        // A second link to the trip already open is a new page.
        .id(link)
    case let .tripDay(id, dayID): TripScreen(tripID: id, dayID: dayID).id(link)
    case .list(let id): ListDetailView(listID: id)
    case .pack(let slug): PackDetailView(slug: slug)
    case .recents: YouDestination.recents.screen
    case .contribute: YouDestination.contribute.screen
    case .sharedTrip(let code): SharedTripView(source: .code(code))
    case .invite(let code): InviteView(code: code)
    case .tripInvite(let code): TripInviteView(code: code)
    case .user(let username): UserProfileView(username: username)
    case .friends: YouDestination.friends.screen
    case .followRequests: FriendsView(tab: .requests)
    case .friendTrip(let id): SharedTripView(source: .tripID(id))
    case .leaderboard: YouDestination.leaderboard.screen
    case .progress: YouDestination.progress.screen
    case .achievements: YouDestination.achievements.screen
    case .resetPassword(let token): ResetPasswordView(token: token)
    case .confirmEmail(let token): ConfirmEmailView(token: token)
    case .shared(let code): SharedContentView(code: code)
    case .tripRecap(let id): RecapScreen(source: .trip(id: id))
    case .yearRecap(let year): RecapScreen(source: .year(year))
    case .sharedRecap(let code): RecapScreen(source: .shared(code: code))
    case .nearby: NearbyView()
    // Discover fills its composer instead of pushing a page.
    case .plan: EmptyView()
    }
  }
}

/// A screen that exists in the navigation but not yet in the app.
struct ComingSoonView: View {
  let title: String
  let systemImage: String

  var body: some View {
    ComingSoonPlaceholder(title: title, systemImage: systemImage)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.lociPaper.ignoresSafeArea())
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
  }
}

/// The placeholder on its own, for a screen that shows it inside itself.
struct ComingSoonPlaceholder: View {
  let title: String
  let systemImage: String

  var body: some View {
    ContentUnavailableView(title, systemImage: systemImage, description: Text("Coming in the next update."))
  }
}
