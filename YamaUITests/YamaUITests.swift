import XCTest

/// Drives the app against a Subsonic server at YAMA_TEST_SERVER (for example the fake server
/// with a Music and a Radio library). Skipped when it is not set.
final class YamaUITests: XCTestCase {
    @MainActor private var app: XCUIApplication!

    @MainActor override func setUp() async throws {
        continueAfterFailure = false
        guard let server = ProcessInfo.processInfo.environment["YAMA_TEST_SERVER"] else {
            throw XCTSkip("Set YAMA_TEST_SERVER to run UI tests against a server.")
        }
        app = XCUIApplication()
        app.launchArguments = ["-resetForUITests"]
        app.launch()
        signIn(server: server)
    }

    @MainActor func testRadio() throws {
        let radioTab = app.tabBars.buttons["Radio"]
        XCTAssertTrue(radioTab.waitForExistence(timeout: 10))
        // The first tap can land while the library is still loading; tap until Radio is selected.
        for _ in 0..<5 where !radioTab.isSelected {
            radioTab.tap()
            _ = app.navigationBars["Radio"].waitForExistence(timeout: 2)
        }
        let station = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tune to '")).firstMatch
        XCTAssertTrue(station.waitForExistence(timeout: 20))
        let name = String(station.label.dropFirst("Tune to ".count))
        snapshot("radio")

        station.tap()
        XCTAssertTrue(app.buttons["Pause \(name)"].waitForExistence(timeout: 10))
        openNowPlaying()
        XCTAssertTrue(app.staticTexts["ON THE RADIO"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["UP NEXT"].exists)
        snapshot("radio-now-playing")

        let nowPlaying = app.otherElements["Now Playing"]
        nowPlaying.buttons["AM"].tap()
        XCTAssertTrue(app.staticTexts["Mono, narrow and warm, with hiss and crackle."].waitForExistence(timeout: 2))
        // Give a remote station time to load and come in out of the static.
        if let wait = ProcessInfo.processInfo.environment["YAMA_TEST_TUNE_WAIT"].flatMap(Double.init) {
            Thread.sleep(forTimeInterval: wait)
        }
        snapshot("radio-playing")
        nowPlaying.buttons["Next station"].tap()
        XCTAssertFalse(nowPlaying.staticTexts[name].waitForExistence(timeout: 3) && nowPlaying.staticTexts[name].isHittable)
        snapshot("radio-next-station")
    }

    @MainActor func testLibraryPlaybackControls() throws {
        let album = app.scrollViews.buttons.firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 20))
        // Stations stay out of the music views.
        XCTAssertFalse(app.staticTexts["KYMA 98.7 FM"].exists)
        snapshot("albums")

        album.tap()
        app.buttons["Play"].firstMatch.tap()
        openNowPlaying()
        XCTAssertTrue(app.staticTexts["NOW PLAYING"].waitForExistence(timeout: 5))
        let nowPlaying = app.otherElements["Now Playing"]
        nowPlaying.buttons["Shuffle"].tap()
        nowPlaying.buttons["Repeat"].tap()
        XCTAssertTrue(nowPlaying.buttons["Shuffle"].isSelected)
        XCTAssertEqual(nowPlaying.buttons["Repeat"].value as? String, "all")
        snapshot("now-playing")

        nowPlaying.buttons["Queue"].tap()
        XCTAssertTrue(app.navigationBars["Queue"].waitForExistence(timeout: 5))
        snapshot("queue")
    }

    @MainActor func testPlayingOneDisc() throws {
        let album = app.buttons["Test Album, Test Artist"]
        guard album.waitForExistence(timeout: 20) else { throw XCTSkip("Needs the fake server's two-disc Test Album.") }
        album.tap()
        let more = app.buttons["More for Disc 2: Live"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Play Disc 1: Studio"].exists)
        snapshot("album-discs")

        more.tap()
        XCTAssertTrue(app.buttons["Play Next"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["Add to Queue"].exists)
        snapshot("disc-menu")
        app.buttons["Shuffle disc"].tap()
        openNowPlaying()
        let nowPlaying = app.otherElements["Now Playing"]
        let fromDiscTwo = nowPlaying.staticTexts["Test Song 4"].waitForExistence(timeout: 5)
            || nowPlaying.staticTexts["Test Song 5"].exists
        XCTAssertTrue(fromDiscTwo)
        nowPlaying.buttons["Queue"].tap()
        XCTAssertTrue(app.navigationBars["Queue"].waitForExistence(timeout: 5))
        // The queue holds disc 2 only: both of its songs, and none from disc 1.
        let queue = app.collectionViews["Queue list"]
        XCTAssertTrue(queue.staticTexts["Test Song 4"].exists)
        XCTAssertTrue(queue.staticTexts["Test Song 5"].exists)
        XCTAssertFalse(queue.staticTexts["Test Song 1"].exists)
        snapshot("disc-queue")
    }

    @MainActor func testDownloadingAnAlbum() throws {
        let album = app.buttons["Test Album, Test Artist"]
        guard album.waitForExistence(timeout: 20) else { throw XCTSkip("Needs the fake server's Test Album.") }
        album.tap()
        let download = app.navigationBars.buttons["Download"]
        XCTAssertTrue(download.waitForExistence(timeout: 10))
        download.tap()
        XCTAssertTrue(app.navigationBars.buttons["Remove Download"].waitForExistence(timeout: 30))
        snapshot("album-downloaded")

        app.tabBars.buttons["Downloads"].tap()
        let downloaded = app.buttons["Test Album, Test Artist"]
        XCTAssertTrue(downloaded.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '5 songs'")).firstMatch.exists)
        snapshot("downloads")

        app.navigationBars.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Loudness Leveling"].waitForExistence(timeout: 5))
        snapshot("settings")
        app.buttons["Remove All Downloads"].tap()
        app.sheets.buttons["Remove All Downloads"].firstMatch.tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["No downloads"].waitForExistence(timeout: 5))
    }

    // MARK: Helpers

    @MainActor private func signIn(server: String) {
        let address = app.textFields["Server address"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap()
        address.typeText(server)
        app.textFields["Username"].tap()
        app.textFields["Username"].typeText(ProcessInfo.processInfo.environment["YAMA_TEST_USER"] ?? "test")
        app.secureTextFields["Password"].tap()
        app.secureTextFields["Password"].typeText(ProcessInfo.processInfo.environment["YAMA_TEST_PASSWORD"] ?? "test")
        app.buttons["Connect"].tap()
        // iOS offers to save the password after signing in.
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 5) { notNow.tap() }
        let connected = app.tabBars.buttons["Albums"].waitForExistence(timeout: 15)
        if !connected { snapshot("sign-in-failed") }
        XCTAssertTrue(connected)
    }

    @MainActor private func openNowPlaying() {
        let mini = app.otherElements["Mini player"]
        XCTAssertTrue(mini.waitForExistence(timeout: 10))
        mini.tap()
    }

    /// Saves a screenshot to YAMA_SCREENSHOTS, if set, and attaches it to the test result.
    @MainActor private func snapshot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["YAMA_SCREENSHOTS"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
    }
}
