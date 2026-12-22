import XCTest

/// Discover's "Worth seeing": a tap on a sight opens the place. Runs on the
/// place hero's design preview, so the page that opens has only the name.
final class PlaceHighlightUITests: XCTestCase {
  override func setUpWithError() throws { continueAfterFailure = false }

  @MainActor func testTappingAHighlightOpensThePlace() throws {
    let app = XCUIApplication()
    // `-designPreview` screens exist only in Debug builds.
    app.launchArguments = ["-designPreview", "placeHero"]
    app.launch()
    guard app.navigationBars["Discover"].waitForExistence(timeout: 20) else {
      throw XCTSkip("Design previews need a Debug build")
    }

    let sight = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Alfama District'")).firstMatch
    for _ in 0..<8 where !(sight.exists && sight.isHittable) { app.swipeUp(velocity: .slow) }
    // The credit stays a link of its own beside the one to the place.
    let credit = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Photo: Miguel Vieira'")).firstMatch
    XCTAssertTrue(credit.exists)
    XCTAssertFalse(sight.label.contains("Photo:"))

    sight.tap()
    XCTAssertTrue(app.navigationBars["Alfama District"].waitForExistence(timeout: 10))
  }
}
