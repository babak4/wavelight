import Foundation
import Observation
import WaveAnalysis
import WaveCore

/// Plays a song, and says which picture belongs to what is being heard.
@MainActor @Observable public final class LivePlayer {
    /// Turns false by itself at the end of the picture, some seconds after the song, or if there is nothing to play
    /// through.
    public private(set) var isPlaying = false {
        // Only here, so that every way of starting and stopping is covered.
        didSet {
            if isPlaying != oldValue { awake = isPlaying ? keepAwake() : nil }
        }
    }
    /// 0...1. Exported videos keep the song's own level.
    public var volume: Float = 1 {
        didSet { output.setVolume(volume) }
    }

    /// Why the song is not playing, for the user to read, if the sound failed or there is no output device. It goes
    /// once the song plays again.
    public private(set) var problem: String?

    /// Where the sound last started, or where it now stands still.
    private var position = 0.0
    /// The latest time given out since then.
    @ObservationIgnored private var latest = 0.0
    @ObservationIgnored private let output: any SoundOutput
    /// Kept while playing: letting it go, as going away does too, lets the screen sleep again.
    @ObservationIgnored private var awake: AnyObject?
    @ObservationIgnored private let keepAwake: @MainActor () -> AnyObject
    private var frameCount: Int
    private var end: Double { Double(frameCount) / Double(framesPerSecond) }

    /// Throws a `SongError` if the song can no longer be read.
    public convenience init(song: SongFile, director: SceneDirector) throws {
        _ = try SongReader(url: song.url, channels: 2)
        self.init(director: director, output: EngineOutput(song: song.url))
    }

    /// - Parameter keepAwake: Returns what keeps the screen on for as long as it is kept.
    init(director: SceneDirector, output: any SoundOutput,
         keepAwake: @escaping @MainActor () -> AnyObject = { ScreenWake() }) {
        frameCount = director.frameCount
        self.output = output
        self.keepAwake = keepAwake
        output.report = { [weak self] in self?.respond(to: $0) }
    }

    /// Goes on from where it was paused, or from the beginning after the end.
    public func play() {
        guard !isPlaying else { return }
        if position >= end { position = 0 }
        isPlaying = true
        start()
    }

    public func pause() { stop(at: time) }

    /// Goes to a song time, and keeps playing if it was.
    public func seek(to time: Double) {
        position = min(max(time, 0), end)
        guard isPlaying else { return }
        if position < end { start() } else { stop(at: end) }
    }

    /// Takes up the length of another director of the same song, and goes on from the same time, or from the end if
    /// that is now sooner.
    public func follow(_ director: SceneDirector) {
        // Starting the sound again leaves a gap in it, so not for nothing.
        guard director.frameCount != frameCount else { return }
        // Read before the end moves.
        let now = time
        frameCount = director.frameCount
        seek(to: now)
    }

    /// The song time being heard now. It runs on past the end of the song while the picture fades.
    ///
    /// It changes all the time, which observation does not notice: ask for it whenever a picture is drawn.
    public var time: Double {
        guard isPlaying else { return position }
        // The output's delay may change, which must not take the picture back.
        latest = min(max(latest, position + output.played - output.delay), end)
        return latest
    }

    /// The frame to have on the screen now, for `SceneRenderer.move(to:)`.
    public func frameToShow() -> Int {
        // The start of a frame must not count as the one before because of rounding.
        min(Int(time * Double(framesPerSecond) + 1e-6), frameCount - 1)
    }

    private func start() {
        latest = position
        output.start(from: position, to: end)
    }

    private func stop(at time: Double) {
        position = time
        guard isPlaying else { return }
        isPlaying = false
        output.stop()
    }

    private func respond(to event: SoundEvent) {
        guard isPlaying else { return }
        switch event {
        case .began: problem = nil
        case .ended: stop(at: end)
        case .changed: seek(to: time)
        case .failed(let reason):
            pause()
            problem = reason
        }
    }
}

// MARK: - The screen

/// Keeps the display from dimming and sleeping, and so the Mac from idle sleep, for as long as it lives.
final class ScreenWake {
    private let activity: any NSObjectProtocol

    init(reason: String = "Playing a song") {
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled], reason: reason)
    }

    deinit { ProcessInfo.processInfo.endActivity(activity) }
}

// MARK: - Sound

enum SoundEvent: Equatable, Sendable {
    /// The sound has started.
    case began
    /// Everything up to the end has been heard.
    case ended
    /// The sound was cut off, by a change of device for example, and must be started again.
    case changed
    /// There is no way to play it. The reason is for the user to read.
    case failed(String)
}

/// Something that plays a song, and is the clock for it. Tests have one with a clock that they set.
protocol SoundOutput: AnyObject, Sendable {
    /// Seconds of sound that have left the Mac since `start`, counting on in silence after the song.
    var played: Double { get }
    /// Seconds from then until it is heard.
    var delay: Double { get }
    /// Told only of what concerns the latest `start`, and nothing after `stop`. Set it before either.
    var report: (@MainActor @Sendable (SoundEvent) -> Void)? { get set }

    /// Plays from a song time to another, in place of anything playing, with silence after the song. It returns at
    /// once.
    @MainActor func start(from position: Double, to end: Double)
    @MainActor func stop()
    @MainActor func setVolume(_ volume: Float)
}
