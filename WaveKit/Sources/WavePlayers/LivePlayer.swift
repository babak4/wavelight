@preconcurrency import AVFoundation
import Accelerate
import CoreAudio
import OSLog
import Observation
import Synchronization
import WaveAnalysis
import WaveCore

/// Plays a song, and says which picture belongs to what is being heard.
@MainActor @Observable public final class LivePlayer {
    /// Turns false by itself once the picture has faded, 3 s after the song, or if there is nothing to play through.
    public private(set) var isPlaying = false
    /// 0...1. Exported videos keep the song's own level.
    public var volume: Float = 1 {
        didSet { output.setVolume(volume) }
    }

    /// Where the sound last started, or where it now stands still.
    private var position = 0.0
    /// The latest time given out since then.
    @ObservationIgnored private var latest = 0.0
    @ObservationIgnored private let output: any SoundOutput
    private let frameCount: Int
    private var end: Double { Double(frameCount) / Double(framesPerSecond) }

    /// Throws a `SongError` if the song can no longer be read.
    public convenience init(song: SongFile, director: SceneDirector) throws {
        _ = try SongReader(url: song.url, channels: 2)
        let end = Double(director.frameCount) / Double(framesPerSecond)
        self.init(director: director, output: EngineOutput(song: song.url, end: end))
    }

    init(director: SceneDirector, output: any SoundOutput) {
        frameCount = director.frameCount
        self.output = output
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
        output.start(from: position)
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
        case .ended: stop(at: end)
        case .changed: seek(to: time)
        case .failed: pause()
        }
    }
}

// MARK: - Sound

enum SoundEvent: Equatable, Sendable {
    /// Everything up to the end has been heard.
    case ended
    /// The sound was cut off, by a change of device for example, and must be started again.
    case changed
    /// There is no way to play it.
    case failed
}

enum SoundError: Error {
    case noDevice, notStarted, noBuffer
}

/// Something that plays a song, and is the clock for it. Tests have one with a clock that they set.
protocol SoundOutput: AnyObject, Sendable {
    /// Seconds of sound that have left the Mac since `start`, counting on while the picture fades.
    var played: Double { get }
    /// Seconds from then until it is heard.
    var delay: Double { get }
    /// Told only of what concerns the latest `start`, and nothing after `stop`. Set it before either.
    var report: (@MainActor @Sendable (SoundEvent) -> Void)? { get set }

    /// Plays from a song time, in place of anything playing. It returns at once.
    @MainActor func start(from position: Double)
    @MainActor func stop()
    @MainActor func setVolume(_ volume: Float)
}

/// Plays through the Mac's current output device.
///
/// Reading the song and starting a device can take a while, so all of that is done on a queue. Each start is a new
/// run, and whatever belongs to an older one is dropped, so quick seeks cost only the last of them.
final class EngineOutput: SoundOutput, @unchecked Sendable {
    /// In samples. The clock is brought up to date after each piece.
    private static let pieceLength = 4_800
    /// 2 s of sound, to get through moments when the Mac is busy.
    private static let mostPieces = 20
    private static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!

    private let song: URL
    private let end: Double
    private let makeEngine: @Sendable () throws -> AVAudioEngine
    private let clock = Mutex(RunClock())
    var report: (@MainActor @Sendable (SoundEvent) -> Void)?

    // Used only on the queue.
    private let queue = DispatchQueue(label: "Wavelight.sound", qos: .userInitiated)
    private var engine: AVAudioEngine?
    private var player = AVAudioPlayerNode()
    private var observer: (any NSObjectProtocol)?
    private var feed: SongFeed?
    /// Pieces given to the player that it has not finished with.
    private var waiting = 0
    /// Samples given to the player in this run.
    private var given = 0
    private var volume: Float = 1

    /// - Parameter end: The song time at which to stop. After the song there is silence.
    init(song: URL, end: Double,
         makeEngine: @escaping @Sendable () throws -> AVAudioEngine = EngineOutput.deviceEngine) {
        self.song = song
        self.end = end
        self.makeEngine = makeEngine
    }

    deinit { discardEngine() }

    var played: Double { clock.withLock { $0.played(at: mach_absolute_time()) } }
    var delay: Double { clock.withLock { $0.delay } }

    func start(from position: Double) {
        let run = newRun()
        queue.async { self.begin(run, from: position) }
    }

    func stop() {
        let run = newRun()
        queue.async {
            guard self.isCurrent(run) else { return }
            self.player.stop()
            self.engine?.pause()
            self.feed = nil
        }
    }

    func setVolume(_ volume: Float) {
        queue.async {
            self.volume = min(max(volume, 0), 1)
            self.engine?.mainMixerNode.outputVolume = self.volume
        }
    }

    /// Whether the player has as much sound waiting as it is ever given. For tests, which play faster than life.
    var isFed: Bool {
        queue.sync { feed.map { waiting == Self.mostPieces || $0.remaining == 0 } ?? false }
    }

    // MARK: Runs

    private func newRun() -> Int {
        clock.withLock { clock in
            clock = RunClock(run: clock.run + 1, delay: clock.delay)
            return clock.run
        }
    }

    private func isCurrent(_ run: Int) -> Bool { clock.withLock { $0.run == run } }

    private func tell(_ event: SoundEvent, about run: Int) {
        Task { @MainActor in
            // Something newer may have started meanwhile.
            if self.isCurrent(run) { self.report?(event) }
        }
    }

    // MARK: On the queue

    private func begin(_ run: Int, from position: Double) {
        guard isCurrent(run) else { return }
        do {
            player.stop()
            waiting = 0
            given = 0
            feed = SongFeed(reader: try SongReader(url: song, channels: 2, from: position),
                            remaining: Int(((end - position) * Self.format.sampleRate).rounded()))
            let engine = try runningEngine()
            try topUp(run)
            // The device may go at any moment, and starting the player without it is fatal.
            guard engine.isRunning else { throw SoundError.notStarted }
            player.play()
            updateClock(run)
        } catch {
            fail(run, error)
        }
    }

    private func topUp(_ run: Int) throws {
        // The last piece is not over until it has been heard. Without a device, only rendering is ever reported.
        let whenHeard: AVAudioPlayerNodeCompletionCallbackType =
            engine?.isInManualRenderingMode == true ? .dataRendered : .dataPlayedBack
        while waiting < Self.mostPieces, let piece = try feed?.next(Self.pieceLength, format: Self.format) {
            let isLast = feed?.remaining == 0
            waiting += 1
            given += Int(piece.frameLength)
            player.scheduleBuffer(piece, completionCallbackType: isLast ? whenHeard : .dataConsumed) {
                // Not on the player's own thread, where stopping it would wait for itself.
                [weak self, queue] _ in queue.async { [weak self] in self?.finishedPiece(of: run, isLast: isLast) }
            }
        }
    }

    private func finishedPiece(of run: Int, isLast: Bool) {
        // The player also calls when it stops, whether or not the piece was played.
        guard isCurrent(run), engine?.isRunning == true else { return }
        waiting -= 1
        updateClock(run)
        if isLast { return tell(.ended, about: run) }
        // Once it has run dry, the rest would sound later than its clock says.
        if feed?.remaining != 0, played * Self.format.sampleRate > Double(given) { return tell(.changed, about: run) }
        do { try topUp(run) } catch { fail(run, error) }
    }

    private func fail(_ run: Int, _ error: any Error) {
        log.error("Playing failed: \(error)")
        // The next attempt begins with a new engine, which may find another device.
        discardEngine()
        feed = nil
        tell(.failed, about: run)
    }

    private func updateClock(_ run: Int) {
        guard let engine else { return }
        // It takes a third of a millisecond to ask, so not for every picture.
        let isLive = !engine.isInManualRenderingMode
        let delay = isLive ? player.outputPresentationLatency : 0
        clock.withLock { clock in
            guard clock.run == run else { return }
            clock.delay = delay
            clock.read(player, isLive: isLive)
        }
    }

    // MARK: The engine

    private func runningEngine() throws -> AVAudioEngine {
        let engine = try self.engine ?? connectedEngine()
        if !engine.isRunning { try engine.start() }
        return engine
    }

    private func connectedEngine() throws -> AVAudioEngine {
        let engine = try makeEngine()
        player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.format)
        engine.mainMixerNode.outputVolume = volume
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self, queue, changed = ObjectIdentifier(engine)] _ in
            queue.async { [weak self] in self?.deviceChanged(for: changed) }
        }
        self.engine = engine
        return engine
    }

    /// The system has stopped the engine. A new one takes up the new device, whatever its format.
    private func deviceChanged(for changed: ObjectIdentifier) {
        guard let engine, ObjectIdentifier(engine) == changed else { return }
        let run = clock.withLock { $0.run }
        updateClock(run)
        discardEngine()
        tell(.changed, about: run)
    }

    private func discardEngine() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        player.stop()
        engine?.stop()
        engine = nil
    }

    // MARK: The device

    static let deviceEngine: @Sendable () throws -> AVAudioEngine = {
        // Without a device, connecting anything to the engine's output is fatal.
        guard hasDevice else { throw SoundError.noDevice }
        return AVAudioEngine()
    }

    static var hasDevice: Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: device))
        let system = AudioObjectID(kAudioObjectSystemObject)
        return AudioObjectGetPropertyData(system, &address, 0, nil, &size, &device) == noErr
            && device != kAudioObjectUnknown
    }
}

private let log = Logger(subsystem: "Wavelight", category: "Playback")

/// How far one run has got, worked out from the last word from the player.
private struct RunClock {
    /// If the player says nothing for longer than this, its sound has stopped.
    private static let longestSilence = 0.25

    var run = 0
    var delay = 0.0
    private var played = 0.0
    /// When that much will have left the Mac, on the clock of `mach_absolute_time`. Nil if time stands still.
    private var moment: UInt64?

    init(run: Int = 0, delay: Double = 0) {
        self.run = run
        self.delay = delay
    }

    func played(at now: UInt64) -> Double {
        guard let moment else { return played }
        // The player works a little ahead, so this can be below 0.
        let since = AVAudioTime.seconds(forHostTime: now) - AVAudioTime.seconds(forHostTime: moment)
        return max(played + min(since, Self.longestSilence), 0)
    }

    /// - Parameter isLive: Whether sound goes to a device, in real time.
    mutating func read(_ player: AVAudioPlayerNode, isLive: Bool) {
        guard let rendered = player.lastRenderTime, rendered.isSampleTimeValid,
              let time = player.playerTime(forNodeTime: rendered) else { return }
        played = Double(time.sampleTime) / time.sampleRate
        moment = isLive && rendered.isHostTimeValid ? rendered.hostTime : nil
    }
}

/// Cuts a song into pieces for the player, a little at a time, with silence after its end.
private struct SongFeed {
    /// Nil once the song is over.
    private var reader: SongReader?
    /// Samples still to come, silence included.
    private(set) var remaining: Int
    /// The last read, the two channels taking turns, and how much of it is used.
    private var samples: [Float] = []
    private var used = 0

    init(reader: SongReader, remaining: Int) {
        self.reader = reader
        self.remaining = remaining
    }

    /// The next piece, shorter if it is the last, or nil after that.
    mutating func next(_ length: Int, format: AVAudioFormat) throws -> AVAudioPCMBuffer? {
        let length = min(length, remaining)
        guard length > 0 else { return nil }
        guard let piece = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(length)),
              let channels = piece.floatChannelData
        else { throw SoundError.noBuffer }
        piece.frameLength = AVAudioFrameCount(length)
        for channel in 0..<2 { vDSP_vclr(channels[channel], 1, vDSP_Length(length)) }

        var filled = 0
        while filled < length {
            if used == samples.count {
                guard let more = try reader?.next() else {
                    reader = nil
                    break
                }
                samples = more
                used = 0
            }
            let count = min(length - filled, (samples.count - used) / 2)
            samples.withUnsafeBufferPointer { samples in
                for channel in 0..<2 {
                    var one: Float = 1
                    vDSP_vsmul(samples.baseAddress! + used + channel, 2, &one, channels[channel] + filled, 1,
                               vDSP_Length(count))
                }
            }
            filled += count
            used += count * 2
        }
        remaining -= length
        return piece
    }
}
