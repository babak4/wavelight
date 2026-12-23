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
        first.settings.fontName = "Michroma-Regular"
        first.settings.artistStrength = 0.8
        first.settings.linger = 2.5
        first.settings.noteDetail = 0.2
        first.volume = 0.25
        first.exportSize = .uhd

        let next = model()
        #expect(next.settings == SceneSettings(artist: "Night Ferry", fontName: "Michroma-Regular",
                                               artistStrength: 0.8, linger: 2.5, noteDetail: 0.2))
        #expect(next.volume == 0.25)
        #expect(next.exportSize == .uhd)
        #expect(next.recentSongs.map(\.lastPathComponent) == ["First song.wav"])

        next.open(try song("Second song"))
        await next.loading?.value
        #expect(next.settings.title == "Second song")
        #expect(next.settings.artist == "Night Ferry")
        #expect(next.player?.volume == 0.25)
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

    @Test func saysPerCent() {
        #expect(AppModel.perCent(0) == "0 per cent")
        #expect(AppModel.perCent(0.55) == "55 per cent")
        // A volume is kept less exactly than it is shown.
        #expect(AppModel.perCent(Double(Float(0.7))) == "70 per cent")
        #expect(AppModel.perCent(1) == "100 per cent")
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

    @Test(arguments: [(-5.0, 0.1, 0.3, 0.0, 0.0), (50.0, 1.0, 4.0, 1.0, 1.0)])
    func rememberedValuesAreKeptInRange(
        stored: Double, strength: Double, linger: Double, detail: Double, volume: Double
    ) {
        for key in ["artistStrength", "linger", "noteDetail", "volume"] {
            defaults.set(stored, forKey: key)
        }
        let model = model()
        #expect(model.settings.artistStrength == strength)
        #expect(model.settings.linger == linger)
        #expect(model.settings.noteDetail == detail)
        #expect(model.volume == Float(volume))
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
        model.settings.artistStrength = 0.9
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
                 makePlayer: { _, director in LivePlayer(director: director, output: FakeOutput()) },
                 settleTime: .milliseconds(20))
    }

    private func song(_ name: String, seconds: Double = 2) throws -> URL {
        let url = folder.appending(path: "\(name).wav")
        try TestSong.clicks(every: 0.5, count: Int(seconds * 2)).write(to: url)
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
