import Foundation
import Observation
import OSLog
import UniformTypeIdentifiers
import WaveAnalysis
import WaveCore

/// What the window is doing.
public enum SessionState: Equatable, Sendable {
    /// There is no song yet.
    case empty
    /// Reading a song and working out its score, from 0 to 1.
    case analysing(Double)
    /// There is a song to play.
    case ready
    /// Making a video of it, from 0 to 1.
    case exporting(Double)
    /// The song could not be opened. The message is for the user to read.
    case failed(message: String)
}

/// How the last export ended, unless it was cancelled.
public enum ExportOutcome: Equatable, Sendable {
    case finished(URL)
    case failed(String)
}

/// The rules of the app: which song is open, what may be done with it, and what is remembered.
@MainActor @Observable public final class AppModel {
    /// Reads a song and works out its score, saying how far it has got.
    public typealias Load = @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> (SongFile, Score)
    /// Makes a video, as `Exporter.export` does.
    public typealias Export = @Sendable (
        SongFile, Score, SceneSettings, VideoSize, URL, @escaping @Sendable (Double) -> Void
    ) async throws -> Void

    public static let lingerRange = 0.3...4.0
    public static let artistStrengthRange = 0.1...1.0
    /// The kinds of file that can be opened.
    public static let songTypes: [UTType] = [.mp3, .wav, .aiff, .mpeg4Audio, .appleProtectedMPEG4Audio]
    private static let mostRecentSongs = 10

    public private(set) var state = SessionState.empty
    public private(set) var song: SongFile?
    public private(set) var player: LivePlayer?
    /// What the picture is made from. A new one takes its place, and `directorNumber` goes up, with each new song
    /// and each change to a setting that alters the whole picture or its length.
    public private(set) var director: SceneDirector?
    public private(set) var directorNumber = 0
    /// Why something the user asked for was not done.
    public private(set) var notice: String?
    /// What is wrong with the live picture, while something is.
    public private(set) var pictureProblem: String?
    public private(set) var exportOutcome: ExportOutcome?
    /// How long the export has to go, once that can be told.
    public private(set) var timeLeft: String?
    /// The newest first.
    public private(set) var recentSongs: [URL]

    /// Everything but the title is remembered. Of the album only what was typed is: a file's own is that song's alone.
    public var settings: SceneSettings {
        didSet {
            if !isFillingIn, settings.album != oldValue.album { (typedAlbum, albumWasTyped) = (settings.album, true) }
            remember()
            // Whether there are credits settles how long the picture is. The rest only change the lettering and the
            // waves, which the picture takes up as it is drawn.
            if settings.linger != oldValue.linger || settings.noteDetail != oldValue.noteDetail
                || SceneDirector.tail(for: settings) != SceneDirector.tail(for: oldValue) { rebuildSoon() }
        }
    }

    public var volume: Float {
        didSet {
            player?.volume = volume
            defaults.set(volume, forKey: "volume")
        }
    }

    public var exportSize: VideoSize {
        didSet { defaults.set(exportSize == .uhd ? "uhd" : "hd", forKey: "exportSize") }
    }

    public var quitNeedsConfirmation: Bool {
        if case .exporting = state { true } else { false }
    }

    private var score: Score?
    /// The album as the user last typed it.
    @ObservationIgnored private var typedAlbum: String
    /// Whether the album was typed for this song, and so is not to give way to the file's.
    @ObservationIgnored private var albumWasTyped = false
    /// Set while the app puts an album there itself.
    @ObservationIgnored private var isFillingIn = false
    /// The song's file as it was when it was last read.
    @ObservationIgnored private var stamp: FileStamp?
    /// Goes up with each reading, the same song again included, so that only the latest is taken up.
    @ObservationIgnored private var loadNumber = 0
    // Internal so that tests can wait for them.
    @ObservationIgnored private(set) var loading: Task<Void, Never>?
    @ObservationIgnored private(set) var rebuilding: Task<Void, Never>?
    @ObservationIgnored private(set) var exporting: Task<Void, Never>?
    /// Goes up with each song opened, so that what was asked about one is not done to another.
    @ObservationIgnored public private(set) var songNumber = 0
    /// Tells the progress of one export from that of the one before.
    @ObservationIgnored private var exportNumber = 0

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let load: Load
    @ObservationIgnored private let makeVideo: Export
    @ObservationIgnored private let makePlayer: @MainActor (SongFile, SceneDirector) throws -> LivePlayer
    /// How long a setting must rest before the picture is worked out again.
    @ObservationIgnored private let settleTime: Duration

    public convenience init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, load: AppModel.analyse, export: AppModel.encode,
                  makePlayer: { try LivePlayer(song: $0, director: $1) }, settleTime: .milliseconds(150))
    }

    /// Tests stand in for the slow parts and the sound.
    init(defaults: UserDefaults, load: @escaping Load, export: @escaping Export,
         makePlayer: @escaping @MainActor (SongFile, SceneDirector) throws -> LivePlayer, settleTime: Duration) {
        self.defaults = defaults
        self.load = load
        makeVideo = export
        self.makePlayer = makePlayer
        self.settleTime = settleTime

        var settings = SceneSettings()
        func number(_ key: String, in range: ClosedRange<Double>) -> Double? {
            (defaults.object(forKey: key) as? Double).map { min(max($0, range.lowerBound), range.upperBound) }
        }
        settings.artist = defaults.string(forKey: "artist") ?? settings.artist
        typedAlbum = defaults.string(forKey: "album") ?? settings.album
        settings.album = typedAlbum
        settings.link = defaults.string(forKey: "link") ?? settings.link
        settings.fontName = defaults.string(forKey: "fontName") ?? settings.fontName
        settings.artistStrength = number("artistStrength", in: Self.artistStrengthRange) ?? settings.artistStrength
        settings.linger = number("linger", in: Self.lingerRange) ?? settings.linger
        settings.noteDetail = number("noteDetail", in: 0...1) ?? settings.noteDetail
        let waves = SceneSettings.waveCounts
        settings.waveCount = (defaults.object(forKey: "waveCount") as? Int)
            .map { min(max($0, waves.lowerBound), waves.upperBound) } ?? settings.waveCount
        self.settings = settings
        volume = Float(number("volume", in: 0...1) ?? 1)
        exportSize = defaults.string(forKey: "exportSize") == "uhd" ? .uhd : .hd
        recentSongs = (defaults.stringArray(forKey: "recentSongs") ?? []).map { URL(filePath: $0) }
    }

    // MARK: - Songs

    /// Opens a song in place of the one before, unless a video is being made.
    public func open(_ url: URL) {
        if case .exporting = state {
            notice = Self.openWhileExporting
            return
        }
        let type = UTType(filenameExtension: url.pathExtension)
        guard url.isFileURL, let type, Self.songTypes.contains(where: type.conforms) else {
            notice = Self.cannotOpen(url)
            return
        }

        (notice, exportOutcome) = (nil, nil)
        settings.title = ""
        albumWasTyped = false
        fillIn(album: nil)
        songNumber += 1
        read(url)
    }

    /// Takes a song in from its file.
    ///
    /// - Parameter title: A title of the user's, to keep in place of the file's.
    private func read(_ url: URL, keeping title: String? = nil) {
        loading?.cancel()
        rebuilding?.cancel()
        player?.pause()
        (song, score, player, director) = (nil, nil, nil, nil)
        pictureProblem = nil
        state = .analysing(0)
        // Taken before reading, so that a change made while it is being read is noticed too.
        stamp = FileStamp(of: url)
        loadNumber += 1

        loading = Task { [load, number = loadNumber] in
            do {
                let (song, score) = try await load(url) { done in
                    Task { @MainActor in self.analysed(done, of: number) }
                }
                guard number == loadNumber else { return }
                try show(song, score, keeping: title)
                remember(recent: url)
            } catch {
                guard number == loadNumber else { return }
                // It stays among the recent songs, as its disk may only be away for now.
                log.error("Opening failed: \(error)")
                state = .failed(message: Self.message(for: error))
                // There is nothing left to wait for.
                let waiting = [Self.stillListening, Self.listeningAgain(beforeExport: false),
                               Self.listeningAgain(beforeExport: true)]
                if let notice, waiting.contains(notice) { self.notice = nil }
            }
        }
    }

    /// Whether the song's file is still as it was read, so that the picture belongs to the sound. A musician may
    /// well bounce the mix again to the same place: the song is then read again. If the file has changed or gone,
    /// says so.
    private func songIsAsRead(beforeExport: Bool) -> Bool {
        guard let song else { return false }
        guard let now = FileStamp(of: song.url) else {
            notice = Self.songGone(song.url)
            return false
        }
        guard now == stamp else {
            notice = Self.listeningAgain(beforeExport: beforeExport)
            // One typed as the file had it is the file's again, as with a title.
            if settings.album == song.album { albumWasTyped = false }
            read(song.url, keeping: settings.title == song.title ? nil : settings.title)
            return false
        }
        // It is back, if it had gone.
        if notice == Self.songGone(song.url) { notice = nil }
        return true
    }

    public func clearRecentSongs() {
        recentSongs = []
        defaults.removeObject(forKey: "recentSongs")
    }

    private func analysed(_ done: Double, of number: Int) {
        // Reports may arrive late, or out of order.
        guard number == loadNumber, case .analysing(let before) = state, done > before else { return }
        state = .analysing(done)
    }

    private func show(_ song: SongFile, _ score: Score, keeping title: String?) throws {
        settings.title = title ?? song.title
        if !albumWasTyped { fillIn(album: song.album) }
        let director = SceneDirector(score: score, settings: settings)
        let player = try makePlayer(song, director)
        player.volume = volume
        (self.song, self.score, self.player, self.director) = (song, score, player, director)
        directorNumber += 1
        state = .ready
        switch notice {
        case Self.stillListening: notice = nil
        case Self.listeningAgain(beforeExport: false): notice = Self.listenedAgain(beforeExport: false)
        case Self.listeningAgain(beforeExport: true): notice = Self.listenedAgain(beforeExport: true)
        default: break
        }
    }

    /// Shows a file's album, or failing that the one last typed. Neither counts as typing it.
    private func fillIn(album: String?) {
        isFillingIn = true
        settings.album = album ?? typedAlbum
        isFillingIn = false
    }

    private func remember(recent url: URL) {
        recentSongs.removeAll { $0.path == url.path }
        recentSongs.insert(URL(filePath: url.path), at: 0)
        recentSongs = Array(recentSongs.prefix(Self.mostRecentSongs))
        defaults.set(recentSongs.map(\.path), forKey: "recentSongs")
    }

    // MARK: - Playing

    public func togglePlay() {
        guard state == .ready, let player else { return }
        if player.isPlaying {
            player.pause()
        } else if songIsAsRead(beforeExport: false) {
            // What was said of an earlier change has been acted on.
            if notice == Self.listenedAgain(beforeExport: false) { notice = nil }
            player.play()
        }
    }

    public func seek(to time: Double) {
        guard state == .ready else { return }
        player?.seek(to: time)
    }

    public func skip(by seconds: Double) {
        seek(to: (player?.time ?? 0) + seconds)
    }

    /// Told by whatever draws the live picture.
    public func pictureFailed(_ failed: Bool) {
        let problem = failed ? Self.pictureTrouble : nil
        if pictureProblem != problem { pictureProblem = problem }
    }

    // MARK: - Settings

    private func remember() {
        defaults.set(settings.artist, forKey: "artist")
        defaults.set(typedAlbum, forKey: "album")
        defaults.set(settings.link, forKey: "link")
        defaults.set(settings.fontName, forKey: "fontName")
        defaults.set(settings.artistStrength, forKey: "artistStrength")
        defaults.set(settings.linger, forKey: "linger")
        defaults.set(settings.noteDetail, forKey: "noteDetail")
        defaults.set(settings.waveCount, forKey: "waveCount")
    }

    /// Works the picture out again from the same score, once the setting stops changing.
    private func rebuildSoon() {
        guard score != nil else { return }
        rebuilding?.cancel()
        rebuilding = Task {
            try? await Task.sleep(for: settleTime)
            guard !Task.isCancelled, let score else { return }
            let director = SceneDirector(score: score, settings: settings)
            self.director = director
            directorNumber += 1
            // Or the sound would stop at another time than the picture.
            player?.follow(director)
        }
    }

    // MARK: - Export

    /// Whether there is a video to be asked for. If there is, how the last one ended is forgotten; if not, says why.
    public func askToExport() -> Bool {
        switch state {
        case .ready:
            (notice, exportOutcome) = (nil, nil)
            return songIsAsRead(beforeExport: true)
        case .empty, .failed: notice = Self.noSongToExport
        case .analysing: notice = Self.stillListening
        case .exporting: notice = Self.alreadyExporting
        }
        return false
    }

    /// Makes a video of the song, with playing paused meanwhile. `number` is the `songNumber` there was when the
    /// user began to choose where to save: if another song has been opened since, nothing is written.
    public func export(to destination: URL, ofSong number: Int) {
        guard number == songNumber else {
            notice = Self.songChanged
            return
        }
        if case .analysing = state {
            notice = Self.stillListening
            return
        }
        guard state == .ready, songIsAsRead(beforeExport: true), let song, let score else { return }
        player?.pause()
        exportNumber += 1
        (notice, exportOutcome, timeLeft) = (nil, nil, nil)
        state = .exporting(0)

        let started = ContinuousClock.now
        exporting = Task { [makeVideo, settings, size = exportSize, number = exportNumber] in
            do {
                try await makeVideo(song, score, settings, size, destination) { done in
                    Task { @MainActor in self.exported(done, of: number, since: started) }
                }
                exportOutcome = .finished(destination)
            } catch is CancellationError {
                // Nothing to say: the user asked for it.
            } catch {
                log.error("Exporting failed: \(error)")
                exportOutcome = .failed(Self.message(for: error))
            }
            (notice, timeLeft) = (nil, nil)
            state = .ready
        }
    }

    public func cancelExport() {
        exporting?.cancel()
    }

    /// Cancels, and returns once the unfinished file has gone, for quitting.
    public func stopExportAndWait() async {
        cancelExport()
        await exporting?.value
    }

    public func dismissExportOutcome() {
        exportOutcome = nil
    }

    public func dismissNotice() {
        notice = nil
    }

    private func exported(_ done: Double, of number: Int, since started: ContinuousClock.Instant) {
        guard number == exportNumber, case .exporting(let before) = state, done > before else { return }
        state = .exporting(done)
        timeLeft = Self.timeLeft(after: (ContinuousClock.now - started) / .seconds(1), at: done)
    }

    // MARK: - The slow parts

    private static let analyse: Load = { url, progress in
        let song = try await SongFile(url: url)
        return (song, try await SongAnalyser().analyse(song, progress: progress))
    }

    private static let encode: Export = { song, score, settings, size, destination, progress in
        try await Exporter().export(song: song, score: score, settings: settings, size: size, to: destination,
                                    progress: progress)
    }
}

private let log = Logger(subsystem: "Wavelight", category: "Session")

/// What tells one version of a file from the next.
private struct FileStamp: Equatable {
    private let size: Int
    private let modified: Date

    /// Nil if the file is not there.
    init?(of url: URL) {
        // Of what a link leads to, and asked afresh each time: a URL remembers what it was told.
        let path = url.resolvingSymlinksInPath().path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? Int, let modified = attributes[.modificationDate] as? Date
        else { return nil }
        self.size = size
        self.modified = modified
    }
}
