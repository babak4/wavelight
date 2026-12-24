import Foundation
import Synchronization
import Testing
import WaveAnalysis
import WaveCore
import WaveScene
import WaveTestSupport
@testable import WavePlayers

/// The rules of the window: what it shows, what it remembers and what it says.
@MainActor @Suite final class SessionStateTests {
    private let folder: URL
    private let defaults: UserDefaults
    /// A path, so that what is remembered is written in the temporary folder too.
    private let suite: String
    private let wakes = Wakes()

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suite = folder.appending(path: "remembered").path
        defaults = try #require(UserDefaults(suiteName: suite))
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func remembersTheRightThings() async throws {
        let first = model()
        first.open(try song("First song"))
        await first.loading?.value
        #expect(first.settings.title == "First song")
        first.settings.title = "Changed by hand"
        first.settings.artist = "Night Ferry"
        first.settings.album = "Tides"
        first.settings.link = "soundcloud.com/night-ferry"
        first.settings.fontName = "Michroma-Regular"
        first.settings.linger = 2.5
        first.settings.noteDetail = 0.2
        first.settings.waveCount = 3
        first.volume = 0.25
        first.exportSize = .uhd

        let next = model()
        #expect(next.settings == SceneSettings(artist: "Night Ferry", album: "Tides",
                                               link: "soundcloud.com/night-ferry", fontName: "Michroma-Regular",
                                               linger: 2.5, noteDetail: 0.2, waveCount: 3))
        #expect(next.volume == 0.25)
        #expect(next.exportSize == .uhd)
        #expect(next.recentSongs.map(\.lastPathComponent) == ["First song.wav"])

        next.open(try song("Second song"))
        await next.loading?.value
        #expect(next.settings.title == "Second song")
        #expect(next.settings.artist == "Night Ferry")
        #expect(next.settings.album == "Tides")
        #expect(next.player?.volume == 0.25)
    }

    /// A song's own album belongs to that song: only what the user types is remembered.
    @Test func anAlbumTagIsNotKept() async throws {
        let model = model()
        model.settings.album = "Typed"
        model.open(try song("Tagged", album: "Tagged"))
        await model.loading?.value
        #expect(model.settings.album == "Tagged")
        // Remembering another setting must not take the tag for what was typed.
        model.settings.artist = "Night Ferry"
        #expect(self.model().settings.album == "Typed")

        model.open(try song("Untagged"))
        #expect(model.settings.album == "Typed")
        await model.loading?.value
        #expect(model.settings.album == "Typed")
        #expect(self.model().settings.album == "Typed")
    }

    @Test(arguments: ["Another", ""]) func editingAFilledInAlbumCountsAsTypingIt(edited: String) async throws {
        let model = model()
        model.settings.album = "Typed"
        model.open(try song("Tagged", album: "Tagged"))
        await model.loading?.value
        model.settings.album = edited
        #expect(self.model().settings.album == edited)

        model.open(try song("Untagged"))
        await model.loading?.value
        #expect(model.settings.album == edited)
    }

    @Test func anAlbumTypedWhileASongIsReadIsNotWrittenOver() async throws {
        let model = model()
        model.open(try song("Tagged", album: "Tagged"))
        model.settings.album = "Typed"
        await model.loading?.value
        #expect(model.settings.album == "Typed")
    }

    @Test func startsWithTheDefaults() {
        let model = model()
        #expect(model.state == .empty)
        #expect(model.settings == SceneSettings())
        #expect(model.volume == 1)
        #expect(model.exportSize == .hd)
    }

    @Test func plainMessages() {
        let songErrors: [SongError] = [.unreadable, .protected, .silent, .tooShort]
        let exportErrors: [ExportError] = [
            .notEnoughSpace(needed: 2_500_000_000),
            .failed("The song can no longer be read."),
            .failed("The graphics processor could not draw the picture. Closing other apps may help."),
            .failed("The video cannot take the place of the song it is made from."),
        ]
        let other = NSError(domain: "NSOSStatusErrorDomain", code: -12780)
        let messages = (songErrors as [any Error] + exportErrors + [other]).map(AppModel.message)

        for message in messages {
            // What happened, then what to do.
            #expect(message.split(separator: ". ").count >= 2, "\(message)")
            #expect(message.hasSuffix("."), "\(message)")
            #expect(!message.contains("!"), "\(message)")
            for code in ["Error", "error", "OSStatus", "Domain", "12780", "Code="] {
                #expect(!message.contains(code), "\(message)")
            }
        }
        #expect(Set(messages).count == messages.count)
        #expect(messages[4].contains("2.5 GB"))
    }

    @Test func newSongCancelsOld() async throws {
        let gate = Gate()
        let cancelled = Flag()
        let model = model { url, progress in
            if url.lastPathComponent == "First.wav" {
                progress(0.5)
                await gate.wait()
                // Even a song that takes no notice of being cancelled must not appear.
                if Task.isCancelled { cancelled.set() }
            }
            let song = try await SongFile(url: url)
            return (song, busyScore(duration: song.duration))
        }
        model.open(try song("First"))
        let first = try #require(model.loading)
        try await until { model.state == .analysing(0.5) }

        model.open(try song("Second"))
        await model.loading?.value
        #expect(model.state == .ready)
        await gate.open()
        await first.value

        #expect(cancelled.isSet)
        #expect(model.state == .ready)
        #expect(model.settings.title == "Second")
        #expect(model.song?.url.lastPathComponent == "Second.wav")
    }

    @Test func aFailedSongSaysWhy() async throws {
        let model = model { url, _ in throw SongError.silent }
        model.open(try song("Quiet"))
        await model.loading?.value
        #expect(model.state == .failed(message: AppModel.message(for: SongError.silent)))
        #expect(model.player == nil)
    }

    @Test func refusesAFileThatIsNotASong() async throws {
        let model = model()
        model.open(try song("Kept"))
        await model.loading?.value

        model.open(folder.appending(path: "holiday.jpg"))
        #expect(model.state == .ready)
        #expect(model.settings.title == "Kept")
        #expect(model.notice?.contains("MP3, WAV, AIFF and M4A") == true)

        model.open(try song("Next"))
        #expect(model.notice == nil)
    }

    @Test func quitDuringExportAsks() async throws {
        let work = folder.appending(path: "unfinished")
        let exporter = Exporter(makeFolder: { _ in
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            return work
        })
        let model = model(export: { song, score, settings, size, destination, progress in
            try await exporter.export(song: song, score: score, settings: settings, size: size, to: destination,
                                      progress: progress)
        })
        model.open(try song("Long", seconds: 40))
        await model.loading?.value
        #expect(!model.quitNeedsConfirmation)

        let video = folder.appending(path: "Long.mp4")
        model.exportSize = .preview
        model.togglePlay()
        model.export(to: video, ofSong: model.songNumber)
        #expect(model.player?.isPlaying == false)
        #expect(model.quitNeedsConfirmation)
        try await until { FileManager.default.fileExists(atPath: work.appending(path: "Long.mp4").path) }

        // Neither playing nor another song gets in the way of an export.
        model.togglePlay()
        #expect(model.player?.isPlaying == false)
        model.open(try song("Other"))
        #expect(model.settings.title == "Long")
        #expect(model.notice?.contains("exporting") == true)
        #expect(!model.askToExport())
        #expect(model.notice == AppModel.alreadyExporting)

        await model.stopExportAndWait()
        #expect(!FileManager.default.fileExists(atPath: work.path))
        #expect(!FileManager.default.fileExists(atPath: video.path))
        #expect(model.state == .ready)
        #expect(model.exportOutcome == nil)
        #expect(!model.quitNeedsConfirmation)
    }

    @Test func anExportErrorLeavesTheSongReady() async throws {
        let attempts = Flag()
        let model = model(export: { _, _, _, _, _, _ in
            if attempts.set() { return }
            throw ExportError.notEnoughSpace(needed: 1_000_000_000)
        })
        model.open(try song("Full disk"))
        await model.loading?.value
        let video = folder.appending(path: "Full disk.mp4")

        model.export(to: video, ofSong: model.songNumber)
        await model.exporting?.value
        #expect(model.state == .ready)
        guard case .failed(let message) = model.exportOutcome else { return #expect(Bool(false)) }
        #expect(message.contains("not enough room"))

        model.export(to: video, ofSong: model.songNumber)
        await model.exporting?.value
        #expect(model.exportOutcome == .finished(video))

        // Asking again starts afresh.
        #expect(model.askToExport())
        #expect(model.exportOutcome == nil)
    }

    @Test func noVideoIsMadeOfASongThatHasTakenAnothersPlace() async throws {
        let exports = Flag()
        let model = model(export: { _, _, _, _, _, _ in exports.set() })
        model.open(try song("Chosen"))
        await model.loading?.value
        let video = folder.appending(path: "Chosen.mp4")

        // The save panel is up for this song when another is opened from the Finder.
        let asked = model.songNumber
        model.open(try song("Arrived"))
        model.export(to: video, ofSong: asked)
        #expect(model.notice == AppModel.songChanged)

        await model.loading?.value
        model.dismissNotice()
        model.export(to: video, ofSong: asked)
        #expect(model.notice == AppModel.songChanged)
        #expect(model.state == .ready)
        #expect(model.exporting == nil)
        #expect(!exports.isSet)
    }

    @Test func askingToExportWithNoSongSaysSo() async throws {
        let model = model()
        #expect(!model.askToExport())
        #expect(model.notice == AppModel.noSongToExport)

        model.open(try song("Coming"))
        #expect(!model.askToExport())
        #expect(model.notice == AppModel.stillListening)

        // It is ready now, so that no longer needs saying.
        await model.loading?.value
        #expect(model.notice == nil)
        #expect(model.askToExport())
    }

    @Test func aFailedSongNoLongerSaysItIsStillListening() async throws {
        let model = model { _, _ in throw SongError.silent }
        model.open(try song("Quiet"))
        #expect(!model.askToExport())
        #expect(model.notice == AppModel.stillListening)

        await model.loading?.value
        #expect(model.state == .failed(message: AppModel.message(for: SongError.silent)))
        #expect(model.notice == nil)
    }

    /// The album is not shown during the song, so it does not matter: it is empty throughout.
    @Test func saysWhichNamesAreMissing() {
        func missing(title: String = "Slow Meridian", artist: String = "Night Ferry",
                     link: String = "soundcloud.com/night-ferry") -> String? {
            AppModel.missingNames(in: SceneSettings(title: title, artist: artist, link: link))
        }
        #expect(missing() == nil)
        #expect(missing(title: "") == "The song title is empty, so the video will not show it.")
        #expect(missing(artist: "") == "The artist name is empty, so the video will not show it.")
        #expect(missing(link: "") == "The SoundCloud address is empty, so the video will not show it.")
        // Only spaces count as empty, and so does an address with nothing left to show.
        #expect(missing(artist: "  ", link: "https://")
            == "The artist name and SoundCloud address are empty, so the video will not show them.")
        #expect(missing(title: " ", artist: "", link: "")
            == "The song title, artist name and SoundCloud address are empty, so the video will not show them.")
    }

    @Test func saysPerCent() {
        #expect(AppModel.perCent(0) == "0 per cent")
        #expect(AppModel.perCent(0.55) == "55 per cent")
        // A volume is kept less exactly than it is shown.
        #expect(AppModel.perCent(Double(Float(0.7))) == "70 per cent")
        #expect(AppModel.perCent(1) == "100 per cent")
    }

    @Test func saysHowManyWaves() {
        #expect(AppModel.waves(1) == "1 wave")
        #expect(AppModel.waves(10) == "10 waves")
    }

    @Test func aRecentSongStaysWhenItCannotBeReadForNow() async throws {
        let model = model()
        let url = try song("On a drive")
        model.open(url)
        await model.loading?.value

        // As when the disk it is on has been taken away.
        let away = folder.appending(path: "away.wav")
        try FileManager.default.moveItem(at: url, to: away)
        model.open(url)
        await model.loading?.value

        #expect(model.state == .failed(message: AppModel.message(for: SongError.unreadable)))
        #expect(model.recentSongs.map(\.lastPathComponent) == ["On a drive.wav"])
        #expect(self.model().recentSongs.map(\.lastPathComponent) == ["On a drive.wav"])
    }

    @Test func recentSongsAreFewAndNotRepeated() async throws {
        let model = model()
        for number in 1...12 {
            model.open(try song("Song \(number)"))
            await model.loading?.value
        }
        let newestFirst = (3...12).reversed().map { "Song \($0).wav" }
        #expect(model.recentSongs.map(\.lastPathComponent) == newestFirst)

        model.open(try song("Song 5"))
        await model.loading?.value
        let moved = ["Song 5.wav"] + newestFirst.filter { $0 != "Song 5.wav" }
        #expect(model.recentSongs.map(\.lastPathComponent) == moved)
        #expect(self.model().recentSongs.map(\.lastPathComponent) == moved)

        model.clearRecentSongs()
        #expect(self.model().recentSongs.isEmpty)
    }

    // MARK: - A file that changes while its song is open

    @Test func aSongBouncedAgainIsReadAgainBeforePlaying() async throws {
        let model = model()
        model.open(try song("Mix", seconds: 2))
        await model.loading?.value
        model.settings.title = "Typed by hand"
        model.settings.artist = "Night Ferry"
        model.settings.linger = 2.5
        await model.rebuilding?.value
        let (number, old) = (model.songNumber, model.player)

        _ = try song("Mix", seconds: 4)
        model.togglePlay()
        #expect(old?.isPlaying == false)
        #expect(model.state == .analysing(0))
        #expect(model.notice == AppModel.listeningAgain(beforeExport: false))
        await model.loading?.value

        #expect(model.state == .ready)
        #expect(model.song?.duration == 4.5)
        #expect(model.player !== old)
        #expect(model.player?.isPlaying == false)
        #expect(model.notice == AppModel.listenedAgain(beforeExport: false))
        #expect(model.settings.title == "Typed by hand")
        #expect(model.settings.artist == "Night Ferry")
        #expect(model.settings.linger == 2.5)
        #expect(model.songNumber == number)

        model.togglePlay()
        #expect(model.player?.isPlaying == true)
        #expect(model.notice == nil)
    }

    /// A new bounce of the same length has the same size: only its date tells.
    @Test func aNewDateAloneIsAChange() async throws {
        let model = model()
        let url = try song("Same length")
        model.open(url)
        await model.loading?.value

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)],
                                              ofItemAtPath: url.path)
        model.togglePlay()
        #expect(model.state == .analysing(0))
    }

    @Test func anUnchangedSongIsNotReadAgain() async throws {
        let model = model()
        model.open(try song("Untouched"))
        await model.loading?.value
        let player = model.player

        for _ in 1...3 {
            model.togglePlay()
            #expect(model.player?.isPlaying == true)
            model.togglePlay()
        }
        #expect(model.askToExport())
        #expect(model.player === player)
        #expect(model.notice == nil)
    }

    /// Only starting looks at the file: pausing must always pause.
    @Test func pausingDoesNotLookAtTheFile() async throws {
        let model = model()
        model.open(try song("Playing"))
        await model.loading?.value
        model.togglePlay()

        _ = try song("Playing", seconds: 4)
        model.togglePlay()
        #expect(model.state == .ready)
        #expect(model.player?.isPlaying == false)
    }

    @Test(arguments: [false, true]) func aTitleThatWasNotTypedFollowsTheFile(cleared: Bool) async throws {
        let model = model()
        model.open(try song("Tagged", tag: "Old name"))
        await model.loading?.value
        #expect(model.settings.title == "Old name")
        // Leaving it empty, for no title, is also the user's choice.
        if cleared { model.settings.title = "" }

        _ = try song("Tagged", seconds: 4, tag: "New name")
        model.togglePlay()
        await model.loading?.value
        #expect(model.settings.title == (cleared ? "" : "New name"))
    }

    @Test(arguments: [nil, "Typed by hand", ""]) func aTypedAlbumIsKeptAndATagFollowsTheFile(typed: String?)
        async throws {
        let model = model()
        model.open(try song("Tagged", album: "Old album"))
        await model.loading?.value
        if let typed { model.settings.album = typed }

        _ = try song("Tagged", seconds: 4, album: "New album")
        model.togglePlay()
        await model.loading?.value
        #expect(model.settings.album == typed ?? "New album")

        // And again, however many times it is bounced.
        _ = try song("Tagged", seconds: 6, album: "Third album")
        model.togglePlay()
        await model.loading?.value
        #expect(model.settings.album == typed ?? "Third album")
    }

    @Test(arguments: [false, true]) func anAlbumTheFileGainsTakesTheRememberedOnesPlace(typedForThisSong: Bool)
        async throws {
        let model = model()
        model.settings.album = "Remembered"
        model.open(try song("Untagged"))
        await model.loading?.value
        if typedForThisSong { model.settings.album = "Typed" }

        _ = try song("Untagged", seconds: 4, album: "New album")
        model.togglePlay()
        await model.loading?.value
        #expect(model.settings.album == (typedForThisSong ? "Typed" : "New album"))

        // Without a tag once more, it is what was last typed.
        _ = try song("Untagged", seconds: 6)
        model.togglePlay()
        await model.loading?.value
        #expect(model.settings.album == (typedForThisSong ? "Typed" : "Remembered"))
    }

    /// As with a title: one typed as the file has it is the file's again.
    @Test func anAlbumPutBackAsTheFileHasItFollowsTheFile() async throws {
        let model = model()
        model.open(try song("Tagged", album: "Old album"))
        await model.loading?.value
        model.settings.album = "Old albu"
        model.settings.album = "Old album"

        _ = try song("Tagged", seconds: 4, album: "New album")
        model.togglePlay()
        await model.loading?.value
        #expect(model.settings.album == "New album")
    }

    @Test func aChangedSongIsReadAgainInsteadOfExported() async throws {
        let exports = Flag()
        let model = model(export: { _, _, _, _, _, _ in exports.set() })
        model.open(try song("Exported"))
        await model.loading?.value
        let video = folder.appending(path: "Exported.mp4")

        // Changed while the user was choosing where to save.
        #expect(model.askToExport())
        _ = try song("Exported", seconds: 4)
        model.export(to: video, ofSong: model.songNumber)
        #expect(model.exporting == nil)
        #expect(model.state == .analysing(0))
        #expect(model.notice == AppModel.listeningAgain(beforeExport: true))

        model.export(to: video, ofSong: model.songNumber)
        #expect(model.notice == AppModel.stillListening)
        await model.loading?.value
        #expect(!exports.isSet)

        model.export(to: video, ofSong: model.songNumber)
        await model.exporting?.value
        #expect(model.exportOutcome == .finished(video))
    }

    @Test func askingToExportAChangedSongReadsItAgain() async throws {
        let model = model()
        model.open(try song("Asked"))
        await model.loading?.value

        _ = try song("Asked", seconds: 4)
        #expect(!model.askToExport())
        #expect(model.notice == AppModel.listeningAgain(beforeExport: true))
        await model.loading?.value
        #expect(model.notice == AppModel.listenedAgain(beforeExport: true))
        #expect(model.askToExport())
    }

    /// As when the bounce finishes while the song is still being listened to.
    @Test func aChangeDuringAnalysisIsNoticedToo() async throws {
        let written = Flag()
        let longer = TestSong.clicks(every: 0.5, count: 8)
        let model = model { url, _ in
            let song = try await SongFile(url: url)
            if !written.set() { try longer.write(to: url) }
            return (song, busyScore(duration: song.duration))
        }
        model.open(try song("Still writing"))
        await model.loading?.value
        model.togglePlay()
        await model.loading?.value
        #expect(model.song?.duration == 4.5)
    }

    @Test func aSongThatHasGoneSaysSo() async throws {
        let exports = Flag()
        let model = model(export: { _, _, _, _, _, _ in exports.set() })
        let url = try song("Moved")
        model.open(url)
        await model.loading?.value
        let away = folder.appending(path: "away.wav")
        try FileManager.default.moveItem(at: url, to: away)

        model.togglePlay()
        #expect(model.player?.isPlaying == false)
        #expect(model.notice == AppModel.songGone(url))
        model.dismissNotice()
        #expect(!model.askToExport())
        #expect(model.notice == AppModel.songGone(url))
        model.export(to: folder.appending(path: "Moved.mp4"), ofSong: model.songNumber)
        #expect(model.exporting == nil && !exports.isSet)
        #expect(model.state == .ready)

        // Put back as it was, it plays.
        try FileManager.default.moveItem(at: away, to: url)
        model.togglePlay()
        #expect(model.player?.isPlaying == true)
        #expect(model.notice == nil)
    }

    @Test func aChangedSongThatCannotBeReadSaysWhy() async throws {
        let model = model()
        let url = try song("Broken")
        model.open(url)
        await model.loading?.value

        try Data("not a song".utf8).write(to: url)
        model.togglePlay()
        await model.loading?.value
        #expect(model.state == .failed(message: AppModel.message(for: SongError.unreadable)))
        #expect(model.notice == nil)
    }

    @Test func anotherSongTakesThePlaceOfOneBeingReadAgain() async throws {
        let gate = Gate()
        let loads = Flag()
        let model = model { url, _ in
            let song = try await SongFile(url: url)
            if url.lastPathComponent == "First.wav", loads.set() { await gate.wait() }
            return (song, busyScore(duration: song.duration))
        }
        model.open(try song("First"))
        await model.loading?.value
        _ = try song("First", seconds: 4)
        model.togglePlay()
        let reading = try #require(model.loading)

        model.open(try song("Second"))
        await model.loading?.value
        await gate.open()
        await reading.value
        #expect(model.song?.url.lastPathComponent == "Second.wav")
        #expect(model.settings.title == "Second")
        #expect(model.notice == nil)
    }

    @Test func theScreenMaySleepOnceASongIsPutAsideOrExported() async throws {
        let model = model()
        model.open(try song("Watched"))
        await model.loading?.value
        model.togglePlay()
        #expect(wakes.held == 1)

        model.open(try song("Next"))
        #expect(wakes.held == 0)
        await model.loading?.value
        model.togglePlay()
        #expect(wakes.held == 1)

        model.export(to: folder.appending(path: "Next.mp4"), ofSong: model.songNumber)
        #expect(wakes.held == 0)
        #expect(wakes.begun == 2)
        await model.exporting?.value
    }

    @Test(arguments: [(-5.0, 0.3, 0.0, 0.0, 1), (50.0, 4.0, 1.0, 1.0, 10)])
    func rememberedValuesAreKeptInRange(stored: Double, linger: Double, detail: Double, volume: Double, waves: Int) {
        for key in ["linger", "noteDetail", "volume", "waveCount"] {
            defaults.set(stored, forKey: key)
        }
        let model = model()
        #expect(model.settings.linger == linger)
        #expect(model.settings.noteDetail == detail)
        #expect(model.volume == Float(volume))
        #expect(model.settings.waveCount == waves)
    }

    /// The faint name on the water is gone, and so is the choice of how strongly it showed.
    @Test func anOldNameStrengthIsIgnored() {
        defaults.set(0.8, forKey: "artistStrength")

        #expect(model().settings == SceneSettings())
    }

    /// With credits the picture runs on 5 s longer, so it is worked out again, and the player told, only when
    /// there come to be some or none.
    @Test func creditsChangeTheLength() async throws {
        let model = model()
        model.open(try song("Credited"))
        await model.loading?.value
        /// Where the player stops, which is where the picture ends.
        func end() -> Double {
            model.seek(to: .infinity)
            return model.player?.time ?? 0
        }
        model.settings.artist = "Night Ferry"
        model.settings.album = "Tides"
        model.settings.link = "soundcloud.com/night-ferry"
        // The title alone had made it long already.
        #expect(model.rebuilding == nil)
        let (number, frames, long) = (model.directorNumber, try #require(model.director?.frameCount), end())

        model.settings.title = ""
        model.settings.artist = ""
        model.settings.album = ""
        // There is still one.
        #expect(model.rebuilding == nil)
        model.settings.link = ""
        await model.rebuilding?.value
        #expect(model.directorNumber == number + 1)
        #expect(model.director?.frameCount == frames - 5 * 60)
        #expect(end() == long - 5)

        model.settings.link = "soundcloud.com/night-ferry"
        await model.rebuilding?.value
        #expect(model.directorNumber == number + 2)
        #expect(model.director?.frameCount == frames)
        #expect(end() == long)

        // Another name, or another number of waves, needs no new one.
        model.settings.link = "soundcloud.com/another-ferry"
        model.settings.title = "Renamed"
        model.settings.waveCount = 2
        await model.rebuilding?.value
        #expect(model.directorNumber == number + 2)
    }

    @Test func noteDetailChangesThePicture() async throws {
        let model = model()
        model.open(try song("Detailed"))
        await model.loading?.value
        let first = model.directorNumber

        model.settings.noteDetail = 0.9
        await model.rebuilding?.value
        #expect(model.directorNumber == first + 1)
        #expect(model.director != nil)
    }

    /// A slider being dragged must not work out the picture again for every step of it.
    @Test func settingsChangeThePictureOnceTheyRest() async throws {
        let model = model()
        model.open(try song("Sliding"))
        await model.loading?.value
        let first = model.directorNumber

        model.settings.artist = "Night Ferry"
        #expect(model.rebuilding == nil)

        for step in 1...10 { model.settings.linger = 1 + Double(step) / 10 }
        #expect(model.directorNumber == first)
        await model.rebuilding?.value
        #expect(model.directorNumber == first + 1)
        #expect(model.state == .ready)
    }

    @Test func suggestsAFileNameTheDiskCanHold() {
        #expect(AppModel.videoName(for: "Slow Meridian") == "Slow Meridian.mp4")
        #expect(AppModel.videoName(for: " AC/DC: live\n\u{0} ") == "AC DC  live.mp4")
        #expect(AppModel.videoName(for: "..hidden") == "hidden.mp4")
        #expect(AppModel.videoName(for: " /: ") == "Untitled.mp4")
        let long = AppModel.videoName(for: String(repeating: "é", count: 300))
        #expect(long.utf8.count <= 255 && long.hasSuffix(".mp4"))
    }

    @Test func saysHowLongIsLeft() {
        #expect(AppModel.timeLeft(after: 10, at: 0.5) == "About 10 seconds left")
        #expect(AppModel.timeLeft(after: 60, at: 0.25) == "About 3 minutes left")
        #expect(AppModel.timeLeft(after: 30, at: 0.33) == "About 1 minute left")
        #expect(AppModel.timeLeft(after: 100, at: 0.97) == "A few seconds left")
        // Too early to tell.
        #expect(AppModel.timeLeft(after: 0.5, at: 0.2) == nil)
        #expect(AppModel.timeLeft(after: 10, at: 0) == nil)
    }

    // MARK: -

    /// One with no sound and a short wait, which finds a busy score in any song it is given.
    private func model(
        load: @escaping AppModel.Load = { url, _ in
            let song = try await SongFile(url: url)
            return (song, busyScore(duration: song.duration))
        },
        export: @escaping AppModel.Export = { _, _, _, _, _, _ in }
    ) -> AppModel {
        AppModel(defaults: defaults, load: load, export: export,
                 makePlayer: { [wakes] _, director in
                     LivePlayer(director: director, output: FakeOutput(), keepAwake: wakes.hold)
                 },
                 settleTime: .milliseconds(20))
    }

    /// Writes a song, over any there was. `tag` is a title tag inside the file, and `album` an album tag.
    private func song(_ name: String, seconds: Double = 2, tag: String? = nil, album: String? = nil) throws -> URL {
        let url = folder.appending(path: "\(name).wav")
        try TestSong.clicks(every: 0.5, count: Int(seconds * 2)).write(to: url)
        func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
        var entries = Data()
        for case let (entry, text?) in [("INAM", tag), ("IPRD", album)] {
            var bytes = Data(text.utf8) + [0]
            let size = bytes.count
            if size % 2 == 1 { bytes.append(0) }
            entries += Data(entry.utf8) + number(size) + bytes
        }
        guard !entries.isEmpty else { return url }
        var wav = try Data(contentsOf: url)
        wav += Data("LIST".utf8) + number(4 + entries.count) + Data("INFO".utf8) + entries
        wav.replaceSubrange(4..<8, with: number(wav.count - 8))
        try wav.write(to: url)
        return url
    }

    private func until(_ isTrue: () -> Bool) async throws {
        for _ in 0..<5_000 {
            if isTrue() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("It did not happen within 10 s")
        throw CancellationError()
    }
}

/// Holds up whatever waits at it until opened.
private actor Gate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

private final class Flag: Sendable {
    private let value = Mutex(false)

    var isSet: Bool { value.withLock { $0 } }

    /// Returns what it was before.
    @discardableResult func set() -> Bool {
        value.withLock { value in
            defer { value = true }
            return value
        }
    }
}
