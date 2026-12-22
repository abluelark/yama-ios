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

        open(album)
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
        open(album)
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
        open(album)
        let download = app.navigationBars.buttons["Download"]
        XCTAssertTrue(download.waitForExistence(timeout: 10))
        download.tap()
        XCTAssertTrue(app.navigationBars.buttons["Remove Download"].waitForExistence(timeout: 30))
        snapshot("album-downloaded")

        app.tabBars.buttons["Library"].tap()
        app.buttons["Downloads"].firstMatch.tap()
        let downloaded = app.buttons["Test Album, Test Artist"]
        XCTAssertTrue(downloaded.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '5 songs'")).firstMatch.exists)
        snapshot("downloads")

        app.navigationBars.buttons["BackButton"].tap()
        app.navigationBars.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Loudness Leveling"].waitForExistence(timeout: 5))
        snapshot("settings")
        app.buttons["Remove All Downloads"].tap()
        app.sheets.buttons["Remove All Downloads"].firstMatch.tap()
        app.buttons["Done"].tap()
        app.buttons["Downloads"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No downloads"].waitForExistence(timeout: 5))
    }

    @MainActor func testPlaylists() throws {
        openLibrary()
        let roadTrip = app.staticTexts["Has Missing Files"]
        guard roadTrip.waitForExistence(timeout: 10) else { throw XCTSkip("Needs the fake server's playlists.") }
        snapshot("library")

        // Start a playlist from a song's menu. The name is unique, as the server outlives a test run.
        let name = "Mix \(Int.random(in: 1000...9999))"
        app.tabBars.buttons["Albums"].tap()
        open(app.buttons["Test Album, Test Artist"])
        let song = app.staticTexts["Test Song 2"]
        XCTAssertTrue(song.waitForExistence(timeout: 10))
        song.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Add to Favorites"].waitForExistence(timeout: 3))
        snapshot("song-menu")
        app.buttons["Add to Playlist"].tap()
        let field = app.textFields["Playlist name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(name)
        snapshot("playlist-picker")
        app.buttons["Create"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))

        // It holds the song, plays it, and lets go of it again.
        app.tabBars.buttons["Library"].tap()
        let playlist = app.staticTexts[name]
        XCTAssertTrue(playlist.waitForExistence(timeout: 10))
        playlist.tap()
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 5))
        XCTAssertTrue(song.waitForExistence(timeout: 5))
        snapshot("playlist")
        app.buttons["Play"].firstMatch.tap()
        XCTAssertTrue(app.otherElements["Mini player"].waitForExistence(timeout: 10))
        app.collectionViews.staticTexts["Test Song 2"].firstMatch.swipeLeft()
        app.buttons["Remove"].tap()
        XCTAssertTrue(app.staticTexts["Empty playlist"].waitForExistence(timeout: 5))

        app.navigationBars.buttons["More"].tap()
        app.buttons["Delete Playlist"].tap()
        app.buttons["Delete Playlist"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        XCTAssertTrue(playlist.waitForNonExistence(timeout: 5))
    }

    /// gonic counts missing files in a playlist's positions, so removing by position is unsafe.
    @MainActor func testPlaylistWithMissingFilesIsLeftAlone() throws {
        openLibrary()
        let playlist = app.staticTexts["Has Missing Files"]
        guard playlist.waitForExistence(timeout: 10) else { throw XCTSkip("Needs the fake server's playlists.") }
        playlist.tap()
        let song = app.staticTexts["Test Song 3"]
        XCTAssertTrue(song.waitForExistence(timeout: 5))
        song.swipeLeft()
        app.buttons["Remove"].tap()
        XCTAssertTrue(app.alerts["Playlist not changed"].waitForExistence(timeout: 5))
        snapshot("playlist-missing-files")
        app.alerts.buttons.firstMatch.tap()
        XCTAssertTrue(song.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Test Song 5"].exists)
    }

    @MainActor func testFavorites() throws {
        let album = app.buttons["Test Album, Test Artist"]
        guard album.waitForExistence(timeout: 20) else { throw XCTSkip("Needs the fake server's Test Album.") }
        open(album)
        let add = app.navigationBars.buttons["Add to Favorites"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let remove = app.navigationBars.buttons["Remove from Favorites"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        snapshot("album-favorite")

        openLibrary()
        app.buttons["Favorites"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Test Song 3"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Test Album"].exists)
        snapshot("favorites")

        app.tabBars.buttons["Albums"].tap()
        remove.tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
    }

    @MainActor func testQueueSurvivesARelaunch() throws {
        let album = app.buttons["Test Album, Test Artist"]
        guard album.waitForExistence(timeout: 20) else { throw XCTSkip("Needs the fake server's Test Album.") }
        open(album)
        let song = app.staticTexts["Test Song 2"]
        XCTAssertTrue(song.waitForExistence(timeout: 10))
        song.tap()
        openNowPlaying()
        let slider = app.otherElements["Now Playing"].sliders.firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        slider.adjust(toNormalizedSliderPosition: 0.5)
        app.otherElements["Now Playing"].buttons["Pause"].tap()
        let left = seconds(in: slider)
        XCTAssertGreaterThan(left, 5)

        app.terminate()
        app.launchArguments = []
        app.launch()
        openNowPlaying()
        let nowPlaying = app.otherElements["Now Playing"]
        XCTAssertTrue(nowPlaying.staticTexts["Test Song 2"].waitForExistence(timeout: 5))
        XCTAssertEqual(seconds(in: nowPlaying.sliders.firstMatch), left, accuracy: 1.5)
        snapshot("restored")
        nowPlaying.buttons["Play"].tap()
        XCTAssertTrue(nowPlaying.buttons["Pause"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertGreaterThan(seconds(in: nowPlaying.sliders.firstMatch), left)
        nowPlaying.buttons["Queue"].tap()
        XCTAssertTrue(app.collectionViews["Queue list"].staticTexts["Test Song 3"].waitForExistence(timeout: 5))
    }

    /// Songs the server converts have no length or byte ranges, and must still play and seek.
    @MainActor func testSmallerStreamsOnCellular() throws {
        guard app.buttons["Test Album, Test Artist"].waitForExistence(timeout: 20) else {
            throw XCTSkip("Needs the fake server's Test Album.")
        }
        app.terminate()
        app.launchArguments = ["-assumeCellular"]
        app.launch()
        openLibrary()
        app.navigationBars.buttons["Settings"].tap()
        let quality = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'On Cellular'")).firstMatch
        XCTAssertTrue(quality.waitForExistence(timeout: 5))
        quality.tap()
        app.buttons["128 kbps"].tap()
        snapshot("settings-quality")
        app.buttons["Done"].tap()

        app.tabBars.buttons["Albums"].tap()
        open(app.buttons["Test Album, Test Artist"])
        app.buttons["Play"].firstMatch.tap()
        openNowPlaying()
        let nowPlaying = app.otherElements["Now Playing"]
        let slider = nowPlaying.sliders.firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 3)
        XCTAssertGreaterThan(seconds(in: slider), 1)
        slider.adjust(toNormalizedSliderPosition: 0.8)
        snapshot("cellular")
        // The next song starts by itself, right after the converted one ends.
        let before = seconds(in: slider)
        XCTAssertTrue(
            nowPlaying.staticTexts["Test Song 2"].waitForExistence(timeout: 12),
            "Stayed on the first song: from \(before) to \(seconds(in: slider)), playing \(nowPlaying.buttons["Pause"].exists)"
        )
        Thread.sleep(forTimeInterval: 3)
        XCTAssertGreaterThan(seconds(in: slider), 1)
        XCTAssertLessThan(seconds(in: slider), 12)
        XCTAssertTrue(try fakeServerLog().contains("mp3"), "The songs were not converted.")
    }

    /// What the fake server was asked for, to check what the interface does not show.
    private func fakeServerLog() throws -> String {
        let server = try XCTUnwrap(ProcessInfo.processInfo.environment["YAMA_TEST_SERVER"])
        let url = try XCTUnwrap(URL(string: "\(server)/rest/testLog?u=test&p=test&f=json"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: Helpers

    /// Opens an album. A tap can be lost while the library is still loading after signing in.
    @MainActor private func open(_ album: XCUIElement) {
        XCTAssertTrue(album.waitForExistence(timeout: 20))
        let back = app.navigationBars.buttons["BackButton"]
        for _ in 0..<5 where !back.exists {
            album.tap()
            if back.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(back.exists)
    }

    @MainActor private func openLibrary() {
        let library = app.tabBars.buttons["Library"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
    }

    /// The slider reports its position in seconds.
    @MainActor private func seconds(in slider: XCUIElement) -> Double {
        (slider.value as? String).flatMap(Double.init) ?? -1
    }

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
