import Accessibility
import CoreLocation
import LociConnectProto
import MapKit
import SwiftUI

/// One day of a trip as a map you can reorder, walk and tick off: the route
/// on real streets behind a sheet of its stops.
///
/// The sheet is part of the screen, not a system sheet, so going back, the
/// tabs and Ask Loci all keep working with it up.
struct LiveDayView: View {
  /// How the screen opens. Design previews use it to show a state that
  /// otherwise takes a tap or a drag to reach.
  struct Initial {
    var detent = LiveSheetDetent.mid
    var showsStartPicker = false
    var selectedID: String?
    /// No street names or places on the map. Each is something a UI test
    /// has to read past, and there are hundreds.
    var bareMap = false
    /// A point held on the map, waiting for its name.
    var heldPoint: HeldPoint?
    /// Best order asked for as soon as the day is up. Design previews only.
    var asksBestOrder = false
    /// The search's other places already on the map. Design previews only.
    var showsPlaces = false
    /// A fix chosen by a link, for the chips.
    var fix: FixPreselect?
  }

  /// A point held on the map, to add to the day once it has a name.
  struct HeldPoint: Identifiable, Equatable {
    let id = UUID()
    let latitude: Double
    let longitude: Double
  }

  let store: LiveDayStore
  /// Takes the traveller to the trip's Overview. Nil hides the offer.
  var onOverview: (() -> Void)?
  /// A fix chosen by a link, for the chips.
  var fixPreselect: FixPreselect?
  /// The chips took that link.
  var onFixFollowed: (() -> Void)?

  @State private var location: LiveDayLocation
  @State private var detent: LiveSheetDetent
  @State private var selectedID: String?
  @State private var camera = MapCameraPosition.automatic
  @State private var sheet: Sheet?
  @State private var isPickingStart = false
  @State private var panelHeight: CGFloat = 0
  /// The part of the map the bar, the day switcher and the sheet leave free.
  @State private var mapWindow: LiveMapWindow?
  @State private var walkingDay: WalkDay?
  @State private var heldPoint: HeldPoint?
  @State private var heldName = ""
  /// The height "Food & sights" takes at this text size.
  @ScaledMetric(relativeTo: .caption) private var placesToggleHeight: CGFloat = 36
  private let asksBestOrder: Bool
  private let showsPlaces: Bool
  private let bareMap: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.openURL) private var openURL

  enum Sheet: String, Identifiable {
    case startPicker, startSearch, addStop

    var id: String { rawValue }
  }

  init(
    store: LiveDayStore,
    location: LiveDayLocationClient = .live,
    initial: Initial = Initial(),
    onFixFollowed: (() -> Void)? = nil,
    onOverview: (() -> Void)? = nil
  ) {
    self.store = store
    self.onFixFollowed = onFixFollowed
    self.onOverview = onOverview
    bareMap = initial.bareMap
    _location = State(initialValue: LiveDayLocation(client: location))
    _detent = State(initialValue: initial.detent)
    _selectedID = State(initialValue: initial.selectedID)
    _sheet = State(initialValue: initial.showsStartPicker ? .startPicker : nil)
    _heldPoint = State(initialValue: initial.heldPoint)
    asksBestOrder = initial.asksBestOrder
    showsPlaces = initial.showsPlaces
    fixPreselect = initial.fix
  }

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .bottom) {
        LiveDayMap(
          store: store,
          selectedID: $selectedID,
          camera: $camera,
          isPickingStart: isPickingStart,
          isBare: bareMap,
          onPick: { coordinate in
            choose(.mapPoint(latitude: coordinate.latitude, longitude: coordinate.longitude))
            isPickingStart = false
            detent = .mid
          },
          onHold: store.canReorder ? { hold($0) } : nil
        )
        .ignoresSafeArea()
        LiveStopSheet(
          store: store,
          location: location,
          selectedID: $selectedID,
          detent: $detent,
          container: max(proxy.size.height, 0),
          onRestingHeight: { panelHeight = $0 },
          actions: sheetActions,
          fixPreselect: fixPreselect,
          onFixFollowed: onFixFollowed
        )
      }
      .overlay(alignment: .top) { topBar(room: proxy.size.height - panelHeight) }
      .onChange(of: window(in: proxy), initial: true) { _, new in
        let isFirst = mapWindow == nil
        mapWindow = new
        // The first frame waits until the sheet has said how tall it is.
        if isFirst || !camera.positionedByUser { frame(animated: !isFirst) }
      }
    }
    .background(Color.lociPaper.ignoresSafeArea())
    .navigationTitle(store.trip.title.isEmpty ? (store.model?.cityName ?? "") : store.trip.title)
    .navigationBarTitleDisplayMode(.inline)
    .navigationDestination(item: $walkingDay) { WalkDayView(day: $0, ticks: ticks(for: $0)) }
    .task { resumeWalk() }
    .sheet(item: $sheet) { sheetContent($0) }
    .alert("Add this point to the day?", isPresented: isNamingPoint, presenting: heldPoint) { point in
      TextField("Name", text: $heldName)
        .accessibilityIdentifier("live-point-name")
      Button("Add") {
        store.addPoint(name: heldName, latitude: point.latitude, longitude: point.longitude)
        LiveDayAnalytics.edited("add_point", method: "long_press")
      }
      .accessibilityIdentifier("live-point-add")
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("It goes at the end of the day, on this spot. Give it a name you'll recognise.")
    }
    .task {
      if showsPlaces, !store.places.isOn { await store.togglePlaces() }
      guard asksBestOrder else { return }
      // Once the route has a start to measure from.
      try? await Task.sleep(for: .seconds(1))
      await store.suggestOrder()
    }
    .askLociContext(AskLociScreen(screen: "trip_day", city: store.model?.cityName, trips: [store.trip.id]))
    .modifier(lifecycle)
    .modifier(LiveDayFeedback(store: store, selectedID: selectedID, detent: detent))
  }

  /// Starting, leaving and following the day as it changes.
  private var lifecycle: some ViewModifier {
    LiveDayLifecycle(
      store: store,
      location: location,
      selectedID: $selectedID,
      isUserPositioned: camera.positionedByUser,
      onFrame: { frame(animated: $0) },
      onShow: { show($0) }
    )
  }

  // MARK: Top of the map

  /// `room` is the height the sheet leaves above it.
  @ViewBuilder
  private func topBar(room: CGFloat) -> some View {
    if isPickingStart {
      HStack(spacing: 12) {
        Label("Tap the map where the route starts", systemImage: "mappin.and.ellipse")
          .font(.lociCaption(13).weight(.semibold)).foregroundStyle(Color.lociInk)
        Spacer(minLength: 0)
        Button("Cancel") { isPickingStart = false }.font(.lociCaption(13).weight(.semibold)).tint(Color.lociInk)
      }
      .padding(.horizontal, 14).padding(.vertical, 10)
      .background(Color.lociPaper, in: Capsule())
      .overlay { Capsule().strokeBorder(Color.lociBorder) }
      .padding(.horizontal, LociTheme.defaultPadding).padding(.top, 8)
    } else {
      VStack(alignment: .trailing, spacing: 8) {
        HStack(alignment: .top, spacing: 8) {
          LiveDaySwitcher(days: store.trip.days, tripCity: store.trip.cityName, selectedID: store.dayID) { store.select(dayID: $0) }
          Spacer(minLength: 0)
          Button {
            frame()
          } label: {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
              .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.lociInk)
              .frame(width: 40, height: 40)
              .background(Color.lociPaper, in: Circle())
              .overlay { Circle().strokeBorder(Color.lociBorder) }
          }
          .accessibilityLabel("Show the whole route")
          .accessibilityIdentifier("live-fit-route")
        }
        // On a line of its own: it grows with the text and leaves the days their room.
        // A sheet that comes up to it takes its place, so it never covers the modes.
        if store.offersPlaces, room >= 64 + placesToggleHeight {
          LivePlacesToggle(isOn: store.places.isOn, isLoading: store.places.isLoading) { togglePlaces() }
        }
      }
      .padding(.horizontal, LociTheme.defaultPadding).padding(.top, 8)
    }
  }

  // MARK: The search's other places

  private func togglePlaces() {
    if store.place(pin: selectedID) != nil { selectedID = nil }
    Task {
      LiveDayAnalytics.placesToggled(!store.places.isOn)
      await store.togglePlaces()
      // What went wrong is said in the list, which the small sheet hides.
      if store.notice != nil, detent == .low { detent = .mid }
    }
  }

  private func add(_ place: DayPlace) {
    guard let said = store.add(place) else { return }
    selectedID = nil
    LiveDayAnalytics.added(knownPlace: SavedPlace.isStoredID(place.place.id), method: "map_place")
    AccessibilityNotification.Announcement(said).post()
  }

  private func start(at place: DayPlace) {
    selectedID = nil
    LiveDayAnalytics.startChanged(store.startAt(place))
    AccessibilityNotification.Announcement(String(localized: "The day now starts at \(place.name).")).post()
  }

  // MARK: A held point

  private func hold(_ coordinate: CLLocationCoordinate2D) {
    guard store.canReorder, heldPoint == nil else { return }
    heldName = ""
    heldPoint = HeldPoint(latitude: coordinate.latitude, longitude: coordinate.longitude)
  }

  private var isNamingPoint: Binding<Bool> {
    Binding(get: { heldPoint != nil }, set: { if !$0 { heldPoint = nil } })
  }

  // MARK: Sheets

  @ViewBuilder
  private func sheetContent(_ sheet: Sheet) -> some View {
    switch sheet {
    case .startPicker:
      OriginPicker(
        store: store,
        access: location.access,
        onChoose: { choose($0) },
        onSearch: { self.sheet = .startSearch },
        onPickOnMap: {
          self.sheet = nil
          detent = .low
          isPickingStart = true
        }
      )
      .adaptiveDetents([.medium, .large])
    case .startSearch:
      PlacePicker(cityName: store.model?.cityName ?? "") { place in
        guard GoogleMapsRoute.hasCoordinate(place) else { return }
        choose(.place(name: place.name, latitude: place.latitude, longitude: place.longitude))
      }
    case .addStop:
      PlacePicker(cityName: store.model?.cityName ?? "") { place in
        store.add(TripEdits.stop(from: place))
        LiveDayAnalytics.added(knownPlace: SavedPlace.isStoredID(place.id))
      } onAddUnknown: { name in
        var stop = Loci_Trip_TripStop()
        stop.name = name
        store.add(stop)
        LiveDayAnalytics.added(knownPlace: false)
      }
    }
  }

  private var sheetActions: LiveStopSheetActions {
    var actions = LiveStopSheetActions()
    actions.changeStart = { sheet = .startPicker }
    actions.allowLocation = {
      Task {
        await location.ask()
        if location.access == .granted { choose(.myLocation) }
      }
    }
    actions.addStop = { sheet = .addStop }
    actions.openOverview = onOverview
    actions.selectDay = { store.select(dayID: $0) }
    actions.addPlace = { add($0) }
    actions.startAtPlace = { start(at: $0) }
    if let day = store.trip.days.first(where: { $0.id == store.dayID }) {
      actions.walk = { walkingDay = WalkDay.from(trip: store.trip, day: day) }
    }
    actions.openAppleMaps = {
      guard let route = store.appleRoute() else { return }
      MapsHandoff.open(route)
      LiveDayAnalytics.openedAppleMaps(store.mode)
    }
    actions.openGoogleMaps = {
      guard let link = store.googleLink(surface: .mobileBrowser) else { return }
      openURL(link.url)
      LiveDayAnalytics.openedGoogle(store.mode)
    }
    return actions
  }

  // MARK: Walking

  /// The trip's ticks for a walk on one of its days, when the traveller may
  /// tick: the walk then starts at the next open stop and only offers "Done?".
  private func ticks(for day: WalkDay) -> WalkTicks? {
    let account = AuthSessionManager.shared.currentUserID ?? ""
    guard store.canEdit, !account.isEmpty, day.tripID == store.trip.id, let dayID = day.tripDayID else { return nil }
    return WalkTicks(store: store, dayID: dayID, accountID: account)
  }

  /// A walk on this trip the app lost when it was killed starts again, on its day.
  private func resumeWalk() {
    guard walkingDay == nil, store.canEdit, let dayID = WalkResume.day(toResumeIn: store.trip.id),
      let day = store.trip.days.first(where: { $0.id == dayID })
    else { return }
    if store.dayID != dayID { store.select(dayID: dayID) }
    walkingDay = WalkDay.from(trip: store.trip, day: day)
  }

  // MARK: Doing

  private func choose(_ choice: OriginChoice?) {
    store.setOrigin(choice)
    LiveDayAnalytics.startChanged(choice)
    // Asking for "my location" is the tap that may raise the system prompt.
    if choice == .myLocation, location.access == .undetermined { Task { await location.ask() } }
  }

  /// The route is framed in what the sheet leaves free; a full-height sheet
  /// counts as a half one, so there is still a frame to come back to.
  private func window(in proxy: GeometryProxy) -> LiveMapWindow? {
    guard panelHeight > 0 else { return nil }
    let insets = proxy.safeAreaInsets
    return LiveMapWindow(
      size: CGSize(width: proxy.size.width, height: proxy.size.height + insets.top + insets.bottom),
      top: insets.top + 60,
      bottom: min(panelHeight, proxy.size.height * 0.74) + insets.bottom + 12
    )
  }

  private func frame(animated: Bool = true) {
    guard let mapWindow, let rect = LiveDayMap.frame(for: store, in: mapWindow) else { return }
    withAnimation(animated ? (reduceMotion ? LociTheme.reducedFade : LociTheme.resultArrive) : nil) { camera = .rect(rect) }
  }

  /// A row or a pin was picked: bring its pin into view, and its row.
  private func show(_ id: String?) {
    guard let id, let stop = store.stops.first(where: { $0.id == id }) else { return }
    if detent == .low { detent = .mid }
    // A few streets around it, in the part of the map the sheet leaves free.
    guard let coordinate = stop.coordinate, let mapWindow, let around = LiveDayMap.frame(around: [coordinate]) else { return }
    withAnimation(reduceMotion ? LociTheme.reducedFade : LociTheme.selectionSettle) {
      camera = .rect(mapWindow.rect(showing: around))
    }
  }
}

/// The trip's days over the map: the one shown by name, the rest by number.
struct LiveDaySwitcher: View {
  let days: [Loci_Trip_TripDay]
  let tripCity: String
  let selectedID: String
  let onSelect: (String) -> Void

  var body: some View {
    // Hugs its days while they fit; a long trip scrolls.
    ViewThatFits(in: .horizontal) {
      chips
      ScrollView(.horizontal) { chips }.scrollIndicators(.hidden)
    }
    .background(Color.lociPaper, in: Capsule())
    .overlay { Capsule().strokeBorder(Color.lociBorder) }
    .clipShape(Capsule())
    // Over the map: it grows with the text, up to a point.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Days of the trip")
  }

  private var chips: some View {
    HStack(spacing: 4) {
      ForEach(days.sorted { $0.dayNumber < $1.dayNumber }, id: \.id) { day in
        let isSelected = day.id == selectedID
        Button {
          onSelect(day.id)
        } label: {
          Text(verbatim: isSelected ? title(day) : "\(day.dayNumber)")
            .font(.lociCaption(13).weight(.semibold)).monospacedDigit().lineLimit(1)
            .foregroundStyle(isSelected ? Color.lociPaper : (day.stops.isEmpty ? Color.lociMutedInk : Color.lociInk))
            .padding(.horizontal, isSelected ? 14 : 0)
            .frame(minWidth: 34, minHeight: 34)
            .background { if isSelected { Capsule().fill(Color.lociInk) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: spoken(day)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("live-day-\(day.id)")
      }
    }
    .padding(3)
  }

  private func title(_ day: Loci_Trip_TripDay) -> String {
    let name = String(localized: "Day \(day.dayNumber)")
    return day.cityName.isEmpty || day.cityName == tripCity ? name : "\(name) · \(day.cityName)"
  }

  private func spoken(_ day: Loci_Trip_TripDay) -> String {
    let stops = String(AttributedString(localized: "^[\(day.stops.count) stop](inflect: true)").characters)
    return "\(title(day)), \(stops)"
  }
}

/// The day's comings and goings: draw the first route, follow the phone
/// while the screen shows, save what is waiting when it goes.
private struct LiveDayLifecycle: ViewModifier {
  let store: LiveDayStore
  let location: LiveDayLocation
  @Binding var selectedID: String?
  let isUserPositioned: Bool
  let onFrame: (_ animated: Bool) -> Void
  let onShow: (String?) -> Void

  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    content
      .task {
        await store.start()
        LiveDayAnalytics.opened(store)
      }
      // Runs while the screen shows and ends with it: no fixes once it is gone.
      .task(id: location.access) { await location.follow(into: store) }
      .onDisappear { Task { await store.leave() } }
      .onChange(of: scenePhase) { _, phase in
        switch phase {
        case .background: Task { await store.leave() }
        case .active: Task { await store.resume() }
        default: break
        }
      }
      .onChange(of: store.dayID) {
        selectedID = nil
        onFrame(true)
        LiveDayAnalytics.opened(store)
      }
      .onChange(of: store.origin?.choice) {
        // The start moved (a first fix, a new choice). Follow it unless the
        // traveller has taken hold of the map.
        if !isUserPositioned { onFrame(true) }
      }
      .onChange(of: selectedID) { _, id in onShow(id) }
  }
}

/// What a tick, a drop and a save that did not stick feel and sound like.
private struct LiveDayFeedback: ViewModifier {
  let store: LiveDayStore
  let selectedID: String?
  let detent: LiveSheetDetent

  func body(content: Content) -> some View {
    let order = store.stops.map(\.id)
    let done = store.stops.filter { $0.status == .done }.count
    content
      .onChange(of: store.lastMark) { _, answer in celebrate(answer) }
      .onChange(of: store.notice) { _, notice in
        if let notice { AccessibilityNotification.Announcement(notice).post() }
      }
      .sensoryFeedback(.selection, trigger: selectedID)
      .sensoryFeedback(.selection, trigger: detent)
      .sensoryFeedback(.impact(weight: .light), trigger: order)
      .sensoryFeedback(.success, trigger: done) { old, new in new > old }
  }

  /// Points and badges for a tick, shown the way the rest of the app shows them.
  private func celebrate(_ answer: Loci_Gamification_MarkStopResponse?) {
    guard let answer else { return }
    if answer.pointsAwarded > 0 {
      PointsFeedback.shared.show(points: Int(answer.pointsAwarded), label: String(localized: "Stop done"))
    }
    PointsFeedback.shared.unlocked(answer.unlocked)
  }
}
