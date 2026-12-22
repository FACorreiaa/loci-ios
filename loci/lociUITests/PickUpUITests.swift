import XCTest

/// "Pick up where you left off", from the trip's Overview to the walk. Runs on
/// the live day's design preview: a trip in memory with stops done, open and
/// skipped in two cities, and a phone in Barcelona.
final class PickUpUITests: XCTestCase {
  override func setUpWithError() throws { continueAfterFailure = false }

  @MainActor private func launch(_ variant: String) throws -> XCUIApplication {
    let app = XCUIApplication()
    // `-designPreview` screens exist only in Debug builds.
    app.launchArguments = ["-designPreview", "liveDay", "-liveDayVariant", variant, "-liveDayFakeRoutes", "-liveDayBareMap"]
    app.launch()
    guard element("live-sheet-grabber", in: app).waitForExistence(timeout: 20) else {
      throw XCTSkip("Design previews need a Debug build")
    }
    return app
  }

  @MainActor private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: identifier).firstMatch
  }

  /// Nothing here needs the walk to have started: a simulator may give no location.
  @MainActor func testPickUpOpensTheLeftoversWalk() throws {
    let app = try launch("leftovers")
    app.segmentedControls.buttons["Overview"].tap()
    XCTAssertTrue(element("trip-progress", in: app).waitForExistence(timeout: 10))
    element("trip-pick-up", in: app).tap()
    XCTAssertTrue(app.navigationBars["Left to see · Barcelona"].waitForExistence(timeout: 15))
  }

  /// Undo cannot take the Finished stamp back, so the tap that would finish the trip asks.
  @MainActor func testMarkThemSeenAsksBeforeFinishingTheTrip() throws {
    let app = try launch("seenBefore")
    app.segmentedControls.buttons["Overview"].tap()
    let mark = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mark ' AND label ENDSWITH 'already seen'")).firstMatch
    XCTAssertTrue(element("trip-progress", in: app).waitForExistence(timeout: 10))
    // Below the fold, and a list makes its rows only as they come near.
    for _ in 0..<6 where !(mark.exists && mark.isHittable) { app.swipeUp(velocity: .slow) }

    mark.tap()
    XCTAssertTrue(app.staticTexts["This will finish your trip"].waitForExistence(timeout: 5))
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "finish-ask"
    shot.lifetime = .keepAlways
    add(shot)
    let marked = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS 'marked seen'")).firstMatch
    if app.buttons["Cancel"].exists {
      app.buttons["Cancel"].firstMatch.tap()
    } else {
      // Shown as a popover, it has no Cancel: a tap outside closes it.
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
    }
    XCTAssertTrue(app.staticTexts["This will finish your trip"].waitForNonExistence(timeout: 5))
    XCTAssertFalse(marked.exists)

    mark.tap()
    let yes = app.buttons["Mark and finish"].firstMatch
    XCTAssertTrue(yes.waitForExistence(timeout: 5))
    yes.tap()
    XCTAssertTrue(marked.waitForExistence(timeout: 10))
  }
}
