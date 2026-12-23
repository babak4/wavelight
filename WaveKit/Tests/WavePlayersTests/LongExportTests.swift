@preconcurrency import AVFoundation
import Synchronization
import Testing
import WaveAnalysis
import WaveCore
import WaveTestSupport
@testable import WavePlayers

/// Measurements that take too long, or too much disk, to run with the others. The results are in
/// docs/measurements.md. Only meaningful in a release build.
private let environment = ProcessInfo.processInfo.environment

/// An hour takes about 20 minutes, and needs 10 GB free:
///
///     WAVELIGHT_SPEED_TESTS=1 WAVELIGHT_LONG_EXPORT_MINUTES=60 swift test --package-path WaveKit -c release \
///         -Xswiftc -enable-testing --filter exportsALongSong
///
/// The song and the video go into a new folder in WAVELIGHT_LONG_EXPORT_DIR, or else in the temporary folder, and
/// are removed at the end.
@Test(.enabled(if: environment["WAVELIGHT_SPEED_TESTS"] == "1" && environment["WAVELIGHT_LONG_EXPORT_MINUTES"] != nil))
func exportsALongSong() async throws {
    let minutes = try #require(environment["WAVELIGHT_LONG_EXPORT_MINUTES"].flatMap { Int($0) })
    try #require(minutes >= 6, "memory is compared with its level at minute 5")
    let parent = environment["WAVELIGHT_LONG_EXPORT_DIR"].map { URL(filePath: $0) } ?? URL.temporaryDirectory
    let folder = parent.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    // Sync is measured at the first minute, half way and the last minute: for an hour, at 1, 30 and 59.
    let spells = [1, minutes / 2, minutes - 1].map { Double($0 * 60) }
    let wav = folder.appending(path: "song.wav"), out = folder.appending(path: "out.mp4")
    try writeLongSong(to: wav, seconds: minutes * 60, clicksAround: spells)
    let song = try await SongFile(url: wav)

    let clock = ContinuousClock()
    let analysisMemory = Mutex(0)
    var start = clock.now
    let score = try await SongAnalyser().analyse(song) { _ in
        analysisMemory.withLock { $0 = max($0, memoryInUse()) }
    }
    report("analysed \(minutes) minutes in \(clock.now - start), "
        + "using up to \(megabytes(analysisMemory.withLock { $0 })) MB")

    let settings = SceneSettings()
    // `minute` is how far through the song the export has got, and `marks` the memory at each fifth minute.
    let memory = Mutex((before: memoryInUse(), peak: 0, peakMinute: 0.0, minute: 0.0, marks: [Int]()))
    @Sendable func look() {
        let now = memoryInUse()
        memory.withLock {
            if now > $0.peak { ($0.peak, $0.peakMinute) = (now, $0.minute) }
        }
    }
    // Between progress reports too, so that a brief peak is not missed.
    let watcher = Task.detached {
        while !Task.isCancelled {
            look()
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
    defer { watcher.cancel() }
    start = clock.now
    try await Exporter().export(song: song, score: score, settings: settings, size: .hd, to: out) { done in
        let minute = done * (score.duration + 3) / 60
        memory.withLock {
            $0.minute = minute
            if minute >= Double(5 * ($0.marks.count + 1)) { $0.marks.append(memoryInUse()) }
        }
        look()
    }
    let taken = clock.now - start
    watcher.cancel()

    let used = memory.withLock { $0 }
    let size = try #require(try out.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    report("exported at 1080p in \(taken), file \(size / 1_000_000) MB")
    let atMinute5 = try #require(used.marks.first)
    report("memory: \(megabytes(used.before)) MB before, \(megabytes(atMinute5)) MB at minute 5 of the song, "
        + String(format: "%d MB at most (at minute %.1f)", megabytes(used.peak), used.peakMinute))
    report("memory at each fifth minute of the song, MB: \(used.marks.map(megabytes))")
    #expect(used.peak - atMinute5 <= 200_000_000)
    let length = try await AVURLAsset(url: out).load(.duration).seconds
    report("length \(length) s")
    #expect(abs(length - Double(minutes * 60 + 3)) < 0.05)

    let director = SceneDirector(score: score, settings: settings)
    for spell in spells {
        for time in [spell - 2, spell, spell + 2] {
            try await checkSync(of: out, director: director, clickAt: time)
        }
    }
}

/// As `staysInSync` does, for one click: it is found in the decoded sound, and its light in the decoded pictures.
private func checkSync(of video: URL, director: SceneDirector, clickAt time: Double) async throws {
    let near = CMTimeRange(start: CMTime(seconds: time - 0.5, preferredTimescale: 600),
                           duration: CMTime(seconds: 1, preferredTimescale: 600))
    let click = try #require(loudTimes(in: try await sound(of: video, in: near)).first, "no click at \(time)")

    // Only where to look comes from the director. When is measured.
    let middle = Int(time * 60)
    let drop = try #require((middle - 6...middle + 6).flatMap { director.state(frame: $0).drops }.first,
                            "no ripple for the click at \(time)")
    let place = CGPoint(x: drop.x, y: 1 - horizon * drop.distance)
    let frames = try await brightness(around: [place], in: video, during: near)
    let rises = zip(frames, frames.dropFirst()).map { (time: $1.time, rise: $1.values[0] - $0.values[0]) }
    let light = try #require(rises.max { $0.rise < $1.rise })

    let out = (light.time - click) * 60
    report(String(format: "click at %.0f s: heard at %.4f s, light at %.4f s, %+.2f frames, rise %.3f",
                  time, click, light.time, out, light.rise))
    #expect(light.rise > 0.01, "no light for the click at \(time)")
    #expect(abs(out) <= 1, "out by \(out) frames at \(time)")
}

/// A song for measuring live playback, at the path in WAVELIGHT_LIVE_SONG. See scripts/measure-live.sh.
@Test(.enabled(if: environment["WAVELIGHT_LIVE_SONG"] != nil))
func writesASongForLivePlayback() throws {
    let path = try #require(environment["WAVELIGHT_LIVE_SONG"])
    try writeLongSong(to: URL(filePath: path), seconds: 390, clicksAround: [])
}

/// Writes a song as a 16-bit stereo WAV file, half a minute at a time so that it is never in memory whole. It is the
/// full mix over and over, except for 12 quiet seconds around each of `spells`, which hold only three clicks: at the
/// time itself and 2 s either side.
private func writeLongSong(to url: URL, seconds: Int, clicksAround spells: [Double]) throws {
    let rate = 48_000
    let mix = TestSong.fullMix().samples
    // Room to spare, so that nothing is cut off in 16 bits.
    let level = min(1, 0.95 / (mix.map(abs).max() ?? 1))
    let click = Array(TestSong.clicks(every: 1, count: 1).samples[rate..<rate + 96])
    let file = try AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
    ])
    defer { file.close() }
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                               frameCapacity: AVAudioFrameCount(mix.count)))
    let channels = try #require(buffer.floatChannelData)

    for start in stride(from: 0, to: seconds * rate, by: mix.count) {
        let count = min(mix.count, seconds * rate - start)
        var piece = mix[..<count].map { $0 * level }
        for spell in spells {
            let quiet = (Int((spell - 6) * Double(rate)) - start)..<(Int((spell + 6) * Double(rate)) - start)
            for index in quiet.clamped(to: 0..<count) { piece[index] = 0 }
            for time in [spell - 2, spell, spell + 2] {
                let first = Int(time * Double(rate)) - start
                guard first >= 0, first + click.count <= count else { continue }
                piece.replaceSubrange(first..<first + click.count, with: click)
            }
        }
        buffer.frameLength = AVAudioFrameCount(count)
        for channel in 0..<2 {
            piece.withUnsafeBufferPointer { source in
                if let base = source.baseAddress { channels[channel].update(from: base, count: count) }
            }
        }
        try file.write(from: buffer)
    }
}

private func megabytes(_ bytes: Int) -> Int { bytes / 1_000_000 }

private func report(_ line: String) {
    print("LongExport: \(line)")
    // Seen while the test is still running, even through a pipe.
    fflush(stdout)
}
