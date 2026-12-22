import XCTest

/// Uses the German interface with the sample book.
@MainActor
final class WalkthroughTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        let sample = try XCTUnwrap(Bundle(for: Self.self).path(forResource: "sample", ofType: "epub"))
        app = XCUIApplication()
        app.launchArguments = ["-debug.import", sample, "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launch()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    private func button(_ label: String) -> XCUIElement { app.buttons[label].firstMatch }
    private func tap(_ label: String) {
        XCTAssertTrue(button(label).waitForExistence(timeout: 10), label)
        button(label).tap()
    }
    private func page(_ x: Double, _ y: Double = 0.5) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
        usleep(900_000)
    }
    private func openBook() {
        let cell = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Die Uhrmacherin'")).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 20))
        shot("01-library")
        cell.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
        sleep(2)
    }

    func testReading() {
        openBook()
        shot("02-cover")
        tap("Inhalt")
        app.buttons["Der Brief"].firstMatch.tap()
        sleep(2)
        shot("03-paged-chrome")
        page(0.5)
        shot("04-paged")
        page(0.9)
        shot("05-page2")
        app.swipeLeft()
        sleep(1)
        shot("06-page3")
        page(0.5)
        tap("Lesezeichen")
        tap("Lesemodus")
        tap("Scrollen")
        sleep(1)
        page(0.5)
        shot("07-scroll")
        page(0.5)
        tap("Lesemodus")
        tap("Fokus")
        sleep(1)
        page(0.5)
        shot("08-focus")
        page(0.5)
        tap("Text & Layout")
        sleep(1)
        shot("09-style")
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        tap("Suchen")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("strassenbahn")
        sleep(2)
        shot("10-search")
    }

    func testSpeedReading() {
        openBook()
        tap("Schnelllesen")
        sleep(2)
        shot("11-rsvp-paused")
        tap("Abspielen")
        sleep(4)
        shot("12-rsvp-playing")
        tap("Pause")
        sleep(1)
        shot("13-rsvp-paused-later")
        tap("Schließen")
        sleep(2)
        shot("14-back-in-reader")
    }

    func testAudiobook() {
        openBook()
        tap("Anhören")
        XCTAssertTrue(button("Starten").waitForExistence(timeout: 10))
        sleep(1)
        shot("15-generate")
        // The neural voices need a Neural Engine, which the simulator lacks. An Apple voice is quick there too.
        let apple = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Anna'")).firstMatch
        for _ in 0..<5 where !(apple.exists && apple.isHittable) { app.swipeUp() }
        apple.tap()
        shot("15b-apple-voice")
        tap("Starten")
        sleep(1)
        tap("Schließen")
        app.tabBars.buttons["Hörbücher"].tap()
        sleep(1)
        shot("16-audiobooks")
        app.cells.firstMatch.tap()
        let play = button("Abspielen")
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        let ready = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: play)
        wait(for: [ready], timeout: 60)
        shot("17-audiobook")
        play.tap()
        sleep(4)
        shot("18-player")
        tap("Schließen")
        app.tabBars.buttons["Bibliothek"].tap()
        openBook()
        sleep(3)
        page(0.5)
        for n in 0..<5 {
            shot("19-read-along\(n)")
            usleep(700_000)
        }
    }

    func testBookSettingsAndSettings() {
        let cell = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Die Uhrmacherin'")).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 20))
        cell.press(forDuration: 1.2)
        tap("Bucheinstellungen")
        sleep(1)
        shot("20-book-settings")
        tap("Fertig")
        sleep(1)
        app.tabBars.buttons["Einstellungen"].tap()
        sleep(1)
        shot("21-settings")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sprachserver'")).firstMatch.tap()
        XCTAssertTrue(button("Sichern und testen").waitForExistence(timeout: 5))
        XCTAssertFalse(button("Sichern und testen").isEnabled)
        shot("21b-speech-server")
        app.navigationBars.buttons.firstMatch.tap()
        tap("Stimmentest")
        XCTAssertTrue(button("Test starten").waitForExistence(timeout: 5))
        shot("22-voice-test")
    }
}
