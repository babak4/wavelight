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
    /// and each change to a setting that alters the whole picture.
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

    /// Everything but the title is remembered.
    public var settings: SceneSettings {
        didSet {
            remember()
            // The rest only change the lettering, which the picture takes up as it is drawn.
            if settings.linger != oldValue.linger || settings.noteDetail != oldValue.noteDetail { rebuildSoon() }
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
    // Internal so that tests can wait for them.
    @ObservationIgnored private(set) var loading: Task<Void, Never>?
    @ObservationIgnored private(set) var rebuilding: Task<Void, Never>?
    @ObservationIgnored private(set) var exporting: Task<Void, Never>?
    /// Tell the progress of one song or export from that of the one before.
    @ObservationIgnored private var songNumber = 0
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
        settings.fontName = defaults.string(forKey: "fontName") ?? settings.fontName
        settings.artistStrength = number("artistStrength", in: Self.artistStrengthRange) ?? settings.artistStrength
        settings.linger = number("linger", in: Self.lingerRange) ?? settings.linger
        settings.noteDetail = number("noteDetail", in: 0...1) ?? settings.noteDetail
        self.settings = settings
        volume = Float(number("volume", in: 0...1) ?? 1)
        exportSize = defaults.string(forKey: "exportSize") == "uhd" ? .uhd : .hd
        recentSongs = (defaults.stringArray(forKey: "recentSongs") ?? []).map { URL(filePath: $0) }
    }

    // MARK: - Songs

    /// Opens a song in place of the one before, unless a video is being made.
    public func open(_ url: URL) {
        if case .exporting = state {
            notice = "Wavelight is exporting a video. Open the song again when it has finished, or cancel the export."
            return
        }
        let type = UTType(filenameExtension: url.pathExtension)
        guard url.isFileURL, let type, Self.songTypes.contains(where: type.conforms) else {
            notice = "Wavelight cannot open “\(url.lastPathComponent)”. It opens MP3, WAV, AIFF and M4A files."
            return
        }

        loading?.cancel()
        rebuilding?.cancel()
        player?.pause()
        (song, score, player, director) = (nil, nil, nil, nil)
        (notice, exportOutcome, pictureProblem) = (nil, nil, nil)
        settings.title = ""
        songNumber += 1
        state = .analysing(0)

        loading = Task { [load, number = songNumber] in
            do {
                let (song, score) = try await load(url) { done in
                    Task { @MainActor in self.analysed(done, of: number) }
                }
                guard number == songNumber else { return }
                try show(song, score)
                remember(recent: url)
            } catch {
                guard number == songNumber else { return }
                log.error("Opening failed: \(error)")
                recentSongs.removeAll { $0.path == url.path }
                defaults.set(recentSongs.map(\.path), forKey: "recentSongs")
                state = .failed(message: Self.message(for: error))
            }
        }
    }

    public func clearRecentSongs() {
        recentSongs = []
        defaults.removeObject(forKey: "recentSongs")
    }

    private func analysed(_ done: Double, of number: Int) {
        // Reports may arrive late, or out of order.
        guard number == songNumber, case .analysing(let before) = state, done > before else { return }
        state = .analysing(done)
    }

    private func show(_ song: SongFile, _ score: Score) throws {
        settings.title = song.title
        let director = SceneDirector(score: score, settings: settings)
        let player = try makePlayer(song, director)
        player.volume = volume
        (self.song, self.score, self.player, self.director) = (song, score, player, director)
        directorNumber += 1
        state = .ready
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
        if player.isPlaying { player.pause() } else { player.play() }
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
        let problem = failed ? "The picture could not be drawn properly. Closing other apps may help." : nil
        if pictureProblem != problem { pictureProblem = problem }
    }

    // MARK: - Settings

    private func remember() {
        defaults.set(settings.artist, forKey: "artist")
        defaults.set(settings.fontName, forKey: "fontName")
        defaults.set(settings.artistStrength, forKey: "artistStrength")
        defaults.set(settings.linger, forKey: "linger")
        defaults.set(settings.noteDetail, forKey: "noteDetail")
    }

    /// Works the picture out again from the same score, once the setting stops changing.
    private func rebuildSoon() {
        guard score != nil else { return }
        rebuilding?.cancel()
        rebuilding = Task {
            try? await Task.sleep(for: settleTime)
            guard !Task.isCancelled, let score else { return }
            director = SceneDirector(score: score, settings: settings)
            directorNumber += 1
        }
    }

    // MARK: - Export

    /// Makes a video of the song, with playing paused meanwhile.
    public func export(to destination: URL) {
        guard state == .ready, let song, let score else { return }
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

    // MARK: - Words

    /// What happened and what to do about it, for the user to read.
    public static func message(for error: any Error) -> String {
        switch error {
        case SongError.unreadable:
            "This file could not be read. It may be damaged or missing, so try another copy of the song. "
                + "Wavelight opens MP3, WAV, AIFF and M4A files."
        case SongError.protected:
            "This song is copy-protected, so Wavelight cannot read it. Open a copy without protection."
        case SongError.silent:
            "This song is silent, so there is nothing to show. Check that you chose the right file."
        case SongError.tooShort:
            "This song is shorter than one second. Open a longer one."
        case ExportError.notEnoughSpace(let needed):
            "There is not enough room on the disk for the video, which needs about "
                + "\(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)). "
                + "Free some space, or save it to another disk."
        case ExportError.failed(let reason):
            "\(reason) Try exporting again, or save the video somewhere else."
        default:
            "Something went wrong with this song. Try opening it again."
        }
    }

    /// The name to suggest for the video of a song.
    public static func videoName(for title: String) -> String {
        let kept = title.unicodeScalars.map { scalar in
            scalar == "/" || scalar == ":" || scalar.properties.generalCategory == .control ? " " : String(scalar)
        }.joined()
        // A leading dot would hide the file.
        var name = String(kept.trimmingCharacters(in: .whitespaces).drop { $0 == "." || $0 == " " })
        // Names may have 255 bytes, and the system wants some of those while saving.
        while name.utf8.count > 200 { name.removeLast() }
        return (name.isEmpty ? "Untitled" : name) + ".mp4"
    }

    /// Nil until there is enough to go on.
    static func timeLeft(after elapsed: Double, at done: Double) -> String? {
        guard elapsed >= 2, done > 0 else { return nil }
        let seconds = elapsed * (1 - done) / done
        if seconds < 10 { return "A few seconds left" }
        if seconds < 55 { return "About \(Int((seconds / 5).rounded()) * 5) seconds left" }
        let minutes = Int((seconds / 60).rounded())
        func count(_ number: Int, _ unit: String) -> String { "\(number) \(unit)\(number == 1 ? "" : "s")" }
        if minutes < 60 { return "About \(count(minutes, "minute")) left" }
        return "About \(count(minutes / 60, "hour")) \(count(minutes % 60, "minute")) left"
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
