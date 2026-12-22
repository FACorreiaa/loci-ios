import XCTest

/// Discover's "Worth seeing": a tap on a sight opens the place. Runs on the
/// place hero's design preview, so the page that opens has only the name.
final class PlaceHighlightUITests: XCTestCase {
  override func setUpWithError() throws { continueAfterFailure = false }

  @MainActor func testTappingAHighlightOpensThePlace() throws {
    #if !DEBUG
      throw XCTSkip("Design previews need a Debug build")
    #endif
    let app = XCUIApplication()
    app.launchArguments = ["-designPreview", "placeHero"]
    app.launch()
    XCTAssertTrue(app.staticTexts["Lisbon"].firstMatch.waitForExistence(timeout: 60))

    let sight = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Alfama District'")).firstMatch
    for _ in 0..<8 where !(sight.exists && sight.isHittable) { app.swipeUp(velocity: .slow) }
    // The credit stays a link of its own beside the one to the place.
    let credit = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Photo: Miguel Vieira'")).firstMatch
    XCTAssertTrue(credit.exists)
    XCTAssertFalse(sight.label.contains("Photo:"))

    sight.tap()
    XCTAssertTrue(app.navigationBars["Alfama District"].waitForExistence(timeout: 10))
    // With only a name to show, the page still fills the screen's width.
    let name = app.scrollViews.staticTexts["Alfama District"].firstMatch
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    XCTAssertLessThan(name.frame.minX, 40)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "place-from-highlight"
    shot.lifetime = .keepAlways
    add(shot)
  }
}
