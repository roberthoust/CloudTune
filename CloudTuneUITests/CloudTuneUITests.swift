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
        app.launch()

        let trySample = app.buttons["Try a Sample Song"]
        if !trySample.waitForExistence(timeout: 10) {
            throw XCTSkip("The library isn't empty, so there's no welcome screen to test.")
        }
        XCTAssertTrue(app.buttons["Add a Music Folder"].exists)

        // The sample song opens the full player and plays.
        trySample.tap()
        let pause = app.buttons["Pause"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 10), "The player didn't open playing the sample song")
        XCTAssertTrue(app.buttons["Next"].exists)

        // Pause and play again.
        pause.tap()
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 5))

        // Without Pro, the equalizer opens the CloudTune Pro screen.
        let equalizer = app.buttons["Equalizer, requires CloudTune Pro"]
        XCTAssertTrue(equalizer.waitForExistence(timeout: 5))
        equalizer.tap()
        XCTAssertTrue(app.staticTexts["CloudTune Pro"].waitForExistence(timeout: 5), "The Pro screen didn't open")
        XCTAssertTrue(app.staticTexts["The equalizer is part of CloudTune Pro."].exists)
    }

    @MainActor
    func testLaunchPerformance() throws {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
