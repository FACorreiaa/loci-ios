//
//  lociApp.swift
//  loci
//
//  Created by Fernando Correia Chill on 18/09/2026.
//

import GoogleSignIn
#if canImport(FacebookLogin)
  import FacebookLogin
#endif
import SwiftUI

@main struct lociApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
  @State private var isAuthenticated: Bool = false
  @State private var authLink: AuthLinkItem?
  @State private var isCheckingAuth: Bool = true
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    WindowGroup {
      Group {
        if let preview = DesignPreview.requested {
          preview.body
        } else if isCheckingAuth {
          ZStack {
            Color.lociPaper.ignoresSafeArea()
            ProgressView()
          }
        } else if isAuthenticated {
          MainTabView(onSignOut: { withAnimation { isAuthenticated = false } })
        } else {
          LoginScreen(onAuthenticated: { withAnimation { isAuthenticated = true } })
            // The email links (reset password, confirm email) open without a session.
            .onChange(of: AppRouter.shared.pendingLink, initial: true) { _, link in
              if let link, link.isAuthEdge { authLink = AppRouter.shared.takeLink(for: .profile).map(AuthLinkItem.init) }
            }
            .sheet(item: $authLink) { item in
              switch item.link {
              case .resetPassword(let token): ResetPasswordView(token: token) { authLink = nil }
              case .confirmEmail(let token): ConfirmEmailView(token: token) { authLink = nil }
              default: EmptyView()
              }
            }
        }
      }.task {
        let restored = await AuthSessionManager.shared.restoreSessionIfNeeded()
        if restored { didRestoreSession() }
        withAnimation {
          isAuthenticated = restored
          isCheckingAuth = false
        }
      }.onReceive(NotificationCenter.default.publisher(for: .authSessionDidAuthenticate)) { note in
        withAnimation {
          isAuthenticated = true
          isCheckingAuth = false
        }
        identifyCurrentUser()
        // The APNs token often arrives before the first sign-in; register it now.
        Task { await PushRegistration.shared.registerIfNeeded() }
        Task { await EntitlementsStore.shared.refresh(userID: AuthSessionManager.shared.currentUserID) }
        // A brand-new account gets the four-question profile wizard, once.
        let isNewUser = note.userInfo?[AuthSessionUserInfo.isNewUser] as? Bool ?? false
        let userID = AuthSessionManager.shared.currentUserID
        Task { await TripSetupOffer.shared.offerIfNeeded(isNewUser: isNewUser, userID: userID) }
      }.onReceive(NotificationCenter.default.publisher(for: .authSessionDidInvalidate)) { _ in
        forgetAccountState()
        withAnimation {
          isAuthenticated = false
          isCheckingAuth = false
        }
        // Whatever ended the session (logout, a dead refresh token, account
        // deletion): this phone keeps no one's trips, and walks for no one. The walk
        // first: a Done after the next sign-in would be that account's.
        Task {
          await StopWalk.shared.end()
          await TripDayActivityController.shared.end()
          await LocalCache.shared.clear()
        }
      }.onOpenURL { url in
        // The Google SDK's redirect (the reversed client ID scheme) is its own;
        // everything else is a Loci deep link.
        if GIDSignIn.sharedInstance.handle(url) { return }
        #if canImport(FacebookLogin)
          // Facebook Login's return to the app (fb<app id>://).
          if url.scheme == "fb\(Bundle.main.object(forInfoDictionaryKey: "FacebookAppID") as? String ?? "")",
            ApplicationDelegate.shared.application(UIApplication.shared, open: url, sourceApplication: nil, annotation: nil)
          {
            return
          }
        #endif
        AppRouter.shared.open(url)
      }
        // A https://lociai.fyi result link tapped anywhere on the phone (Universal Links).
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
          if let url = activity.webpageURL { AppRouter.shared.open(url) }
        }
        .onChange(of: scenePhase) { _, phase in
          switch phase {
          case .background: SearchSessionController.shared.sceneDidEnterBackground()
          case .active:
            SearchSessionController.shared.sceneDidBecomeActive()
            WalkResume.onActive()
            refreshEntitlements()
            Task {
              await TripDayActivityController.shared.refreshOrAdopt()
              await TripPrefetch.refreshTodayIfStale()
            }
          default: break
          }
        }
    }
  }

  private func didRestoreSession() {
    identifyCurrentUser()
    refreshEntitlements()
  }

  /// Its own Task, so a slow network never holds up the work beside it.
  private func refreshEntitlements() {
    Task { await EntitlementsStore.shared.refreshIfStale(userID: AuthSessionManager.shared.currentUserID) }
  }

  /// The in-memory state of the account whose session just ended.
  private func forgetAccountState() {
    Analytics.reset()
    EntitlementsStore.shared.reset()
    AskLociController.shared.reset()
    TripTrackingStore.shared.reset()
    // A leftover "Trip deleted / Undo" belongs to the account that just left.
    ActionToastCenter.shared.dismiss()
  }

  private func identifyCurrentUser() {
    let session = AuthSessionManager.shared
    Analytics.identify(userId: session.currentUserID, username: session.currentUsername)
  }
}

/// An auth-edge link being shown over the login screen.
private struct AuthLinkItem: Identifiable {
  let link: AppLink
  var id: String { "\(link)" }
}
