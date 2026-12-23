@preconcurrency import AVFoundation
import Metal
import Synchronization
import Testing
import WaveAnalysis
import WaveCore
import WaveTestSupport
@testable import WavePlayers
@testable import WaveScene

/// What the player does, on a clock that the tests move.
@MainActor @Suite struct LivePlayerTests {
    private let output = FakeOutput()
    private let player: LivePlayer

    init() {
        player = LivePlayer(director: SceneDirector(score: busyScore(duration: 20), settings: SceneSettings()),
                            output: output)
    }

    @Test func allowsForDelay() {
        output.delay = 0.2
        player.play()
        output.played = 10
        #expect(player.frameToShow() == 588)
    }

    @Test func showsTheFrameBeingHeard() {
        player.play()
        for frame in 0..<1380 {
            output.played = Double(frame) / 60
            #expect(player.frameToShow() == frame)
            output.played = (Double(frame) + 0.9) / 60
            #expect(player.frameToShow() == frame)
        }
    }

    @Test func staysBetweenTheSeekPositionAndTheEnd() {
        output.delay = 0.2
        player.seek(to: 5)
        player.play()
        #expect(player.time == 5)
        // The device is still playing what came before.
        output.played = 0.1
        #expect(player.time == 5)
        output.played = 1.2
        #expect(abs(player.time - 6) < 1e-9)
        output.played = 100
        #expect(player.time == 23)
        #expect(player.frameToShow() == 1379)

        player.seek(to: -3)
        #expect(player.time == 0)
    }

    /// Or the picture would have to be worked out again for a step back of one frame.
    @Test func neverSlipsBackWhilePlaying() {
        player.play()
        output.played = 3
        #expect(player.time == 3)
        output.delay = 0.1
        #expect(player.time == 3)
        output.played = 3.2
        #expect(abs(player.time - 3.1) < 1e-9)
    }

    @Test func pausesWhereItIsHeard() {
        output.delay = 0.2
        player.play()
        output.played = 4
        player.pause()
        #expect(!player.isPlaying)
        #expect(output.position == nil)
        output.played = 9
        #expect(abs(player.time - 3.8) < 1e-9)

        player.play()
        #expect(player.isPlaying)
        #expect(abs(output.position! - 3.8) < 1e-9)
    }

    @Test func seekingKeepsPlayingOrPaused() {
        player.seek(to: 7)
        #expect(!player.isPlaying && output.position == nil)
        #expect(player.time == 7)

        player.play()
        output.played = 2
        player.seek(to: 3)
        #expect(player.isPlaying)
        #expect(output.position == 3)
        #expect(player.time == 3)
    }

    @Test func runsThroughTheTailThenStartsAgain() {
        player.play()
        output.played = 22
        // The song is over, but the picture is still fading.
        #expect(player.isPlaying)
        #expect(player.frameToShow() == 1320)

        output.played = 23
        output.report?(.ended)
        #expect(!player.isPlaying)
        #expect(player.time == 23)
        #expect(player.frameToShow() == 1379)

        player.play()
        #expect(player.isPlaying)
        #expect(output.position == 0)
        #expect(player.time == 0)

        // Seeking to the very end is reaching it.
        player.seek(to: 50)
        #expect(!player.isPlaying)
        #expect(player.time == 23)
    }

    /// As when credits are typed in or cleared.
    @Test func followsANewLength() {
        let score = busyScore(duration: 20)
        // 23 s and 28 s.
        let short = SceneDirector(score: score, settings: SceneSettings())
        let long = SceneDirector(score: score, settings: SceneSettings(title: "Slow Meridian"))

        output.delay = 0.2
        player.play()
        #expect(output.end == 23)
        output.played = 22
        // The same length leaves the sound alone.
        player.follow(short)
        #expect(output.position == 0 && output.played == 22)

        player.follow(long)
        #expect(player.isPlaying)
        #expect(abs(output.position! - 21.8) < 1e-9)
        #expect(output.end == 28)
        #expect(abs(player.time - 21.8) < 1e-9)
        output.played = 100
        #expect(player.time == 28)
        #expect(player.frameToShow() == 1679)
        output.report?(.ended)
        #expect(!player.isPlaying && player.time == 28)

        // Stopped, it stays where it is, or goes to an end that is now sooner.
        player.follow(short)
        #expect(!player.isPlaying && player.time == 23)
        player.seek(to: 7)
        player.follow(long)
        #expect(!player.isPlaying && player.time == 7)

        // Playing past a sooner end stops there.
        player.play()
        output.played = 20
        player.follow(short)
        #expect(!player.isPlaying && player.time == 23)
        #expect(output.position == nil)
    }

    @Test func goesOnFromWhatWasHeardWhenTheDeviceChanges() {
        output.delay = 0.2
        player.play()
        output.played = 6
        output.report?(.changed)
        #expect(player.isPlaying)
        #expect(abs(output.position! - 5.8) < 1e-9)
        #expect(abs(player.time - 5.8) < 1e-9)

        player.pause()
        output.report?(.changed)
        #expect(!player.isPlaying && output.position == nil)
    }

    @Test func pausesWhenThereIsNothingToPlayThrough() {
        player.play()
        output.played = 2
        output.report?(.failed("No sound."))
        #expect(!player.isPlaying)
        #expect(player.time == 2)
        #expect(player.problem == "No sound.")

        // Trying again is not enough: it must work.
        player.play()
        #expect(player.problem == "No sound.")
        output.report?(.began)
        #expect(player.isPlaying && player.problem == nil)
    }

    @Test func passesOnTheVolume() {
        player.volume = 0.3
        #expect(output.volume == 0.3)
    }
}

/// The screen is kept on only while a song is being watched.
@MainActor @Suite struct ScreenWakeTests {
    private let output = FakeOutput()
    private let wakes = Wakes()

    private func player() -> LivePlayer {
        LivePlayer(director: SceneDirector(score: busyScore(duration: 20), settings: SceneSettings()),
                   output: output, keepAwake: wakes.hold)
    }

    @Test func holdsOnceWhilePlayingAndNotWhenPaused() {
        let player = player()
        player.seek(to: 4)
        player.pause()
        #expect(wakes.begun == 0)

        for round in 1...5 {
            player.play()
            player.play()
            for time in [2.0, 9, 1] { player.seek(to: time) }
            output.report?(.began)
            output.report?(.changed)
            #expect(wakes.held == 1)
            player.pause()
            player.pause()
            player.seek(to: 3)
            #expect(wakes.held == 0)
            #expect(wakes.begun == round)
        }
    }

    @Test func letsGoAtTheEndOfThePicture() {
        let player = player()
        player.play()
        output.played = 22
        // The song is over, but the picture is still fading, and still being watched.
        #expect(wakes.held == 1)
        output.report?(.ended)
        #expect(wakes.held == 0)

        player.play()
        #expect(wakes.held == 1)
        player.seek(to: 50)
        #expect(wakes.held == 0)
        #expect(wakes.begun == 2)
    }

    @Test func letsGoWhenTheSoundFails() {
        let player = player()
        player.play()
        output.report?(.failed("No sound."))
        #expect(wakes.begun == 1)
        #expect(wakes.held == 0)
    }

    @Test func letsGoWhenThePlayerDoes() {
        var player: LivePlayer? = player()
        player?.play()
        #expect(wakes.held == 1)
        player = nil
        #expect(wakes.held == 0)
    }

    /// The real one, as the system lists it.
    @Test func theSystemIsToldToKeepTheDisplayOn() throws {
        let reason = "Test \(UUID().uuidString)"
        func listed() throws -> [Substring] {
            let pmset = Process(), pipe = Pipe()
            pmset.executableURL = URL(filePath: "/usr/bin/pmset")
            pmset.arguments = ["-g", "assertions"]
            pmset.standardOutput = pipe
            try pmset.run()
            let text = String(decoding: try pipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
            pmset.waitUntilExit()
            return text.split(separator: "\n").filter { $0.contains(reason) }
        }
        var wake: ScreenWake? = ScreenWake(reason: reason)
        let held = try listed()
        #expect(held.contains { $0.contains("PreventUserIdleDisplaySleep") }, "\(held)")
        withExtendedLifetime(wake) {}
        wake = nil
        #expect(try listed().isEmpty)
    }
}

/// The player and the picture together.
@MainActor @Suite(.serialized) struct LivePictureTests {
    @Test func neverSkipsSteps() throws {
        let output = FakeOutput()
        let player = LivePlayer(director: SceneDirector(score: busyScore(duration: 20), settings: SceneSettings()),
                                output: output)
        let renderer = try SceneRenderer(device: try #require(MTLCreateSystemDefaultDevice()))
        var steps: [Int] = []
        renderer.prepare(linger: 1, at: 0) { frame in
            steps.append(frame)
            return FrameState()
        }
        player.play()
        output.played = 1
        renderer.move(to: player.frameToShow())
        steps = []

        // Drawing stalls for half a second.
        output.played = 1.5
        renderer.move(to: player.frameToShow())
        #expect(steps == Array(61...90))
    }

    /// Before encoding, the two are exactly equal: no rounding is allowed for.
    @Test func liveEqualsExport() throws {
        let score = busyScore(duration: 20)
        let settings = SceneSettings(title: "Slow Meridian", artist: "Artist Name")
        let director = SceneDirector(score: score, settings: settings)
        let size = VideoSize.hd
        let frames = [120, 600, 1200]

        let maker = try PictureMaker(size: size) { try SceneRenderer(device: $0) }
        maker.renderer.prepare(director, settings: settings, at: 0)
        var exported: [[UInt8]] = []
        for frame in 0...1200 {
            let picture = try maker.picture(of: frame)
            picture.wait()
            if frames.contains(frame) { exported.append(bytes(of: picture.pixels)) }
        }
        #expect(maker.renderer.failure == nil)

        let output = FakeOutput()
        let player = LivePlayer(director: director, output: output)
        let renderer = try SceneRenderer(device: try #require(MTLCreateSystemDefaultDevice()))
        renderer.prepare(director, settings: settings, at: 0)
        player.play()
        var live: [[UInt8]] = []
        // A 120 Hz display that misses 0.4 s now and then.
        for refresh in 0...2400 where !(700..<748).contains(refresh % 900) {
            output.played = Double(refresh) / 120
            let frame = player.frameToShow()
            renderer.move(to: frame)
            if refresh % 2 == 0, frames.contains(frame) { live.append(try bytes(drawnBy: renderer, size: size)) }
        }
        #expect(renderer.failure == nil)

        try #require(live.count == 3 && exported.count == 3)
        for (index, frame) in frames.enumerated() {
            #expect(live[index] == exported[index], "frame \(frame)")
            #expect(live[index].contains { $0 > 60 && $0 < 255 }, "Nothing was drawn")
        }
        #expect(live[0] != live[1])
    }
}

/// The sound itself, rendered into memory, so that nothing is heard and no time need pass.
@MainActor @Suite(.serialized) struct EngineOutputTests {
    @Test(arguments: [0, 1.5]) func soundsAsTheExportDoes(start: Double) async throws {
        let bench = try await Bench(.sequence(seconds: 5))
        let studio = Studio(bench.song)
        studio.output.start(from: start, to: 8)
        let heard = try await studio.render(seconds: 8 - start)

        // The writer of videos reads the song in the same way.
        let reader = try SongReader(url: bench.song.url, channels: 2)
        var all: [Float] = []
        while let more = try reader.next() { all += more }
        let expected = stride(from: Int(start * 48_000) * 2, to: all.count, by: 2).map { all[$0] }
        #expect(expected.contains { abs($0) > 0.05 })
        #expect(zip(heard, expected).allSatisfy { abs($0 - $1) < 1e-5 })
        // Then silence, for the picture to fade.
        #expect(heard.count == Int((8 - start) * 48_000))
        #expect(heard[expected.count...].allSatisfy { abs($0) < 1e-5 })
        try await eventually { studio.events == [.began, .ended] }
        #expect(abs(studio.output.played - (8 - start)) < 0.02)
    }

    @Test func forgetsOlderSeeks() async throws {
        let bench = try await Bench(.sequence(seconds: 5))
        let studio = Studio(bench.song)
        studio.output.start(from: 7.8, to: 8)
        _ = try await studio.render(seconds: 0.1)
        // The first is about to end when the rest arrive.
        for step in 0..<100 { studio.output.start(from: Double(step) * 0.04, to: 8) }
        studio.output.start(from: 2, to: 8)
        #expect(studio.output.played == 0)
        let heard = try await studio.render(seconds: 1)

        let reader = try SongReader(url: bench.song.url, channels: 2, from: 2)
        let expected = try #require(try reader.next())
        #expect((0..<expected.count / 2).allSatisfy { abs(heard[$0] - expected[$0 * 2]) < 1e-5 })
        #expect(abs(studio.output.played - 1) < 0.02)
        // From the first and the last: the rest never began, and the first does not end.
        #expect(studio.events.allSatisfy { $0 == .began })
    }

    /// As when the Mac is too busy to read the song for longer than there is sound waiting.
    @Test func noticesWhenItRunsDry() async throws {
        let bench = try await Bench(.sequence(seconds: 5))
        let studio = Studio(bench.song, longestRender: 144_000)
        studio.output.start(from: 0, to: 8)
        try await eventually { studio.output.isFed }
        let engine = try #require(studio.engine)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 144_000))
        #expect(try engine.renderOffline(144_000, to: buffer) == .success)
        try await eventually { studio.events.contains(.changed) }
    }

    /// Less than half a sample from the end there is nothing left to play.
    @Test func endsWhenNothingIsLeft() async throws {
        let bench = try await Bench(.sequence(seconds: 5))
        let studio = Studio(bench.song)
        studio.output.start(from: 8 - 0.2 / 48_000, to: 8)
        try await eventually { studio.events.contains(.ended) }
    }

    /// A seek and a change of device at once: what the old device had played says nothing of the new run.
    @Test func startsAfreshWhenTheDeviceChangesDuringASeek() async throws {
        let bench = try await Bench(.sequence(seconds: 5))
        let studio = Studio(bench.song)
        studio.output.start(from: 0, to: 8)
        _ = try await studio.render(seconds: 2)
        try await eventually { studio.events == [.began] }

        let old = try #require(studio.engine)
        studio.output.queue.suspend()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: old)
        studio.output.start(from: 3, to: 8)
        studio.output.queue.resume()
        try await eventually { studio.output.isFed && studio.events.count > 1 }
        #expect(studio.engine !== old)
        #expect(studio.output.played < 0.01)
        // It begins once, with no need to start again.
        #expect(studio.events == [.began, .began])
    }

    @Test func survivesDeviceChange() async throws {
        let bench = try await Bench(.sequence(seconds: 5))
        let studio = Studio(bench.song)
        let player = LivePlayer(director: SceneDirector(score: busyScore(duration: 5), settings: SceneSettings()),
                                output: studio.output)
        player.play()
        _ = try await studio.render(seconds: 2)
        let before = player.time
        #expect(abs(before - 2) < 0.02)

        let old = try #require(studio.engine)
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: old)
        try await eventually { studio.engine !== old }
        #expect(player.isPlaying)
        #expect(abs(player.time - before) < 0.3)

        // And it goes on, through the new device.
        _ = try await studio.render(seconds: 1)
        #expect(player.isPlaying)
        #expect(abs(player.time - before - 1) < 0.3)
    }

    @Test func pausesWithoutADevice() async throws {
        let bench = try await Bench(.sequence(seconds: 5))
        let output = EngineOutput(song: bench.song.url) { throw SoundError.noDevice }
        let player = LivePlayer(director: SceneDirector(score: busyScore(duration: 5), settings: SceneSettings()),
                                output: output)
        player.seek(to: 2)
        player.play()
        try await eventually { !player.isPlaying }
        #expect(player.time == 2)
        #expect(player.problem == "There is no sound output. Connect speakers or headphones, then press Play.")
    }

    @Test func volumeChangesTheSound() async throws {
        let bench = try await Bench(.sequence(seconds: 5))
        let studio = Studio(bench.song)
        studio.output.setVolume(0)
        studio.output.start(from: 0, to: 8)
        #expect(try await studio.render(seconds: 1).allSatisfy { $0 == 0 })
    }

    /// The only one on the Mac's own output, silently. It needs one, and real time.
    @Test(.enabled(if: EngineOutput.hasDevice)) func playsOnThisMac() async throws {
        let bench = try await Bench(.sequence(seconds: 5))
        let player = try LivePlayer(song: bench.song,
                                    director: SceneDirector(score: busyScore(duration: 5), settings: SceneSettings()))
        player.volume = 0
        player.play()
        try await eventually { player.time > 0.3 }
        player.seek(to: 3)
        #expect(player.time < 3.2)
        try await eventually { player.time > 3.1 }
        player.pause()
        let paused = player.time
        try await Task.sleep(for: .milliseconds(50))
        #expect(player.time == paused)

        player.seek(to: 7.7)
        player.play()
        try await eventually { !player.isPlaying }
        #expect(player.time == 8)
    }
}

// MARK: - Helpers

/// Stands in for what keeps the screen on, and counts.
@MainActor final class Wakes {
    private final class Hold {
        private let released: @Sendable () -> Void
        init(released: @escaping @Sendable () -> Void) { self.released = released }
        deinit { released() }
    }

    private final class Count: Sendable {
        let value = Mutex(0)
    }

    private(set) var begun = 0
    private let ended = Count()
    var held: Int { begun - ended.value.withLock { $0 } }

    func hold() -> AnyObject {
        begun += 1
        return Hold { [ended] in ended.value.withLock { $0 += 1 } }
    }
}

/// An output whose clock is set by hand.
final class FakeOutput: SoundOutput, @unchecked Sendable {
    var played = 0.0
    var delay = 0.0
    var report: (@MainActor @Sendable (SoundEvent) -> Void)?
    /// Where it was last started, or nil once stopped.
    private(set) var position: Double?
    /// The end it was last given.
    private(set) var end: Double?
    private(set) var volume: Float?

    func start(from position: Double, to end: Double) {
        self.position = position
        self.end = end
        played = 0
    }

    func stop() { position = nil }
    func setVolume(_ volume: Float) { self.volume = volume }
}

/// An output that renders only when told to, into memory.
@MainActor private final class Studio {
    private final class Engines: @unchecked Sendable {
        private let lock = NSLock()
        private var latest: AVAudioEngine?
        var current: AVAudioEngine? { lock.withLock { latest } }
        private let longestRender: AVAudioFrameCount
        init(longestRender: AVAudioFrameCount) { self.longestRender = longestRender }
        func make() throws -> AVAudioEngine {
            let engine = AVAudioEngine()
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: longestRender)
            lock.withLock { latest = engine }
            return engine
        }
    }

    private let engines: Engines
    let output: EngineOutput
    private(set) var events: [SoundEvent] = []
    var engine: AVAudioEngine? { engines.current }

    init(_ song: SongFile, longestRender: AVAudioFrameCount = 4_800) {
        engines = Engines(longestRender: longestRender)
        output = EngineOutput(song: song.url, makeEngine: engines.make)
        output.report = { [weak self] in self?.events.append($0) }
    }

    /// The left channel of what is played next, in tenths of a second.
    func render(seconds: Double) async throws -> [Float] {
        var left: [Float] = []
        var remaining = Int((seconds * 48_000).rounded())
        let start = output.played
        while remaining > 0 {
            try await eventually { self.output.isFed }
            let engine = try #require(engine)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4_800))
            let status = try engine.renderOffline(AVAudioFrameCount(min(remaining, 4_800)), to: buffer)
            try #require(status == .success)
            left += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
            remaining -= Int(buffer.frameLength)
            // The player says that it has finished with sound a little later, from a thread of its own.
            try await eventually { self.output.played >= start + Double(left.count) / 48_000 - 1e-6 }
        }
        return left
    }
}

/// Waits for something that happens on another thread.
@MainActor private func eventually(_ isTrue: () -> Bool) async throws {
    for _ in 0..<5_000 {
        if isTrue() { return }
        try await Task.sleep(for: .milliseconds(2))
    }
    Issue.record("It did not happen within 10 s")
    throw CancellationError()
}

private func bytes(of pixels: CVPixelBuffer) -> [UInt8] {
    CVPixelBufferLockBaseAddress(pixels, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(pixels)!, row = CVPixelBufferGetBytesPerRow(pixels)
    let width = CVPixelBufferGetWidth(pixels) * 4
    return (0..<CVPixelBufferGetHeight(pixels)).flatMap {
        UnsafeRawBufferPointer(start: base + $0 * row, count: width)
    }
}

private func bytes(drawnBy renderer: SceneRenderer, size: VideoSize) throws -> [UInt8] {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: SceneRenderer.pixelFormat, width: size.width, height: size.height, mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = .renderTarget
    let texture = try #require(renderer.commandQueue.device.makeTexture(descriptor: descriptor))
    let buffer = try #require(renderer.commandQueue.makeCommandBuffer())
    renderer.draw(into: texture, commandBuffer: buffer)
    buffer.commit()
    buffer.waitUntilCompleted()
    var bytes = [UInt8](repeating: 0, count: size.width * size.height * 4)
    texture.getBytes(&bytes, bytesPerRow: size.width * 4,
                     from: MTLRegionMake2D(0, 0, size.width, size.height), mipmapLevel: 0)
    return bytes
}
