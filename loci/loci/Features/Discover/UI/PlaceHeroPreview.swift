import CoreLocation
import LociConnectProto
import SwiftProtobuf
import SwiftUI

/// `-designPreview placeHero | placeHeroLodz | placeHeroNone`: Discover's top
/// with fixture places, no session and no network but the images. Lisbon is
/// production's answer from 2026-12-16 (Apple Weather, the baked photo, the
/// highlights); Łódź is made up to show estimated weather, no photo and the
/// Outfit title.
struct PlaceHeroPreview: View {
  enum Place { case lisbon, lodz, noPlace }

  let place: Place
  @State private var model: PlaceBriefModel
  @State private var seed = ""

  static let now = ISO8601DateFormatter().date(from: "2026-12-16T16:40:00Z") ?? Date()

  init(place: Place) {
    self.place = place
    let brief: Loci_Localcontext_PlaceBrief? =
      switch place {
      case .lisbon: Self.lisbon
      case .lodz: Self.lodz
      case .noPlace: nil
      }
    let highlights = place == .lisbon ? Self.lisbonHighlights : []
    _model = State(
      initialValue: PlaceBriefModel(
        dependencies: .init(
          isAuthorized: { false },
          locate: { nil },
          requestLocation: { nil },
          profile: { brief.map { (city: $0.city.name, country: $0.city.countryCode) } },
          brief: { _ in brief.map { .ok($0) } ?? .failed },
          highlights: { _ in .ok(highlights) },
          cache: LocalCache(root: FileManager.default.temporaryDirectory.appending(path: "place-hero-preview-\(UUID().uuidString)"))
        )
      )
    )
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          if model.showsHero, let brief = model.brief {
            PlaceHeroSection(model: model, brief: brief, now: Self.now)
              .padding(.horizontal, -LociTheme.defaultPadding).padding(.top, -LociTheme.defaultPadding)
            Text(seed.isEmpty ? "The search box sits here on Discover." : seed)
              .font(.lociBody(15)).foregroundStyle(Color.lociMutedInk).frame(maxWidth: .infinity, alignment: .leading)
              .padding(14).overlay(RoundedRectangle(cornerRadius: LociTheme.cornerRadius).stroke(Color.lociBorder, style: .init(dash: [4])))
            ForecastRow(model: model, brief: brief, now: Self.now) { seed = $0 }
            PlaceHighlightsSection(city: brief.city.name, highlights: model.highlights, from: nil)
            LocalFoodsSection(
              city: brief.city.name,
              fetch: { _, _ in throw APIError.notFound(nil) },
              initial: place == .lodz ? .dishes(Self.lodzDishes) : .notCached
            )
          } else if model.needsPlace {
            PlaceLocateBand(busy: false) {}
          }
        }
        .padding(LociTheme.defaultPadding)
      }
      .background { Color.lociPaper.ignoresSafeArea() }
      .navigationTitle("Discover")
      .navigationBarTitleDisplayMode(model.showsHero ? .inline : .automatic)
      .appRouteDestinations()
      .task { await model.load(today: nil, continueTrip: nil) }
    }
  }

  // MARK: - Fixtures

  private static func day(_ date: String, _ high: Double, _ low: Double, _ condition: String, _ rain: Double = 0) -> Loci_Localcontext_ForecastDay {
    var day = Loci_Localcontext_ForecastDay()
    day.date = Google_Protobuf_Timestamp(date: ISO8601DateFormatter().date(from: date) ?? now)
    day.highC = high
    day.lowC = low
    day.condition = condition
    day.conditionCode = condition
    day.precipProb = rain
    return day
  }

  static var lisbon: Loci_Localcontext_PlaceBrief {
    var b = Loci_Localcontext_PlaceBrief()
    b.city.id = "06827b1a-3db2-4275-a50d-ea39d0376c01"
    b.city.name = "Lisbon"
    b.city.countryCode = "PT"
    b.city.latitude = 38.72
    b.city.longitude = -9.14
    b.city.timeZone = "Europe/Lisbon"
    b.place.countryName = "Portugal"
    b.current.tempC = 13.75
    b.current.condition = "Drizzle"
    b.current.asOf = Google_Protobuf_Timestamp(date: Date())
    b.daily = [
      day("2026-12-16T00:00:00Z", 14.99, 10.17, "Rain", 0.97), day("2026-12-17T00:00:00Z", 14.18, 9.24, "Drizzle", 0.67),
      day("2026-12-18T00:00:00Z", 16.65, 13.59, "Rain", 0.84), day("2026-12-19T00:00:00Z", 16.14, 11.48, "Drizzle", 0.83),
      day("2026-12-20T00:00:00Z", 14.3, 11.29, "Drizzle", 0.52), day("2026-12-21T00:00:00Z", 14.88, 10.8, "Drizzle", 0.37),
      day("2026-12-22T00:00:00Z", 17.61, 13.25, "Drizzle", 0.49), day("2026-12-23T00:00:00Z", 15.95, 11.92, "Clouds"),
      day("2026-12-24T00:00:00Z", 13, 9.36, "Clear"), day("2026-12-25T00:00:00Z", 12.91, 7.87, "Clear"),
    ]
    b.attribution.serviceName = "Apple Weather"
    b.attribution.logoDarkURL = "https://weatherkit.apple.com/assets/branding/en/Apple_Weather_wht_en_2X_090122.png"
    b.attribution.legalURL = "https://developer.apple.com/weatherkit/data-source-attribution/"
    b.photo.blurredURL =
      "https://media.lociai.fyi/loci-media/public/city-hero/66d30a5d452aa9a699c5be1ed6bd8005d73e73081a31f4fa41b9debed3b310f8.jpg"
    b.photo.dominantColor = "#908277"
    b.photo.author = "Lacobrigo"
    b.photo.licence = "CC BY-SA 4.0"
    b.photo.sourceURL = "https://commons.wikimedia.org/wiki/File:Lisboa837.png"
    b.photo.modified = true
    return b
  }

  static var lodz: Loci_Localcontext_PlaceBrief {
    var b = Loci_Localcontext_PlaceBrief()
    b.city.id = "5b0c4a8e-1f2d-4c3b-9a8e-7d6c5b4a3f21"
    b.city.name = "Łódź"
    b.city.countryCode = "PL"
    b.city.latitude = 51.76
    b.city.longitude = 19.46
    b.city.timeZone = "Europe/Warsaw"
    b.place.region = "Łódź Voivodeship"
    b.place.countryName = "Poland"
    b.daily = [
      day("2026-12-15T23:00:00Z", 2, -3, "Clouds"), day("2026-12-16T23:00:00Z", 1, -4, "Snow", 0.4),
      day("2026-12-17T23:00:00Z", 3, -2, "Clouds", 0.1), day("2026-12-18T23:00:00Z", 4, 0, "Rain", 0.6),
      day("2026-12-19T23:00:00Z", 2, -5, "Clear"),
    ]
    b.attribution.serviceName = "OpenWeather"
    b.attribution.legalURL = "https://openweathermap.org/"
    b.weatherIsEstimated = true
    return b
  }

  private static func sight(_ name: String, _ category: String, _ path: String, _ author: String, _ licence: String) -> Loci_Localcontext_PlaceHighlight {
    var h = Loci_Localcontext_PlaceHighlight()
    h.poiID = name
    h.name = name
    h.category = category
    h.imageURL = "https://upload.wikimedia.org/wikipedia/commons/\(path)"
    h.imageAuthor = author
    h.imageLicence = licence
    return h
  }

  static let lisbonHighlights = [
    sight("Alfama District", "Historical Site", "b/b6/Alfama-CCBY.jpg", "Miguel Vieira [2]", "CC BY 2.0"),
    sight("Belém Tower (Torre de Belém)", "Historical Site", "6/65/Torre_Bel%C3%A9m_April_2009-4a.jpg", "Alvesgaspar", "CC BY-SA 3.0"),
    sight("Café A Brasileira", "Cafe", "d/d3/A_BRASILEIRA_DO_CHIADO.jpg", "VDT2021", "CC BY-SA 4.0"),
    sight("Cervejaria Ramiro", "Restaurant", "8/80/Cervejaria_Ramiro_%2842981230401%29.jpg", "Kent Wang", "CC BY-SA 2.0"),
    sight("LX Factory", "Neighbourhood", "5/54/LX_Factory_%2822379332901%29.jpg", "Bex Walton", "CC BY 2.0"),
  ]

  static var lodzDishes: [Loci_Gastronomy_Dish] {
    [
      ("Żurek", "Sour rye soup with sausage and egg, often served in a bread bowl.", true),
      ("Pierogi", "Dumplings filled with potato and cheese, meat or cabbage.", false),
      ("Zalewajka", "Łódź's own sour soup with potatoes, from the textile workers' kitchens.", true),
    ]
    .map { name, text, signature in
      var dish = Loci_Gastronomy_Dish()
      dish.name = name
      dish.description_p = text
      dish.isSignature = signature
      return dish
    }
  }
}
