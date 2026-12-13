import XCTest

/// The live day by hand: the gestures a screenshot cannot show. Runs on the
/// design preview (three days in Barcelona, a trip service in memory) with
/// routes worked out on the phone, so it needs no network.
///
/// Day 1 opens as: A Sagrada Família, B Casa Milà (done, folded), C La
/// Boqueria, D Park Güell, E Vermouth with Marta (no position).
final class LiveDayUITests: XCTestCase {
  private let sagrada = "bcn-1-0"
  private let boqueria = "bcn-1-2"
  private let parkGuell = "bcn-1-3"

  override func setUpWithError() throws { continueAfterFailure = false }

  // MARK: Launching and finding

  @MainActor private func launch(_ variant: String = "standard", screen: String = "liveDay", textSize: String? = nil) throws -> XCUIApplication {
    let app = XCUIApplication()
    // `-designPreview` screens exist only in Debug builds.
    app.launchArguments = ["-designPreview", screen, "-liveDayVariant", variant, "-liveDayFakeRoutes", "-liveDayBareMap"]
    if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
    app.launch()
    guard element("live-sheet-grabber", in: app).waitForExistence(timeout: 20) else {
      throw XCTSkip("Design previews need a Debug build")
    }
    return app
  }

  @MainActor private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: identifier).firstMatch
  }

  @MainActor private func row(_ id: String, in app: XCUIApplication) -> XCUIElement { element("live-stop-\(id)", in: app) }
  @MainActor private func pin(_ id: String, in app: XCUIApplication) -> XCUIElement { element("live-pin-\(id)", in: app) }

  /// Asks again until it is so. Reading the screen is slow here (the map
  /// holds hundreds of labels), so this polls by hand rather than by predicate.
  @MainActor private func eventually(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
      if condition() { return true }
      RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    }
    return condition()
  }

  /// Waits until `element` reads `value`: saves and animations take a moment.
  @MainActor private func expect(_ element: XCUIElement, value: String, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
    if !eventually({ element.exists && element.value as? String == value }) {
      XCTFail("\(message): reads \(element.exists ? String(describing: element.value) : "nothing")", file: file, line: line)
    }
  }

  @MainActor private func expect(_ element: XCUIElement, label: String, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
    if !eventually({ element.exists && element.label.localizedCaseInsensitiveContains(label) }) {
      XCTFail("\(message): reads \(element.exists ? element.label : "nothing")", file: file, line: line)
    }
  }

  @MainActor private func expectSelected(_ element: XCUIElement, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
    if !eventually({ element.exists && element.isSelected }) { XCTFail(message, file: file, line: line) }
  }

  /// The system's drag handle for a stop's row: the one level with it.
  @MainActor private func handle(for id: String, in app: XCUIApplication) throws -> XCUIElement {
    let level = row(id, in: app).frame.midY
    let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'")).allElementsBoundByIndex
    let nearest = handles.min { abs($0.frame.midY - level) < abs($1.frame.midY - level) }
    return try XCTUnwrap(nearest, "No drag handle on the rows")
  }

  /// Drags `id` by its handle to just above `target`'s row.
  @MainActor private func drag(_ id: String, above target: String, in app: XCUIApplication) throws {
    // Rows settle once the route's times are in: a row measured before that is not where the finger lands.
    expect(element("live-summary", in: app), label: "km", "The route never arrived")
    let from = try handle(for: id, in: app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let destination = row(target, in: app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
    from.press(forDuration: 0.4, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 0.4)
  }

  @MainActor private func dragGrabber(by points: CGFloat, in app: XCUIApplication) {
    let grabber = element("live-sheet-grabber", in: app)
    let start = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: points)), withVelocity: .slow, thenHoldForDuration: 0.2)
  }

  // MARK: Order

  @MainActor func testDraggingAStopUpChangesTheLettersOnRowsAndPins() throws {
    let app = try launch()
    expect(row(sagrada, in: app), value: "A", "Day 1 should open with the Sagrada Família first")
    expect(row(boqueria, in: app), value: "C", "La Boqueria should open third")

    try drag(boqueria, above: sagrada, in: app)

    expect(row(boqueria, in: app), value: "A", "The dragged stop did not become the first")
    expect(row(sagrada, in: app), value: "B", "The stop it passed did not move down")
    expect(pin(boqueria, in: app), value: "A", "The pin kept its old letter")
    expect(pin(sagrada, in: app), value: "B", "The pin kept its old letter")
    XCTAssertLessThan(row(boqueria, in: app).frame.minY, row(sagrada, in: app).frame.minY, "The rows did not change places")
  }

  @MainActor func testOrderSurvivesOverviewAndBack() throws {
    let app = try launch()
    try drag(boqueria, above: sagrada, in: app)
    expect(row(boqueria, in: app), value: "A", "The dragged stop did not become the first")
    // The save is on its way; Overview must wait for it, not lose it.

    app.segmentedControls.buttons["Overview"].tap()
    XCTAssertTrue(app.staticTexts["Three days in Barcelona"].waitForExistence(timeout: 10), "Overview did not open")
    XCTAssertFalse(element("live-sheet-grabber", in: app).exists, "The day is still showing under Overview")

    app.segmentedControls.buttons["Day"].tap()
    XCTAssertTrue(row(boqueria, in: app).waitForExistence(timeout: 10), "The day did not come back")
    expect(row(boqueria, in: app), value: "A", "The order was lost on the way through Overview")
    expect(row(sagrada, in: app), value: "B", "The order was lost on the way through Overview")
  }

  /// The page a finished search shows: the day, and the answer as its Overview.
  @MainActor func testAFinishedItineraryIsItsDayWithTheAnswerAsOverview() throws {
    let app = try launch(screen: "resultsLiveDay")
    app.segmentedControls.buttons["Overview"].tap()
    XCTAssertTrue(app.buttons["New chat"].waitForExistence(timeout: 10), "The answer did not come up")
    XCTAssertFalse(element("live-sheet-grabber", in: app).exists, "The day is still showing under the answer")
    app.segmentedControls.buttons["Day"].tap()
    XCTAssertTrue(element("live-sheet-grabber", in: app).waitForExistence(timeout: 10), "The day did not come back")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Discover"].waitForExistence(timeout: 10), "The back button did not leave the page")
  }

  // MARK: The sheet

  @MainActor func testThePanelRestsAtThreeHeights() throws {
    let app = try launch()
    let grabber = element("live-sheet-grabber", in: app)
    expect(grabber, value: "half", "The sheet should open at half height")
    let half = grabber.frame.minY

    dragGrabber(by: -260, in: app)
    expect(grabber, value: "full", "Dragging up did not open the sheet fully")
    XCTAssertLessThan(grabber.frame.minY, half - 100, "The sheet says full and did not grow")
    let places = element("live-places", in: app)
    XCTAssertTrue(places.waitForNonExistence(timeout: 5), "Food & sights covers the full sheet")

    dragGrabber(by: 260, in: app)
    expect(grabber, value: "half", "Dragging down did not bring the sheet back to half")
    XCTAssertTrue(places.waitForExistence(timeout: 5), "Food & sights did not come back with the map")

    dragGrabber(by: 300, in: app)
    expect(grabber, value: "small", "Dragging down again did not make the sheet small")
    XCTAssertGreaterThan(grabber.frame.minY, half + 100, "The sheet says small and did not shrink")
    XCTAssertTrue(element("live-next-tick", in: app).isHittable, "The small sheet does not show the next stop's tick")
    XCTAssertFalse(row(sagrada, in: app).exists, "The small sheet still shows the list")

    dragGrabber(by: -200, in: app)
    expect(grabber, value: "half", "Dragging up did not bring the sheet back to half")
  }

  @MainActor func testTheLastRowsClearTheTabBarAtHalfHeight() throws {
    let app = try launch()
    let walk = element("live-walk", in: app)
    let list = element("live-stop-list", in: app)
    for _ in 0..<4 where !walk.isHittable { list.swipeUp() }
    XCTAssertTrue(walk.isHittable, "\"Walk this day\" cannot be scrolled into reach")

    let bar = app.tabBars.firstMatch
    XCTAssertTrue(bar.exists, "No tab bar under the day")
    XCTAssertLessThanOrEqual(walk.frame.maxY, bar.frame.minY + 1, "\"Walk this day\" rests under the tab bar")
    XCTAssertTrue(element("live-add-stop", in: app).isHittable, "\"Add a stop\" is not reachable with the list at its end")

    walk.tap()
    // The day is still on screen while the walk slides in: wait for it to go.
    XCTAssertTrue(element("live-sheet-grabber", in: app).waitForNonExistence(timeout: 10), "\"Walk this day\" did not open the walk")
  }

  // MARK: Ticks and the menu

  @MainActor func testATickFoldsTheStopAndUntickingBringsItBack() throws {
    let app = try launch()
    let fold = element("live-fold", in: app)
    expect(fold, label: "1 done", "Day 1 should open with one stop done")

    element("live-tick-\(sagrada)", in: app).tap()
    expect(fold, label: "2 done", "The tick was not counted")
    XCTAssertTrue(row(sagrada, in: app).waitForNonExistence(timeout: 5), "A ticked stop stayed among the open ones")
    expect(element("live-summary", in: app), label: "3 STOPS LEFT", "The count of stops left did not follow the tick")

    fold.tap()
    XCTAssertTrue(row(sagrada, in: app).waitForExistence(timeout: 10), "Unfolding did not show the ticked stop")
    expect(row(sagrada, in: app), value: "A", "A tick renamed the stop")

    element("live-tick-\(sagrada)", in: app).tap()
    expect(fold, label: "1 done", "Un-ticking was not counted")
    expect(element("live-summary", in: app), label: "4 STOPS LEFT", "The stop did not come back to the route")
    XCTAssertTrue(row(sagrada, in: app).exists, "The un-ticked stop is gone")
  }

  @MainActor func testSkipAndRemoveFromTheMenu() throws {
    let app = try launch()
    element("live-menu-\(boqueria)", in: app).tap()
    app.buttons["Skip"].tap()
    expect(element("live-fold", in: app), label: "1 done, 1 skipped", "Skip did not fold the stop")
    XCTAssertTrue(row(boqueria, in: app).waitForNonExistence(timeout: 5), "A skipped stop stayed among the open ones")

    element("live-menu-\(parkGuell)", in: app).tap()
    app.buttons["Remove from the day"].tap()
    XCTAssertTrue(row(parkGuell, in: app).waitForNonExistence(timeout: 10), "Remove left the stop in the list")
    XCTAssertFalse(pin(parkGuell, in: app).exists, "Remove left the stop's pin on the map")
    expect(element("live-summary", in: app), label: "2 STOPS LEFT", "The count did not follow the skip and the removal")
  }

  // MARK: The search's other places

  @MainActor func testAPlaceFromTheSearchJoinsTheDayWhereItCostsLeast() throws {
    let app = try launch()
    expect(row(parkGuell, in: app), value: "D", "Park Güell should open fourth")
    let restaurant = element("live-place-pin-bcn-place-cerveseria", in: app)
    XCTAssertFalse(restaurant.exists, "The search's places are on the map before anyone asked")

    element("live-places", in: app).tap()
    XCTAssertTrue(restaurant.waitForExistence(timeout: 10), "Food & sights drew no places")
    XCTAssertFalse(element("live-place-pin-bcn-place-sagrada", in: app).exists, "A stop of the day came back as a place")
    XCTAssertFalse(element("live-place-pin-bcn-place-sitges", in: app).exists, "A place in another town was drawn")

    restaurant.tap()
    expect(element("live-place-extra", in: app), label: "after La Boqueria", "The card does not say where the place goes")
    XCTAssertFalse(element("live-place-start", in: app).exists, "A restaurant is offered as the day's start")
    element("live-place-add", in: app).tap()

    expect(row("bcn-added-1", in: app), value: "D", "The place did not go after La Boqueria")
    expect(row(parkGuell, in: app), value: "E", "The stop after it did not move down")
    XCTAssertTrue(restaurant.waitForNonExistence(timeout: 5), "The added place kept its place pin")
    XCTAssertFalse(element("live-place-card", in: app).exists, "The card stayed after the add")
  }

  @MainActor func testAHotelFromTheSearchBecomesTheStart() throws {
    let app = try launch("hotelPicked")
    let start = element("live-place-start", in: app)
    XCTAssertTrue(start.waitForExistence(timeout: 10), "A picked hotel does not offer to start the day")
    start.tap()
    XCTAssertTrue(start.waitForNonExistence(timeout: 5), "The card stayed after the choice")
    let from = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Casa Bonay'")).firstMatch
    XCTAssertTrue(from.waitForExistence(timeout: 10), "The day does not start at the hotel")

    element("live-places", in: app).tap()
    let restaurant = element("live-place-pin-bcn-place-cerveseria", in: app)
    XCTAssertTrue(restaurant.waitForNonExistence(timeout: 5), "Turning the places off left them on the map")
  }

  // MARK: Lock, Best order, a held point

  /// Scrolls the stop list until `element` can be tapped.
  @MainActor private func reach(_ element: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<5 where !element.exists || !element.isHittable { self.element("live-stop-list", in: app).swipeUp() }
  }

  @MainActor func testALockedStopSaysSoAndCanBeLetGo() throws {
    let app = try launch()
    element("live-menu-\(boqueria)", in: app).tap()
    let lock = app.buttons["Lock its place"]
    XCTAssertTrue(lock.waitForExistence(timeout: 10), "The menu has no lock")
    lock.tap()
    expect(row(boqueria, in: app), label: "locked in place", "The row does not say it is locked")

    element("live-menu-\(boqueria)", in: app).tap()
    app.buttons["Unlock its place"].tap()
    XCTAssertTrue(eventually { !row(boqueria, in: app).label.contains("locked") }, "Unlocking left the row locked")
  }

  @MainActor func testBestOrderShowsTheSavingAndUsingItReorders() throws {
    let app = try launch()
    expect(element("live-summary", in: app), label: "km", "The route never arrived")
    // Pins carry the same letters as rows and stay put while the list scrolls.
    expect(pin(boqueria, in: app), value: "C", "La Boqueria should open third")
    let bestOrder = element("live-best-order", in: app)
    reach(bestOrder, in: app)
    bestOrder.tap()

    let use = element("live-best-order-use", in: app)
    XCTAssertTrue(use.waitForExistence(timeout: 10), "No suggestion came back")
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'About'")).firstMatch.exists, "The saving is not shown")
    // Nothing moves before it is chosen.
    expect(pin(boqueria, in: app), value: "C", "The order changed before it was chosen")
    reach(use, in: app)
    use.tap()

    expect(pin(boqueria, in: app), value: "A", "The suggested order was not taken")
    XCTAssertTrue(use.waitForNonExistence(timeout: 5), "The suggestion stayed after it was taken")
  }

  @MainActor func testHoldingTheMapAddsANamedPoint() throws {
    let app = try launch()
    // Open map, clear of the top bar, the pins and the sheet.
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).press(forDuration: 1.0)

    // The system draws the alert, and its field does not keep the identifier.
    let ask = app.alerts["Add this point to the day?"]
    XCTAssertTrue(ask.waitForExistence(timeout: 10), "Holding the map did not ask for a name")
    let name = ask.textFields.firstMatch
    name.tap()
    name.typeText("Rooftop bar")
    ask.buttons["Add"].firstMatch.tap()

    let isTheNewRow = NSPredicate(format: "identifier BEGINSWITH 'live-stop-' AND label CONTAINS 'Rooftop bar'")
    let added = app.descendants(matching: .any).matching(isTheNewRow).firstMatch
    reach(added, in: app)
    XCTAssertTrue(added.waitForExistence(timeout: 10), "The point did not join the day")
  }

  // MARK: Map and list

  @MainActor func testAPinSelectsItsRowAndARowItsPin() throws {
    let app = try launch()
    XCTAssertTrue(pin(boqueria, in: app).waitForExistence(timeout: 10), "No pin for La Boqueria")

    pin(boqueria, in: app).tap()
    expectSelected(row(boqueria, in: app), "Tapping a pin did not select its row")
    expectSelected(pin(boqueria, in: app), "The tapped pin does not read as selected")

    row(sagrada, in: app).tap()
    expectSelected(pin(sagrada, in: app), "Tapping a row did not select its pin")
    expectSelected(row(sagrada, in: app), "The tapped row does not read as selected")
    XCTAssertFalse(row(boqueria, in: app).isSelected, "Two rows are selected at once")
  }

  // MARK: The start

  @MainActor func testTheStartChangesToTheHotelAndToAPointOnTheMap() throws {
    let app = try launch()
    let start = element("live-start", in: app)
    expect(start, label: "My location", "The route should start from the phone")
    let fromHere = element("live-summary", in: app).label

    start.tap()
    let hotel = element("live-origin-hotel", in: app)
    XCTAssertTrue(hotel.waitForExistence(timeout: 10), "The start picker did not open")
    hotel.tap()
    expect(start, label: "Hotel Eixample", "Choosing the hotel did not change the start")
    XCTAssertTrue(eventually { element("live-summary", in: app).label != fromHere }, "The route did not follow the new start")

    start.tap()
    XCTAssertTrue(hotel.waitForExistence(timeout: 10), "The start picker did not open again")
    // "Somewhere else" is under the fold of the half-height picker.
    let onMap = element("live-origin-pick-on-map", in: app)
    for _ in 0..<3 where !onMap.exists || !onMap.isHittable { element("live-origin-list", in: app).swipeUp() }
    XCTAssertTrue(onMap.isHittable, "\"Pick a point on the map\" cannot be reached")
    onMap.tap()
    XCTAssertTrue(app.staticTexts["Tap the map where the route starts"].waitForExistence(timeout: 10), "Nothing says the map is waiting for a tap")
    // Open map, clear of the top bar, the pins and the sheet.
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
    XCTAssertTrue(start.waitForExistence(timeout: 10), "The list did not come back after the tap")
    expect(start, label: "Point on the map", "The tapped point did not become the start")
  }

  // MARK: Days and leaving

  @MainActor func testSwitchingDay() throws {
    let app = try launch()
    let second = element("live-day-bcn-day-2", in: app)
    XCTAssertFalse(second.isSelected)
    second.tap()
    XCTAssertTrue(row("bcn-2-0", in: app).waitForExistence(timeout: 10), "Day 2's stops did not show")
    XCTAssertFalse(row(sagrada, in: app).exists, "Day 1's stops are still showing")
    expectSelected(second, "The day switcher did not follow")
    expect(element("live-summary", in: app), label: "3 STOPS LEFT", "The summary is not Day 2's")
    XCTAssertTrue(pin("bcn-2-0", in: app).waitForExistence(timeout: 10), "Day 2's pins did not show")
  }

  @MainActor func testTheBackButtonLeavesTheDay() throws {
    let app = try launch()
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(element("live-sheet-grabber", in: app).waitForNonExistence(timeout: 10), "Back did not leave the day")
    XCTAssertTrue(app.tabBars.firstMatch.exists, "The tabs went with it")
  }

  // MARK: Accessibility

  /// The audit, less what it reports that these views cannot change: a
  /// system control, or an issue with no element to look at. Everything it
  /// reports is printed, kept or not, so a run's log shows it.
  @MainActor private func audit(_ app: XCUIApplication, for types: XCUIAccessibilityAuditType = .all) throws {
    try app.performAccessibilityAudit(for: types) { issue in
      let label = issue.element?.label ?? ""
      print("AUDIT|\(issue.compactDescription)|\(issue.element?.identifier ?? "-")|\(label)|\(issue.element.map { "\($0.frame)" } ?? "no element")")
      // Nothing to look at or fix it against.
      guard let element = issue.element else { return true }
      switch issue.auditType {
      case .hitRegion:
        // Apple's own attribution link on the map.
        return label == "Legal"
      case .dynamicType:
        // A navigation bar's own button: the system keeps bars at their size
        // and offers the large-content viewer instead.
        if element.elementType == .button, app.navigationBars.buttons[label].exists { return true }
        // The picker's last header: the audit's larger sizes push it under the
        // fold, where the system's list stops measuring it. It does grow:
        // `testTheStartPickersLastHeaderGrowsWithTheText`.
        return label == "Somewhere else"
      case .contrast:
        // A navigation bar's own button (the start picker's Done), drawn by
        // the system on its glass, which the audit measures against what is
        // behind the glass rather than what it shows.
        if element.elementType == .button, app.navigationBars.buttons[label].exists { return true }
        // Seen through the system tab bar's glass, which fades what scrolls
        // under it. `testAccessibilityAuditOfTheDay` looks at the same rows
        // again once they are scrolled clear.
        let bar = app.tabBars.firstMatch
        return bar.exists && element.frame.maxY > bar.frame.minY - 24
      default:
        return false
      }
    }
  }

  @MainActor func testAccessibilityAuditOfTheDay() throws {
    let app = try launch()
    XCTAssertTrue(row(sagrada, in: app).waitForExistence(timeout: 10))
    try audit(app)
    let add = element("live-add-stop", in: app)
    for _ in 0..<4 where !element("live-walk", in: app).isHittable { element("live-stop-list", in: app).swipeUp() }
    XCTAssertTrue(add.isHittable, "The rows under the tab bar cannot be scrolled clear")
    try audit(app, for: .contrast)
  }

  @MainActor func testAccessibilityAuditOfTheStartPicker() throws {
    let app = try launch("startPicker")
    XCTAssertTrue(element("live-origin-hotel", in: app).waitForExistence(timeout: 10), "The start picker did not open")
    // Fully open, so no row is cut by the half-height sheet's edge: the list
    // scrolls, and the audit reads a cut row as clipped text.
    let list = element("live-origin-list", in: app)
    let half = list.frame.height
    list.swipeUp()
    XCTAssertTrue(eventually { list.frame.height > half + 100 }, "The start picker did not open fully")
    try audit(app)
  }

  @MainActor func testTheStartPickersLastHeaderGrowsWithTheText() throws {
    func headerHeight(_ app: XCUIApplication) -> CGFloat {
      let list = element("live-origin-list", in: app)
      XCTAssertTrue(list.waitForExistence(timeout: 10), "The start picker did not open")
      let header = app.staticTexts["Somewhere else"]
      for _ in 0..<4 where !header.exists || !header.isHittable { list.swipeUp() }
      XCTAssertTrue(header.exists, "\"Somewhere else\" cannot be reached")
      return header.frame.height
    }
    let usual = headerHeight(try launch("startPicker"))
    let large = headerHeight(try launch("startPicker", textSize: "UICTContentSizeCategoryAccessibilityL"))
    XCTAssertGreaterThan(large, usual * 1.2, "The header does not follow the text size")
  }
}
