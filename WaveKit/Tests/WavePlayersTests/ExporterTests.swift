@preconcurrency import AVFoundation
import IOKit.pwr_mgt
import Metal
import Synchronization
import Testing
import WaveAnalysis
import WaveCore
import WaveTestSupport
@testable import WavePlayers
@testable import WaveScene

/// One at a time, as each keeps the graphics processor and the encoder busy.
@Suite(.serialized) struct ExporterTests {
    @Test func matchesTheSpec() async throws {
        let bench = try await Bench(.sequence(seconds: 5))
        let progress = Mutex<[Double]>([])
        let start = ContinuousClock.now
        try await Exporter().export(song: bench.song, score: busyScore(duration: 5), settings: SceneSettings(),
                                    size: .hd, to: bench.out) { value in progress.withLock { $0.append(value) } }
        let taken = ContinuousClock.now - start

        let asset = AVURLAsset(url: bench.out)
        #expect(abs(try await asset.load(.duration).seconds - 8) < 0.05)

        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await video.load(.naturalSize) == CGSize(width: 1920, height: 1080))
        #expect(try await video.load(.nominalFrameRate) == 60)
        let picture = try #require(try await video.load(.formatDescriptions).first)
        #expect(picture.mediaSubType == .h264)
        #expect(picture.extensions[.colorPrimaries] == .colorPrimaries(.itu_R_709_2))
        #expect(picture.extensions[.transferFunction] == .transferFunction(.itu_R_709_2))
        #expect(picture.extensions[.yCbCrMatrix] == .yCbCrMatrix(.itu_R_709_2))

        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let sound = try #require(try await audio.load(.formatDescriptions).first)
        #expect(sound.mediaSubType == .mpeg4AAC)
        #expect(sound.audioStreamBasicDescription?.mSampleRate == 48_000)
        #expect(sound.audioStreamBasicDescription?.mChannelsPerFrame == 2)

        let values = progress.withLock { $0 }
        #expect(values.first == 0)
        #expect(values.last == 1)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 < $1 })
        #expect(Double(values.count) <= 20 * (taken / .seconds(1)) + 2)
        #expect(values.count > 10)
    }

    /// With something to credit, the picture and the silence run on for it.
    @Test(arguments: [(SceneSettings(), 3), (SceneSettings(title: "Slow Meridian"), 8)] as [(SceneSettings, Double)])
    func runsOnAfterTheSong(settings: SceneSettings, tail: Double) async throws {
        let bench = try await Bench(.sequence(seconds: 2))
        try await Exporter().export(song: bench.song, score: busyScore(duration: 2), settings: settings,
                                    size: .preview, to: bench.out) { _ in }

        let asset = AVURLAsset(url: bench.out)
        for kind in [AVMediaType.video, .audio] {
            let track = try #require(try await asset.loadTracks(withMediaType: kind).first)
            #expect(abs(try await track.load(.timeRange).duration.seconds - (2 + tail)) < 0.05, "\(kind.rawValue)")
        }
    }

    /// A click is heard as a hit, and a hit is drawn as a pale ripple that starts as a spot of light. So the light
    /// belonging to a click is the greatest jump in brightness, from one frame to the next, where its ripple is.
    @Test func staysInSync() async throws {
        let bench = try await Bench(.clicks(every: 1, count: 10))
        let score = try await SongAnalyser().analyse(bench.song) { _ in }
        let settings = SceneSettings()
        try await Exporter().export(song: bench.song, score: score, settings: settings, size: .preview,
                                    to: bench.out) { _ in }

        // Only where to look comes from the director. When is measured.
        let director = SceneDirector(score: score, settings: settings)
        let drops = (0..<director.frameCount).flatMap { frame in
            director.state(frame: frame).drops.map { (frame: frame, drop: $0) }
        }
        let places = drops.map { CGPoint(x: $0.drop.x, y: 1 - horizon * $0.drop.distance) }
        try #require(places.count == 10)
        let clicks = loudTimes(in: try await sound(of: bench.out))
        try #require(clicks.count == 10)

        let frames = try await brightness(around: places, in: bench.out)
        for (index, click) in clicks.enumerated() {
            let near = zip(frames, frames.dropFirst()).filter { abs($1.time - click) < 0.5 }
            let rises = near.map { (time: $1.time, rise: $1.values[index] - $0.values[index]) }
            let light = try #require(rises.max { $0.rise < $1.rise })
            #expect(light.rise > 0.01, "no light for the click at \(click)")
            // On the frame nearest the click. The spec allows one either way.
            #expect(abs(light.time - click) * 60 <= 0.5, "light at \(light.time), click at \(click)")
            // The export adds nothing to what the analysis is out by.
            #expect(Int((light.time * 60).rounded()) == drops[index].frame)
        }
    }

    /// The system shows the video in the colours that the live picture has on an sRGB layer.
    @Test func looksLikeTheLivePicture() async throws {
        let bench = try await Bench(.sequence(seconds: 2))
        let settings = SceneSettings(title: "Slow Meridian", artist: "Artist Name")
        let score = busyScore(duration: 2)
        try await Exporter().export(song: bench.song, score: score, settings: settings, size: .hd,
                                    to: bench.out) { _ in }

        for frame in [20, 90, 119] {
            let live = try livePicture(score, settings, frame: frame, size: .hd)
            let shown = try await shownPicture(in: bench.out, frame: frame, size: .hd)
            #expect(live.count == shown.count)
            var sum = 0, dark = 0, darkShift = 0
            for pixel in 0..<live.count / 4 {
                // Red, green and blue, darkest where the navy is.
                let channels = (0..<3).map { (Int(live[pixel * 4 + $0]), Int(shown[pixel * 4 + $0])) }
                for (was, now) in channels { sum += abs(now - was) }
                if channels.allSatisfy({ $0.0 < 64 }) {
                    dark += 3
                    for (was, now) in channels { darkShift += now - was }
                }
            }
            let difference = Double(sum) / Double(live.count / 4 * 3 * 255)
            // The limit asked for is 2%, but colours left unconverted differ by only 1.5%.
            #expect(difference < 0.008, "frame \(frame)")
            // They would also lift the dark parts, by a whole step of 255 on average.
            #expect(dark > live.count / 4)
            #expect(abs(Double(darkShift) / Double(dark)) < 0.4, "frame \(frame)")
        }
    }

    /// The names that return are in the video as they are in the live picture, and at the same time. Where a name
    /// shows, the video is far nearer to the live picture of its own frame than to that one without the name, or to
    /// one a second off.
    @Test func namesLookLikeTheLivePicture() async throws {
        // The sound plays no part here, so a short one will do.
        let bench = try await Bench(.sequence(seconds: 2))
        // Just long enough for the song name's first turn, at 39 s. There is nothing else to draw, as compression
        // takes too much from a busy picture.
        let score = Score(duration: 46.5)
        let settings = SceneSettings(title: "Slow Meridian", artist: "Artist Name", link: "soundcloud.com/your-name")
        try await Exporter().export(song: bench.song, score: score, settings: settings, size: .preview,
                                    to: bench.out) { _ in }
        func live(_ settings: SceneSettings, at frame: Int) throws -> [UInt8] {
            // With no ink, the picture is the same without playing up to it.
            try livePicture(score, settings, frame: frame, size: .preview, playedFrom: frame)
        }

        // The artist name is held at 31 s, and the song name at 41 s.
        for frame in [31 * 60, 41 * 60] {
            let shown = try await shownPicture(in: bench.out, frame: frame, size: .preview)
            let own = try live(settings, at: frame), bare = try live(SceneSettings(), at: frame)
            #expect(difference(shown, own, over: 0..<own.count / 4) < 0.008, "frame \(frame)")

            // Where the name is. The song name covers so little that the whole picture passes without it.
            let named = (0..<own.count / 4).filter { pixel in
                (0..<3).reduce(0) { $0 + abs(Int(own[pixel * 4 + $1]) - Int(bare[pixel * 4 + $1])) } >= 60
            }
            try #require(!named.isEmpty, "No name at frame \(frame)")
            let off = difference(shown, own, over: named)
            let others = [
                ("without the name", bare),
                ("a second earlier", try live(settings, at: frame - 60)),
                ("a second later", try live(settings, at: frame + 60)),
            ]
            for (which, other) in others {
                let further = difference(shown, other, over: named)
                #expect(off < further / 2, "frame \(frame): \(off), and \(further) from the one \(which)")
            }
        }
    }

    @Test func cancelLeavesNothing() async throws {
        let bench = try await Bench(.sequence(seconds: 20))
        try Data("an earlier export".utf8).write(to: bench.out)
        let cancelled = Mutex<ContinuousClock.Instant?>(nil)
        let work = bench.folder.appending(path: "work")
        let exporter = Exporter(makeFolder: { _ in
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            return work
        })
        @Sendable func partialFiles() -> [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? []
        }

        let task = Task {
            try await exporter.export(song: bench.song, score: busyScore(duration: 20), settings: SceneSettings(),
                                        size: .preview, to: bench.out) { progress in
                guard progress >= 0.5 else { return }
                #expect(partialFiles().contains("out.mp4"))
                cancelled.withLock { $0 = $0 ?? .now }
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }

        let start = try #require(cancelled.withLock { $0 })
        #expect(ContinuousClock.now - start < .seconds(1))
        #expect(try Data(contentsOf: bench.out) == Data("an earlier export".utf8))
        // The unfinished file has gone, and its folder with it.
        #expect(try bench.files == ["out.mp4", "song.wav"])

        // And with no older file.
        try FileManager.default.removeItem(at: bench.out)
        let another = Task {
            try await exporter.export(song: bench.song, score: busyScore(duration: 20), settings: SceneSettings(),
                                        size: .preview, to: bench.out) { progress in
                if progress > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await another.value }
        #expect(try bench.files == ["song.wav"])
    }

    @Test func checksSpaceFirst() async throws {
        let bench = try await Bench(.sequence(seconds: 5))
        let exporter = Exporter(freeSpace: { _ in 1_000_000 })
        let error = await #expect(throws: ExportError.self) {
            try await exporter.export(song: bench.song, score: busyScore(duration: 5), settings: SceneSettings(),
                                      size: .hd, to: bench.out) { _ in Issue.record("It started") }
        }
        guard case .notEnoughSpace(let needed) = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        // 8 seconds at 20.32 megabits a second is 20.32 megabytes, and there is some margin.
        #expect((20_320_000...60_000_000).contains(needed))
        #expect(try bench.files == ["song.wav"])
    }

    @Test func findsTheFreeSpace() throws {
        let space = try #require(try Exporter.freeSpace(for: URL.temporaryDirectory.appending(path: "new.mp4")))
        #expect(space > 1_000_000)
    }

    /// Pictures that the graphics processor did not finish must not end up in a video.
    @Test func failsWhenThePictureDoes() async throws {
        let bench = try await Bench(.sequence(seconds: 2))
        let exporter = Exporter(makeRenderer: { device in
            let renderer = try SceneRenderer(device: device)
            var steps = 0
            renderer.makeStepBuffer = { queue in
                steps += 1
                return steps < 60 ? queue.makeCommandBuffer() : nil
            }
            return renderer
        })
        let error = await #expect(throws: ExportError.self) {
            try await exporter.export(song: bench.song, score: busyScore(duration: 2), settings: SceneSettings(),
                                      size: .preview, to: bench.out) { _ in }
        }
        guard case .failed(let reason) = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(reason == "The graphics processor could not draw the picture. Closing other apps may help.")
        #expect(try bench.files == ["song.wav"])
    }

    /// However the system says that the disk filled up along the way.
    @Test(arguments: [AVError(.diskFull), CocoaError(.fileWriteOutOfSpace), POSIXError(.ENOSPC)] as [any Error])
    func saysWhenTheDiskFillsUp(cause: any Error) async throws {
        guard case .notEnoughSpace(let needed) = try await failure(causedBy: cause) else {
            Issue.record("Not put down to the disk: \(cause)")
            return
        }
        #expect(needed > 0)
    }

    /// Errors that the system has no words for would otherwise show their type or a number.
    @Test(arguments: [
        UnknownError(), NSError(domain: NSOSStatusErrorDomain, code: -12143), POSIXError(.EIO),
        NSError(domain: AVFoundationErrorDomain, code: -1), CocoaError(.fileWriteNoPermission), SongError.unreadable,
        NSError(domain: NSCocoaErrorDomain, code: 987_654),
    ] as [any Error])
    func givesReasonsInPlainWords(cause: any Error) async throws {
        guard case .failed(let reason) = try await failure(causedBy: cause) else {
            Issue.record("Not a failure: \(cause)")
            return
        }
        #expect(reason.hasSuffix("."))
        #expect(!reason.contains("rror") && !reason.contains(/[0-9]/), "\(reason)")
    }

    private struct UnknownError: Error {}

    /// What an export throws when something in it throws `cause`.
    private func failure(causedBy cause: any Error) async throws -> ExportError? {
        let bench = try await Bench(.sequence(seconds: 1))
        let exporter = Exporter(makeFolder: { _ in throw cause })
        return await #expect(throws: ExportError.self) {
            try await exporter.export(song: bench.song, score: busyScore(duration: 1), settings: SceneSettings(),
                                      size: .preview, to: bench.out) { _ in }
        }
    }

    @Test func keepsTheMacAwake() async throws {
        let bench = try await Bench(.sequence(seconds: 1))
        #expect(!isKeepingTheMacAwake())
        let awake = Mutex<[Bool]>([])
        try await Exporter().export(song: bench.song, score: busyScore(duration: 1), settings: SceneSettings(),
                                    size: .preview, to: bench.out) { progress in
            if progress < 1 { awake.withLock { $0.append(isKeepingTheMacAwake()) } }
        }
        let seen = awake.withLock { $0 }
        #expect(!seen.isEmpty && seen.allSatisfy { $0 })
        #expect(!isKeepingTheMacAwake())
    }

    /// Only meaningful in a release build:
    /// WAVELIGHT_SPEED_TESTS=1 swift test -c release -Xswiftc -enable-testing --filter keepsUp
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WAVELIGHT_SPEED_TESTS"] == "1"))
    func keepsUp() async throws {
        var minute = TestSong.fullMix()
        minute.samples += minute.samples
        let bench = try await Bench(minute)
        let score = try await SongAnalyser().analyse(bench.song) { _ in }
        let settings = SceneSettings(title: "Slow Meridian", artist: "Artist Name")
        for size in [VideoSize.hd, .uhd] {
            let memory = Mutex(0)
            let start = ContinuousClock.now
            try await Exporter().export(song: bench.song, score: score, settings: settings, size: size,
                                        to: bench.out) { _ in memory.withLock { $0 = max($0, memoryInUse()) } }
            let taken = ContinuousClock.now - start
            let megabytes = memory.withLock { $0 } / 1_000_000
            print("Exported \(score.duration) s at \(size) in \(taken), using up to \(megabytes) MB")
            if size == .hd { #expect(taken < .seconds(60)) }
        }
    }
}

// MARK: - Helpers

/// Where the sky meets the water, from the bottom of the picture. Scene.metal has the same number.
let horizon = 0.6

/// A folder holding a song, for one test. It is removed along with the bench.
final class Bench: Sendable {
    let folder, out: URL
    let song: SongFile

    init(_ song: TestSong) async throws {
        folder = try temporaryFolder()
        out = folder.appending(path: "out.mp4")
        let wav = folder.appending(path: "song.wav")
        try song.write(to: wav)
        self.song = try await SongFile(url: wav)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var files: [String] {
        get throws { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
    }
}

/// Notes, bass drums, other hits and a tone that rises.
func busyScore(duration: Double) -> Score {
    Score(
        duration: duration,
        notes: stride(from: 0, to: duration - 0.2, by: 0.17).enumerated().map { index, time in
            NoteEvent(time: time, duration: 0.2, pitch: Double(38 + (index * 7) % 50), strength: 0.8, clarity: 1)
        },
        kicks: stride(from: 0, to: duration, by: 0.5).map { HitEvent(time: $0, strength: 0.9) },
        hits: stride(from: 0.25, to: duration, by: 0.5).map { HitEvent(time: $0, strength: 0.6) },
        loudness: Array(repeating: 0.9, count: Int(duration * 10)),
        // The tone climbs from 100 Hz by 40 Hz a second, so that the waves differ from one frame to the next: those
        // of a steady tone would stand still.
        waveform: Waveform(samples: (0..<Int(duration * Double(Waveform.rate))).map { index -> Int16 in
            let time = Double(index) / Double(Waveform.rate)
            return Int16(12_000 * sin(2 * .pi * (100 + 20 * time) * time))
        })
    )
}

/// How much two pictures differ in red, green and blue, 0...1, on average over some of their pixels.
private func difference(_ first: [UInt8], _ second: [UInt8], over pixels: some Collection<Int>) -> Double {
    var sum = 0
    for pixel in pixels {
        for channel in pixel * 4..<pixel * 4 + 3 { sum += abs(Int(first[channel]) - Int(second[channel])) }
    }
    return Double(sum) / Double(pixels.count * 3 * 255)
}

/// The red, green, blue and unused bytes that an sRGB layer would show, after playing from a frame.
private func livePicture(_ score: Score, _ settings: SceneSettings, frame: Int, size: VideoSize,
                         playedFrom start: Int = 0) throws -> [UInt8] {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let renderer = try SceneRenderer(device: device)
    renderer.prepare(SceneDirector(score: score, settings: settings), settings: settings, at: start)
    renderer.advance(to: frame)

    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: SceneRenderer.pixelFormat, width: size.width, height: size.height, mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = .renderTarget
    let texture = try #require(device.makeTexture(descriptor: descriptor))
    let buffer = try #require(renderer.commandQueue.makeCommandBuffer())
    renderer.draw(into: texture, commandBuffer: buffer)
    buffer.commit()
    buffer.waitUntilCompleted()
    #expect(renderer.failure == nil)

    var bytes = [UInt8](repeating: 0, count: size.width * size.height * 4)
    texture.getBytes(&bytes, bytesPerRow: size.width * 4,
                     from: MTLRegionMake2D(0, 0, size.width, size.height), mipmapLevel: 0)
    for pixel in 0..<bytes.count / 4 { bytes.swapAt(pixel * 4, pixel * 4 + 2) }
    return bytes
}

/// A frame of a video, in the sRGB colours that the system gives it from its colour tags.
private func shownPicture(in url: URL, frame: Int, size: VideoSize) async throws -> [UInt8] {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let image = try await generator.image(at: CMTime(value: CMTimeValue(frame), timescale: 60)).image
    var bytes = [UInt8](repeating: 0, count: size.width * size.height * 4)
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    try bytes.withUnsafeMutableBytes { bytes in
        let context = try #require(CGContext(
            data: bytes.baseAddress, width: size.width, height: size.height, bitsPerComponent: 8,
            bytesPerRow: size.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
    }
    return bytes
}

/// For each frame of a video, how bright it is, 0...1, in a small patch around each of some places, which are given
/// as shares of the picture from its top left.
func brightness(around places: [CGPoint], in url: URL,
                during range: CMTimeRange? = nil) async throws -> [(time: Double, values: [Double])] {
    var frames: [(time: Double, values: [Double])] = []
    let settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    try await decoded(url, .video, as: settings, in: range) { sample in
        guard let picture = CMSampleBufferGetImageBuffer(sample) else { return }
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let bytes = try #require(CVPixelBufferGetBaseAddress(picture)).assumingMemoryBound(to: UInt8.self)
        let width = CVPixelBufferGetWidth(picture), height = CVPixelBufferGetHeight(picture)
        let values = places.map { place in
            func patch(_ middle: Double, of length: Int) -> Range<Int> {
                Int((middle - 0.02) * Double(length))..<Int((middle + 0.02) * Double(length))
            }
            let columns = patch(place.x, of: width).clamped(to: 0..<width)
            let rows = patch(place.y, of: height).clamped(to: 0..<height)
            var sum = 0
            for row in rows {
                let line = bytes + row * CVPixelBufferGetBytesPerRow(picture)
                // Green, which carries most of the brightness.
                for column in columns { sum += Int(line[column * 4 + 1]) }
            }
            return Double(sum) / Double(rows.count * columns.count * 255)
        }
        frames.append((CMSampleBufferGetPresentationTimeStamp(sample).seconds, values))
    }
    return frames
}

/// Whether this process is stopping the Mac from going to sleep by itself.
private func isKeepingTheMacAwake() -> Bool {
    var made: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&made) == kIOReturnSuccess,
          let all = made?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
    else { return false }
    let own = all[NSNumber(value: ProcessInfo.processInfo.processIdentifier)] ?? []
    return own.contains { $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertPreventUserIdleSystemSleep }
}

/// The bytes of memory this process has to itself, as Activity Monitor counts them.
func memoryInUse() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { info in
        info.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
}
