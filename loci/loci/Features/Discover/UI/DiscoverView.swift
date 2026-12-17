import LociConnectProto
import SwiftUI

/// Discover (web: /discover). DiscoverService.GetDiscoverPage for trending
/// cities, featured collections and recent discoveries; a search box that runs
/// ChatService.StreamChat without a profile, as web's Discover does; quick
/// categories that fill the query; entry points to Nearby and Compare.
struct DiscoverView: View {
  /// web: routes/discover.tsx `categories`
  static let quickCategories: [(name: String, symbol: String)] = [
    ("Restaurants", "fork.knife"), ("Hotels", "bed.double"), ("Activities", "target"), ("Attractions", "building.columns"),
    ("Nightlife", "moon.stars"), ("Shopping", "bag"), ("Museums", "paintpalette"), ("Parks", "tree"), ("Beaches", "beach.umbrella"),
    ("Adventure", "mountain.2"), ("Cultural", "theatermasks"), ("Markets", "storefront"),
  ]

  /// Shown until the first search, so a new user sees what a good prompt looks
  /// like. The first is web's landing placeholder, word for word.
  static let examplePrompts = [
    "Three chill days in Lisbon for food and views", "A rainy afternoon in Porto", "A weekend of markets and street food in Mexico City",
  ]

  @State private var path = NavigationPath()
  @State private var page: Loci_Discover_DiscoverPageData?
  @State private var city = ""
  @State private var composerSeed = ""
  @State private var error: String?
  /// The page did not load: no empty-section copy, a way to try again instead.
  @State private var loadFailed = false
  @State private var here = HereBriefModel()
  /// The place hero above everything (web: PlaceHero); off on an old server.
  @State private var place = PlaceBriefModel()
  @State private var linked: AppLink?
  /// A trip covering today puts the day first, ahead of the prompt box.
  @State private var today: TodayFirst?
  /// With no trip today, the next upcoming or latest kept trip takes the slot.
  @State private var continueTrip: ContinueTrip?
  private let router = AppRouter.shared

  var body: some View {
    NavigationStack(path: $path) {
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          placeHero
          if let today {
            TodayFirstSection(today: today)
            HereBriefSection(model: here, weather: hereWeather)
            hero
          } else {
            hero
            if let continueTrip { ContinueTripRow(pick: continueTrip) }
            if page?.recentDiscoveries.isEmpty ?? loadFailed { examplesSection }
            HereBriefSection(model: here, weather: hereWeather)
          }
          placeDetails
          InSeasonBand(seed: $composerSeed)
          quickCategoriesSection
          if let page {
            trendingSection(page.trending)
            featuredSection(page.featured)
            recentSection(page.recentDiscoveries)
          } else if loadFailed {
            VStack(spacing: 8) {
              Text("Trending and featured did not load.").font(.lociBody(15)).foregroundStyle(Color.lociMutedInk)
              Button("Try again") { Task { await load() } }.buttonStyle(.bordered).tint(Color.lociForest)
            }.frame(maxWidth: .infinity)
          } else {
            // The sections' shape while they load, not a spinner in empty space.
            SkeletonCards()
          }
        }.padding(LociTheme.defaultPadding)
      }.background { Color.lociPaper.ignoresSafeArea() }.navigationTitle("Discover")
      // The hero carries the place's name; a large title would push it down.
      .navigationBarTitleDisplayMode(place.showsHero ? .inline : .automatic).appRouteDestinations().refreshable {
        async let brief: Void = here.load()
        async let hero: Void = loadPlace()
        async let trips: Void = loadTrips()
        await load()
        await brief
        await hero
        await trips
        await place.reloadForTrips(today: today, continueTrip: continueTrip)
      }.task {
        // The phone's trips first, so the hero can pick a trip city at once.
        await loadToday()
        async let brief: Void = here.load()
        async let hero: Void = loadPlace()
        async let trips: Void = loadTrips()
        if page == nil { await load() }
        await brief
        await hero
        await trips
        await place.reloadForTrips(today: today, continueTrip: continueTrip)
      }.onChange(of: TripListChanges.shared.count) {
        Task {
          await loadToday()
          await place.reloadForTrips(today: today, continueTrip: continueTrip)
        }
      }.errorAlert($error).navigationDestination(item: $linked) {
        AppLinkDestination(link: $0)
      }.onAppear(perform: openPending).onChange(of: router.pendingLink) { openPending() }
    }
  }

  /// A `/packs/:slug` link pushes the pack over Discover; "Plan a day in …"
  /// from Siri fills the composer on Discover's root.
  private func openPending() {
    guard let link = router.takeLink(for: .discover) else { return }
    if case let .plan(prompt) = link {
      linked = nil
      path = NavigationPath()
      composerSeed = prompt
    } else {
      linked = link
    }
  }

  // MARK: - Sections

  /// With the hero up the weather is said once, there, when both are about
  /// where the traveller stands.
  private var hereWeather: Bool { !(place.showsHero && place.source.isDevice) }

  /// The place, full bleed over the screen margins.
  @ViewBuilder private var placeHero: some View {
    if place.showsHero, let brief = place.brief {
      TimelineView(.everyMinute) { context in
        PlaceHeroSection(model: place, brief: brief, now: context.date)
      }
      .padding(.horizontal, -LociTheme.defaultPadding)
      .padding(.top, -LociTheme.defaultPadding)
    } else if place.needsPlace, !place.isOff {
      PlaceLocateBand(busy: place.isLocating) {
        Task { await place.locate(today: today, continueTrip: continueTrip) }
      }
    }
  }

  /// The days ahead, the sights and the food, under the search box.
  @ViewBuilder private var placeDetails: some View {
    if place.showsHero, let brief = place.brief {
      TimelineView(.everyMinute) { context in
        ForecastRow(model: place, brief: brief, now: context.date) { composerSeed = $0 }
      }
      PlaceHighlightsSection(city: brief.city.name, highlights: place.highlights, from: place.deviceFix)
      if !brief.city.name.isEmpty { LocalFoodsSection(city: brief.city.name) }
    }
  }

  private var hero: some View {
    VStack(alignment: .leading, spacing: 12) {
      // The place hero names the place; without it, the question leads.
      if !place.showsHero {
        Text("Where to next?").font(.lociDisplay(30)).foregroundStyle(Color.lociInk).accessibilityAddTraits(.isHeader)
        if !here.placeName.isEmpty { Text(here.placeName).font(.lociCaption(13)).foregroundStyle(Color.lociForest) }
      }
      TextField("City (optional)", text: $city).font(.lociBody()).textContentType(.addressCity).padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color.lociCard, in: RoundedRectangle(cornerRadius: LociTheme.cornerRadius, style: .continuous)).overlay {
          RoundedRectangle(cornerRadius: LociTheme.cornerRadius, style: .continuous).stroke(Color.lociBorder)
        }
      SearchComposer(
        placeholder: "Restaurants, hotels, a day out…",
        seed: $composerSeed,
        cityName: city.trimmingCharacters(in: .whitespaces).isEmpty ? nil : city.trimmingCharacters(in: .whitespaces),
        useDefaultProfile: false
      ) { path.append($0) }
      HStack(spacing: 12) {
        NavigationLink(value: AppRoute.nearby) {
          Label("Near me", systemImage: "location")
        }
        NavigationLink(value: AppRoute.compare) {
          Label("Weekend: compare two cities", systemImage: "arrow.left.arrow.right")
        }
      }.font(.lociCaption(13)).buttonStyle(.bordered).tint(.lociForest)
      packsEntry
      // The hero's "What … eats" covers local food.
      if !place.showsHero { gastronomyEntry }
      boardsEntry
    }
  }

  /// City Packs (web: /packs): ready-made itineraries (`18-city-packs.md`).
  /// Typical gastronomy (web: /gastronomy), styled like the City Packs card.
  /// Community boards (web: /boards), styled like the City Packs card.
  private var boardsEntry: some View {
    NavigationLink(value: AppRoute.boards) {
      HStack(spacing: 12) {
        Image(systemName: BoardsHomeView.symbol).font(.title3).foregroundStyle(Color.lociForest).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text("Boards").font(.lociHeadline(16)).foregroundStyle(Color.lociInk)
          Text("Trip reports and tips from other travellers").font(.lociCaption()).foregroundStyle(Color.lociMutedInk)
        }
        Spacer()
        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.lociMutedInk).accessibilityHidden(true)
      }.lociCard(padding: 12)
    }.buttonStyle(.plain)
  }

  private var gastronomyEntry: some View {
    NavigationLink(value: AppRoute.gastronomy) {
      HStack(spacing: 12) {
        Image(systemName: GastronomyView.symbol).font(.title3).foregroundStyle(Color.lociForest).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text("Local food").font(.lociHeadline(16)).foregroundStyle(Color.lociInk)
          Text("Typical dishes and where to eat them").font(.lociCaption()).foregroundStyle(Color.lociMutedInk)
        }
        Spacer()
        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.lociMutedInk).accessibilityHidden(true)
      }.lociCard(padding: 12)
    }.buttonStyle(.plain)
  }

  private var packsEntry: some View {
    NavigationLink(value: AppRoute.packs) {
      HStack(spacing: 12) {
        Image(systemName: PacksView.symbol).font(.title3).foregroundStyle(Color.lociForest).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text("City Packs").font(.lociHeadline(16)).foregroundStyle(Color.lociInk)
          Text("Ready-made trips, day by day").font(.lociCaption()).foregroundStyle(Color.lociMutedInk)
        }
        Spacer()
        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.lociMutedInk).accessibilityHidden(true)
      }.lociCard(padding: 12)
    }.buttonStyle(.plain)
  }

  /// A section heading: ink, and a heading to VoiceOver's rotor.
  private func sectionTitle(_ title: LocalizedStringKey) -> some View {
    Text(title).font(.lociHeadline()).foregroundStyle(Color.lociInk).accessibilityAddTraits(.isHeader)
  }

  private var examplesSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      sectionTitle("Try one")
      ForEach(Self.examplePrompts, id: \.self) { prompt in
        Button {
          composerSeed = prompt
        } label: {
          Label(prompt, systemImage: "sparkle").font(.lociBody(15)).foregroundStyle(Color.lociInk).frame(maxWidth: .infinity, alignment: .leading)
            .lociCard(padding: 12)
        }.buttonStyle(.plain).accessibilityHint("Fills the search box")
      }
    }
  }

  private var quickCategoriesSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      sectionTitle("Quick categories")
      ScrollView(.horizontal) {
        HStack(spacing: 8) {
          ForEach(Self.quickCategories, id: \.name) { category in
            Button {
              composerSeed = category.name
            } label: {
              Label(category.name, systemImage: category.symbol).font(.lociCaption(13)).padding(.horizontal, 12).padding(.vertical, 8).background(
                Color.lociSage,
                in: Capsule()
              ).foregroundStyle(Color.lociInk)
                // The capsule keeps its size; the touch area is the 44pt minimum.
                .frame(minHeight: LociTheme.minTapTarget).contentShape(.rect)
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityHint("Fills the search box")
          }
        }
        .padding(.horizontal, LociTheme.defaultPadding)
      }
      .scrollIndicators(.hidden)
      // Edge to edge under the screen margin, as the In season strip runs.
      .padding(.horizontal, -LociTheme.defaultPadding)
    }
  }

  @ViewBuilder private func trendingSection(_ trending: [Loci_Discover_TrendingDiscovery]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      sectionTitle("Trending today")
      if trending.isEmpty {
        Text("No trending discoveries yet today").font(.lociBody(15)).foregroundStyle(Color.lociMutedInk)
      } else {
        ForEach(trending, id: \.cityName) { item in
          Button {
            city = item.cityName
          } label: {
            HStack {
              Text(item.emoji)
              Text(item.cityName).font(.lociBody()).foregroundStyle(Color.lociInk)
              Spacer()
              Text("^[\(item.searchCount) search](inflect: true)").lociCoordStyle(10)
            }.lociCard(padding: 12)
          }
          .buttonStyle(PressScaleButtonStyle())
          .accessibilityHint("Fills the city field")
        }
      }
    }
  }

  @ViewBuilder private func featuredSection(_ featured: [Loci_Discover_FeaturedCollection]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      sectionTitle("Featured collections")
      if featured.isEmpty {
        Text("No featured collections available").font(.lociBody(15)).foregroundStyle(Color.lociMutedInk)
      } else {
        ScrollView(.horizontal) {
          HStack(spacing: 12) {
            ForEach(featured, id: \.category) { item in
              Button {
                composerSeed = item.title
              } label: {
                VStack(alignment: .leading, spacing: 6) {
                  Text(item.emoji).font(.title)
                  Text(item.title).font(.lociHeadline(15)).foregroundStyle(Color.lociInk).multilineTextAlignment(.leading)
                  Text("^[\(item.itemCount) place](inflect: true)").lociCoordStyle(10)
                }.frame(width: 160, alignment: .leading).lociCard(padding: 14)
              }
              .buttonStyle(PressScaleButtonStyle())
              .accessibilityHint("Fills the search box")
            }
          }
          .padding(.horizontal, LociTheme.defaultPadding)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -LociTheme.defaultPadding)
      }
    }
  }

  @ViewBuilder private func recentSection(_ sessions: [Loci_Chat_ChatSession]) -> some View {
    if !sessions.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        sectionTitle("Your recent discoveries")
        ForEach(sessions, id: \.id) { session in
          NavigationLink(value: AssistantView.link(for: session)) {
            SessionRow(session: session).frame(maxWidth: .infinity, alignment: .leading).lociCard(padding: 12)
          }
        }
      }
    }
  }

  /// From the cached trips list, so a trip day still leads with no signal.
  /// A trip mutation wrote "all" before it bumped the signal that runs this.
  private func loadToday() async { show(await HomeTripBand.cached()) }

  /// The cached band at once, then the server's "all" (Home keeps it fresh).
  private func loadTrips() async { await HomeTripBand.load { show($0) } }

  private func loadPlace() async { await place.load(today: today, continueTrip: continueTrip) }

  private func show(_ band: HomeTripBand) {
    today = band.today
    continueTrip = band.continueTrip
  }

  private func load() async {
    do {
      page = try await rpc("Could not load Discover.") {
        await Loci_Discover_DiscoverServiceClient(client: ConnectTransport.shared.protocolClient).getDiscoverPage(request: .init(), headers: [:])
      }.data
      loadFailed = false
    } catch {
      // A refresh that fails keeps the page already shown.
      loadFailed = page == nil
      // A first load that fails says so in the page, with "Try again"; the alert is for a refresh.
      if page != nil { self.error = error.userMessage }
    }
  }
}
