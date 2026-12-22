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
}
