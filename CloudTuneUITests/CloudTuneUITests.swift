//
//  CloudTuneUITests.swift
//  CloudTuneUITests
//
//  Smoke test of the first-run path: welcome screen → sample song plays in the player →
//  the equalizer asks for CloudTune Pro. Needs an empty library (a fresh simulator, as in CI);
//  on a simulator that already has songs it's skipped.
//

import XCTest

final class CloudTuneUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testWelcomeSampleSongAndPaywall() throws {
        let app = XCUIApplication()
        // Start without Pro. The unit tests run inside the app on the same simulator, and their
        // test purchase can leave "Pro" saved in the app's settings.
        app.launchArguments += ["-pro.isPro", "NO"]
        app.launch()

        let trySample = app.buttons["Try a Sample Song"]
        if !trySample.waitForExistence(timeout: 30) {
            throw XCTSkip("The library isn't empty, so there's no welcome screen to test.")
        }
        XCTAssertTrue(app.buttons["Add a Music Folder"].exists)

        // The sample song opens the full player and plays.
        trySample.tap()
        let pause = app.buttons["Pause"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 30), "The player didn't open playing the sample song")
        XCTAssertTrue(app.buttons["Next"].exists)

        // Pause and play again.
        pause.tap()
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 20))

        // Without Pro, the equalizer opens the CloudTune Pro screen.
        // (GitHub's shared Macs are slow, hence the long waits.)
        let equalizer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Equalizer'")).firstMatch
        XCTAssertTrue(equalizer.waitForExistence(timeout: 20), "No equalizer button")
        XCTAssertEqual(equalizer.label, "Equalizer, requires CloudTune Pro")
        equalizer.tap()
        XCTAssertTrue(app.staticTexts["CloudTune Pro"].waitForExistence(timeout: 20), "The Pro screen didn't open")
        XCTAssertTrue(app.staticTexts["The equalizer is part of CloudTune Pro."].exists)
    }

    @MainActor
    func testLaunchPerformance() throws {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
