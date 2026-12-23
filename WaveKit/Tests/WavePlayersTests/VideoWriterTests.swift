@preconcurrency import AVFoundation
import Testing
@testable import WavePlayers
import WaveTestSupport

@Test func videoKeepsTime() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let song = TestSong.clicks(every: 1, count: 10)
    let wav = folder.appending(path: "clicks.wav"), out = folder.appending(path: "clicks.mp4")
    try song.write(to: wav)

    let clickFrames = Set(song.truth.hits.map { Int(($0.time * 60).rounded()) })
    let writer = try VideoWriter(to: out, size: .preview, song: wav, tail: 0)
    for frame in 0..<Int(song.truth.duration * 60) {
        try await writer.append(picture(.preview, grey: clickFrames.contains(frame) ? 255 : 0), frame: frame)
    }
    try await writer.finish()

    let whites = try await whiteFrameTimes(in: out)
    let clicks = loudTimes(in: try await sound(of: out))
    #expect(whites.count == 10)
    #expect(clicks.count == 10)
    for (white, click) in zip(whites, clicks) {
        #expect(abs(white - click) <= 1.0 / 60)
    }
}

/// An MP4 of H.264 and AAC, and the song followed by a silent tail.
@Test func videoHasTheExportFormat() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let wav = folder.appending(path: "tone.wav"), out = folder.appending(path: "tone.mp4")
    var song = TestSong.clicks(every: 1, count: 1)
    song.samples = (0..<96_000).map { 0.5 * sin(Float($0) * 2 * .pi * 440 / 48_000) }
    try song.write(to: wav)

    let writer = try VideoWriter(to: out, size: .hd, song: wav, tail: 1)
    for frame in 0..<180 {
        try await writer.append(picture(.hd, grey: 128), frame: frame)
    }
    #expect(!FileManager.default.fileExists(atPath: out.path))
    try await writer.finish()

    let asset = AVURLAsset(url: out)
    #expect(abs(try await asset.load(.duration).seconds - 3) < 0.05)

    let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
    #expect(try await video.load(.naturalSize) == CGSize(width: 1920, height: 1080))
    #expect(try await video.load(.nominalFrameRate) == 60)
    let picture = try #require(try await video.load(.formatDescriptions).first)
    #expect(picture.mediaSubType == .h264)
    #expect(picture.extensions[.colorPrimaries] == .colorPrimaries(.itu_R_709_2))

    let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    let format = try #require(try await audio.load(.formatDescriptions).first)
    #expect(format.mediaSubType == .mpeg4AAC)
    #expect(format.audioStreamBasicDescription?.mSampleRate == 48_000)
    #expect(format.audioStreamBasicDescription?.mChannelsPerFrame == 2)

    let samples = try await sound(of: out)
    func peak(_ seconds: Range<Double>) -> Float {
        samples.filter { seconds.contains($0.time) }.map { abs($0.value) }.max() ?? -1
    }
    #expect(peak(0.5..<1.5) > 0.4)
    #expect((0..<0.01).contains(peak(2.1..<2.9)))
}

/// The writer interleaves sound and pictures, so it must not wait for sound that will never come.
@Test(.timeLimit(.minutes(1))) func picturesMayOutlastTheSound() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let wav = folder.appending(path: "clicks.wav"), out = folder.appending(path: "clicks.mp4")
    try TestSong.clicks(every: 1, count: 1).write(to: wav)

    let writer = try VideoWriter(to: out, size: .preview, song: wav, tail: 0)
    for frame in 0..<600 {
        try await writer.append(picture(.preview, grey: 0), frame: frame)
    }
    try await writer.finish()

    #expect(abs(try await AVURLAsset(url: out).load(.duration).seconds - 10) < 0.05)
}

@Test func videoLeavesNothingWhenCancelled() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let wav = folder.appending(path: "clicks.wav"), out = folder.appending(path: "clicks.mp4")
    try TestSong.clicks(every: 1, count: 1).write(to: wav)
    try Data("an earlier export".utf8).write(to: out)

    let work = try temporaryFolder()
    let writer = try VideoWriter(to: out, size: .preview, song: wav, tail: 0, workingIn: work)
    try await writer.append(picture(.preview, grey: 0), frame: 0)
    #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).contains("clicks.mp4"))
    writer.cancel()
    #expect(!FileManager.default.fileExists(atPath: work.path))

    #expect(try Data(contentsOf: out) == Data("an earlier export".utf8))
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        == ["clicks.mp4", "clicks.wav"])
}

@Test func videoReplacesAnOlderFile() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let wav = folder.appending(path: "clicks.wav"), out = folder.appending(path: "clicks.mp4")
    try TestSong.clicks(every: 1, count: 1).write(to: wav)
    try Data("an earlier export".utf8).write(to: out)

    let writer = try VideoWriter(to: out, size: .preview, song: wav, tail: 0)
    for frame in 0..<60 {
        try await writer.append(picture(.preview, grey: 128), frame: frame)
    }
    #expect(try Data(contentsOf: out) == Data("an earlier export".utf8))
    try await writer.finish()

    #expect(abs(try await AVURLAsset(url: out).load(.duration).seconds - 1) < 0.05)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        == ["clicks.mp4", "clicks.wav"])
}

/// By whatever name the song goes: its own, one in other capitals, or a link to it.
@Test func videoNeverReplacesItsSong() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let wav = folder.appending(path: "song.wav"), link = folder.appending(path: "link.mp4")
    try TestSong.clicks(every: 1, count: 1).write(to: wav)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: wav)
    let before = try Data(contentsOf: wav)

    var destinations = [wav, link]
    let capitals = folder.appending(path: "SONG.WAV")
    // Only where the disk takes the two names to be one file, as Macs' own do.
    if FileManager.default.fileExists(atPath: capitals.path) { destinations.append(capitals) }
    for destination in destinations {
        #expect(throws: ExportError.self, "\(destination.lastPathComponent)") {
            try VideoWriter(to: destination, size: .preview, song: wav, tail: 0)
        }
        // And the same with the link as the song.
        #expect(throws: ExportError.self, "\(destination.lastPathComponent)") {
            try VideoWriter(to: destination, size: .preview, song: link, tail: 0)
        }
    }
    #expect(try Data(contentsOf: wav) == before)
}

@Test func videoCleansUpWhenItCannotStart() throws {
    let folder = try temporaryFolder(), work = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    defer { try? FileManager.default.removeItem(at: work) }
    let wav = folder.appending(path: "clicks.wav")
    try TestSong.clicks(every: 1, count: 1).write(to: wav)

    // No file can have so long a name.
    let out = folder.appending(path: String(repeating: "x", count: 300) + ".mp4")
    #expect(throws: (any Error).self) {
        try VideoWriter(to: out, size: .preview, song: wav, tail: 0, workingIn: work)
    }
    #expect(!FileManager.default.fileExists(atPath: work.path))
}

@Test func videoIn4KIsHEVC() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let wav = folder.appending(path: "clicks.wav"), out = folder.appending(path: "clicks.mp4")
    try TestSong.clicks(every: 1, count: 1).write(to: wav)

    let writer = try VideoWriter(to: out, size: .uhd, song: wav, tail: 0)
    for frame in 0..<6 {
        try await writer.append(picture(.uhd, grey: 128), frame: frame)
    }
    try await writer.finish()

    let video = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .video).first)
    #expect(try await video.load(.naturalSize) == CGSize(width: 3840, height: 2160))
    #expect(try await video.load(.nominalFrameRate) == 60)
    let picture = try #require(try await video.load(.formatDescriptions).first)
    #expect(picture.mediaSubType == .hevc)
    #expect(picture.extensions[.colorPrimaries] == .colorPrimaries(.itu_R_709_2))
    #expect(picture.extensions[.transferFunction] == .transferFunction(.itu_R_709_2))
    #expect(picture.extensions[.yCbCrMatrix] == .yCbCrMatrix(.itu_R_709_2))
}

@Test(.timeLimit(.minutes(1))) func videoStopsWhenItsTaskIsCancelled() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let wav = folder.appending(path: "clicks.wav"), out = folder.appending(path: "clicks.mp4")
    try TestSong.clicks(every: 1, count: 1).write(to: wav)

    let work = try temporaryFolder()
    let task = Task {
        let writer = try VideoWriter(to: out, size: .preview, song: wav, tail: 0, workingIn: work)
        for frame in 0..<120 {
            if frame == 60 { withUnsafeCurrentTask { $0?.cancel() } }
            try await writer.append(picture(.preview, grey: 0), frame: frame)
            #expect(frame < 60)
        }
        try await writer.finish()
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(!FileManager.default.fileExists(atPath: work.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["clicks.wav"])
}

// MARK: -

func temporaryFolder() throws -> URL {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func picture(_ size: VideoSize, grey: UInt8) throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_32BGRA, nil, &buffer)
    let made = try #require(buffer)
    CVPixelBufferLockBaseAddress(made, [])
    defer { CVPixelBufferUnlockBaseAddress(made, []) }
    memset(CVPixelBufferGetBaseAddress(made), Int32(grey),
           CVPixelBufferGetBytesPerRow(made) * size.height)
    return made
}

func decoded(_ url: URL, _ type: AVMediaType, as settings: [String: Any], in range: CMTimeRange? = nil,
             _ body: (CMSampleBuffer) throws -> Void) async throws {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: type).first)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    reader.add(output)
    if let range { reader.timeRange = range }
    #expect(reader.startReading())
    while let sample = output.copyNextSampleBuffer() { try body(sample) }
    #expect(reader.status == .completed)
}

private func whiteFrameTimes(in url: URL) async throws -> [Double] {
    var times: [Double] = []
    let settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    try await decoded(url, .video, as: settings) { sample in
        guard let picture = CMSampleBufferGetImageBuffer(sample) else { return }
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let first = try #require(CVPixelBufferGetBaseAddress(picture)).load(as: UInt8.self)
        if first > 200 { times.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds) }
    }
    return times
}

/// The left channel, each sample with the time it is played at.
func sound(of url: URL, in range: CMTimeRange? = nil) async throws -> [(time: Double, value: Float)] {
    var samples: [(time: Double, value: Float)] = []
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
    ]
    try await decoded(url, .audio, as: settings, in: range) { sample in
        guard let data = CMSampleBufferGetDataBuffer(sample) else { return }
        var values = [Float](repeating: 0, count: CMBlockBufferGetDataLength(data) / 4)
        CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: values.count * 4, destination: &values)
        let start = CMSampleBufferGetOutputPresentationTimeStamp(sample).seconds
        for index in 0..<values.count / 2 {
            samples.append((start + Double(index) / 48_000, values[2 * index]))
        }
    }
    return samples
}

/// Where each burst of loud sound begins.
func loudTimes(in samples: [(time: Double, value: Float)]) -> [Double] {
    var times: [Double] = []
    for sample in samples where abs(sample.value) > 0.3 && sample.time - (times.last ?? -1) > 0.5 {
        times.append(sample.time)
    }
    return times
}
