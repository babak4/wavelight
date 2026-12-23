import AVFoundation
import Accelerate
import Testing
@testable import WaveAnalysis

/// A 440 Hz tone with a 1 ms click centred on 1.000 s.
private func toneWithClick(at time: Double) -> Float {
    var sample = 0.2 * sin(2 * .pi * 440 * time)
    let offset = time - 1
    if abs(offset) < 0.0005 { sample += 0.7 * (0.5 + 0.5 * cos(2 * .pi * offset / 0.001)) }
    return Float(sample)
}

private var pcm16: [String: Any] {
    [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 1,
     AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
}

/// A folder for one test's files, removed when the test ends.
private final class Folder {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ name: String, settings: [String: Any] = pcm16, seconds: Double = 3,
               signal: (Double) -> Float = toneWithClick) throws -> URL {
        let target = url.appending(path: name)
        let file = try AVAudioFile(forWriting: target, settings: settings)
        let rate = file.processingFormat.sampleRate
        let frames = AVAudioFrameCount(seconds * rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        let channels = try #require(buffer.floatChannelData)
        for frame in 0..<Int(frames) {
            let sample = signal(Double(frame) / rate)
            for channel in 0..<Int(file.processingFormat.channelCount) { channels[channel][frame] = sample }
        }
        try file.write(from: buffer)
        file.close()
        return target
    }
}

private func allBlocks(_ song: SongFile, seconds: Double, overlap: Double)
    async throws -> [(start: Double, samples: [Float])] {
    var blocks: [(start: Double, samples: [Float])] = []
    for try await block in song.blocks(seconds: seconds, overlap: overlap) { blocks.append(block) }
    return blocks
}

private func decoded(_ song: SongFile) async throws -> [Float] {
    let blocks = try await allBlocks(song, seconds: 30, overlap: 0)
    return blocks.flatMap(\.samples)
}

/// Seconds into 48 kHz samples at which the click is loudest.
private func clickTime(_ samples: [Float]) -> Double {
    let loudest = samples.indices.max { abs(samples[$0]) < abs(samples[$1]) } ?? 0
    return Double(loudest) / 48_000
}

/// The strongest frequency in 65 536 samples of 48 kHz audio.
private func peakFrequency(_ samples: ArraySlice<Float>) throws -> Double {
    let count = 65_536
    let windowed = vDSP.multiply(Array(samples.prefix(count)),
                                 vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                                             count: count, isHalfWindow: false))
    let transform = try vDSP.DiscreteFourierTransform(count: count, direction: .forward,
                                                      transformType: .complexComplex, ofType: Float.self)
    let output = transform.transform(real: windowed, imaginary: [Float](repeating: 0, count: count))
    let power = (0..<count / 2).map {
        Double(hypot(output.real[$0], output.imaginary[$0]))
    }
    let bin = try #require((1..<power.count - 1).max { power[$0] < power[$1] })
    let (below, at, above) = (log(power[bin - 1]), log(power[bin]), log(power[bin + 1]))
    let offset = 0.5 * (below - above) / (below - 2 * at + above)
    return (Double(bin) + offset) * 48_000 / Double(count)
}

@Test(arguments: [(44_100.0, 1, 16), (48_000.0, 2, 24), (96_000.0, 2, 24)])
func keepsPitchAndTiming(rate: Double, channels: Int, bits: Int) async throws {
    let folder = try Folder()
    var settings = pcm16
    settings[AVSampleRateKey] = rate
    settings[AVNumberOfChannelsKey] = channels
    settings[AVLinearPCMBitDepthKey] = bits
    let song = try await SongFile(url: folder.write("tone.wav", settings: settings))
    let samples = try await decoded(song)
    #expect(song.duration == 3)
    #expect(samples.count == 144_000)
    #expect(abs(clickTime(samples) - 1) <= 0.001)
    #expect(abs(try peakFrequency(samples[72_000...]) - 440) <= 1)
    // The tone runs to the last sample: nothing was lost and made up with silence.
    #expect(vDSP.maximumMagnitude(samples.suffix(120).map { $0 }) > 0.1)
}

@Test(arguments: ["tone.wav", "tone.aiff", "tone.m4a", "click.mp3"])
func readsEveryFormat(name: String) async throws {
    let folder = try Folder()
    let url: URL
    switch name {
    case "click.mp3":
        url = try #require(Bundle.module.url(forResource: "click", withExtension: "mp3", subdirectory: "Fixtures"))
    case "tone.aiff":
        var settings = pcm16
        settings[AVLinearPCMIsBigEndianKey] = true
        url = try folder.write(name, settings: settings)
    case "tone.m4a":
        url = try folder.write(name, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 2,
        ])
    default:
        url = try folder.write(name)
    }
    let song = try await SongFile(url: url)
    let samples = try await decoded(song)
    #expect(song.url == url)
    #expect(abs(clickTime(samples) - 1) <= 0.005)
    #expect(abs(song.duration - 3) < 0.001)
    #expect(samples.count == Int((song.duration * 48_000).rounded()))
}

@Test func titleFallsBackToFileName() async throws {
    let folder = try Folder()
    let song = try await SongFile(url: folder.write("Night Drive.wav"))
    #expect(song.title == "Night Drive")
}

@Test func titleComesFromTheTag() async throws {
    let url = try #require(Bundle.module.url(forResource: "click", withExtension: "mp3", subdirectory: "Fixtures"))
    let song = try await SongFile(url: url)
    #expect(song.title == "Fixture Song")
}

/// WAV keeps its tags where AVFoundation does not look.
@Test(arguments: ["Night Drive", "Café – Nuit"])
func titleComesFromAWavTag(title: String) async throws {
    let folder = try Folder()
    let url = try folder.write("untitled.wav")
    var wav = try Data(contentsOf: url)
    var text = Data(title.utf8) + [0]
    let size = text.count
    if size % 2 == 1 { text.append(0) }
    wav += Data("LIST".utf8) + littleEndian(12 + text.count) + Data("INFOINAM".utf8) + littleEndian(size) + text
    wav.replaceSubrange(4..<8, with: littleEndian(wav.count - 8))
    try wav.write(to: url)

    let song = try await SongFile(url: url)
    #expect(song.title == title)
    #expect(song.duration == 3)
}

private func littleEndian(_ value: Int) -> Data {
    withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) }
}

/// An MP3's tags are read by AVFoundation, and a WAV's by Core Audio. A blank one is no album.
@Test(arguments: ["mp3", "wav"], ["Night Crossings", "Café – Nuit", "  "])
func readsTheAlbum(kind: String, album: String) async throws {
    let folder = try Folder()
    let url: URL
    if kind == "mp3" {
        let fixture = try #require(Bundle.module.url(forResource: "click", withExtension: "mp3",
                                                     subdirectory: "Fixtures"))
        var mp3 = try Data(contentsOf: fixture)
        // One more frame at the head of the ID3 tag, whose length is in its last header byte. UTF-8, and short.
        let text = Data([3]) + Data(album.utf8)
        mp3.insert(contentsOf: Data("TALB".utf8) + [0, 0, 0, UInt8(text.count), 0, 0] + text, at: 10)
        mp3[9] += UInt8(10 + text.count)
        url = folder.url.appending(path: "album.mp3")
        try mp3.write(to: url)
    } else {
        url = try folder.write("untitled.wav")
        var wav = try Data(contentsOf: url)
        var text = Data(album.utf8) + [0]
        let size = text.count
        if size % 2 == 1 { text.append(0) }
        // After another entry, of an odd length and so padded.
        let list = Data("INFOINAM".utf8) + littleEndian(5) + Data("Song\0\0".utf8)
            + Data("IPRD".utf8) + littleEndian(size) + text
        wav += Data("LIST".utf8) + littleEndian(list.count) + list
        wav.replaceSubrange(4..<8, with: littleEndian(wav.count - 8))
        try wav.write(to: url)
    }

    let song = try await SongFile(url: url)
    #expect(song.album == (album == "  " ? nil : album))
}

/// A WAV file's chunk. `length` is what it says of itself, if not the truth.
private func chunk(_ name: String, _ contents: Data, length: Int? = nil) -> Data {
    Data(name.utf8) + littleEndian(length ?? contents.count) + contents + Data(count: contents.count % 2)
}

private func infoList(_ entries: Data) -> Data { chunk("LIST", Data("INFO".utf8) + entries) }

/// A song with more after its sound, which the RIFF's size takes in or leaves out.
private func wav(in folder: Folder, followedBy more: Data, counted: Bool = true) throws -> URL {
    let url = try folder.write("untitled.wav")
    var wav = try Data(contentsOf: url)
    let size = wav.count + (counted ? more.count : 0) - 8
    wav += more
    wav.replaceSubrange(4..<8, with: littleEndian(size))
    try wav.write(to: url)
    return url
}

/// Zeros read as one empty chunk after another, and a damaged file may end in any amount of them.
@Test(arguments: [true, false])
func givesUpInALongTailOfZeros(counted: Bool) async throws {
    let folder = try Folder()
    let url = try wav(in: folder, followedBy: Data(count: 80_000), counted: counted)

    var chunks = 0
    #expect(wavInfo("IPRD", of: url) { chunks += 1 } == nil)
    // A few hundred at the most, and past the end that the RIFF declares, none.
    #expect((1...(counted ? 500 : 20)).contains(chunks), "\(chunks) chunks")
    #expect(try await SongFile(url: url).album == nil)
}

@Test(arguments: [
    // The file ends in the middle of the entry, of the list's name, and of a chunk's header.
    infoList(Data("IPRD".utf8) + littleEndian(40) + Data("Night".utf8)),
    Data("LIST".utf8) + littleEndian(40) + Data("IN".utf8),
    Data("LIS".utf8),
    // Lengths far past the end of the file.
    chunk("junk", Data(), length: 0xFFFF_FFFF) + infoList(chunk("IPRD", Data("Night\0".utf8))),
    infoList(chunk("IPRD", Data("Night".utf8), length: 0xFFFF_FFFF)),
])
func opensASongWithADamagedList(tail: Data) async throws {
    let folder = try Folder()
    let url = try wav(in: folder, followedBy: tail)

    #expect(try await SongFile(url: url).album == nil)
}

/// Older programs write a single byte for an accented letter.
@Test func readsAnAlbumInTheOldEncoding() async throws {
    let folder = try Folder()
    let album = try #require("Café – Nuit".data(using: .windowsCP1252))
    let url = try wav(in: folder, followedBy: infoList(chunk("IPRD", album + [0])))

    #expect(try await SongFile(url: url).album == "Café – Nuit")
}

/// Only the first 4,096 bytes are read, which may end inside a character of two, three or four.
@Test(arguments: [("é", 4_095), ("€", 4_094), ("𝄞", 4_093)])
func cutsALongAlbumBetweenCharacters(character: String, before: Int) async throws {
    let folder = try Folder()
    let start = String(repeating: "a", count: before)
    let album = Data((start + character + "and more").utf8) + [0]
    let url = try wav(in: folder, followedBy: infoList(chunk("IPRD", album)))

    #expect(try await SongFile(url: url).album == start)
}

@Test func noAlbumWithoutATag() async throws {
    let folder = try Folder()
    let mp3 = try #require(Bundle.module.url(forResource: "click", withExtension: "mp3", subdirectory: "Fixtures"))
    #expect(try await SongFile(url: mp3).album == nil)
    #expect(try await SongFile(url: folder.write("Night Drive.wav")).album == nil)
}

/// Core Audio trims an MP3's padding itself only if the tag names LAME. The fixture's names FFmpeg's
/// encoder, so both routes must give the same samples: none trimmed twice, none left behind.
@Test func trimsMP3PaddingWhicheverEncoderRecordedIt() async throws {
    let folder = try Folder()
    let url = try #require(Bundle.module.url(forResource: "click", withExtension: "mp3", subdirectory: "Fixtures"))
    var bytes = try Data(contentsOf: url)
    let name = try #require(bytes.range(of: Data("Lavc63.24".utf8)))
    bytes.replaceSubrange(name, with: Data("LAME3.100".utf8))
    let renamed = folder.url.appending(path: "lame.mp3")
    try bytes.write(to: renamed)

    let ours = try await decoded(SongFile(url: url))
    let coreAudios = try await decoded(SongFile(url: renamed))
    #expect(ours.count == 144_000)
    #expect(coreAudios.count == 144_000)
    #expect(zip(ours, coreAudios).allSatisfy { abs($0 - $1) < 0.001 })
    #expect(abs(clickTime(ours) - 1) <= 0.001)
}

@Test func refusesBadFiles() async throws {
    let folder = try Folder()
    let text = folder.url.appending(path: "notes.mp3")
    try String(repeating: "These are not the sounds you are looking for.\n", count: 2_000)
        .write(to: text, atomically: true, encoding: .utf8)
    let silence = try folder.write("silence.wav", seconds: 10) { _ in 0 }
    let short = try folder.write("short.wav", seconds: 0.5)
    let missing = folder.url.appending(path: "missing.wav")

    await #expect(throws: SongError.unreadable) { try await SongFile(url: text) }
    await #expect(throws: SongError.unreadable) { try await SongFile(url: missing) }
    await #expect(throws: SongError.silent) { try await SongFile(url: silence) }
    await #expect(throws: SongError.tooShort) { try await SongFile(url: short) }
}

private func stereo(_ url: URL, from start: Double = 0) throws -> (left: [Float], right: [Float]) {
    let reader = try SongReader(url: url, channels: 2, from: start)
    var samples: [Float] = []
    while let next = try reader.next() { samples += next }
    return (stride(from: 0, to: samples.count, by: 2).map { samples[$0] },
            stride(from: 1, to: samples.count, by: 2).map { samples[$0] })
}

/// Export plays the song in stereo, from the same moment as the analysis hears it.
@Test func stereoStartsWhereTheAnalysisDoes() async throws {
    let url = try #require(Bundle.module.url(forResource: "click", withExtension: "mp3", subdirectory: "Fixtures"))
    let mono = try await decoded(SongFile(url: url))
    let (left, right) = try stereo(url)
    #expect(left.count == mono.count)
    #expect(right == left)
    #expect(zip(left, mono).allSatisfy { abs($0 - $1) < 0.001 })
}

/// Live playback starts reading part of the way through, export at the beginning.
@Test(arguments: [44_100.0, 48_000], [0.0, 0.4, 1.0]) func readsFromAnywhere(rate: Double, start: Double) async throws {
    let folder = try Folder()
    var settings = pcm16
    settings[AVSampleRateKey] = rate
    try expectSameSound(folder.write("song.wav", settings: settings), from: start)
}

@Test(arguments: [0.1, 0.4, 0.7]) func readsAnMP3FromAnywhere(start: Double) throws {
    let url = try #require(Bundle.module.url(forResource: "click", withExtension: "mp3", subdirectory: "Fixtures"))
    try expectSameSound(url, from: start)
}

private func expectSameSound(_ url: URL, from start: Double) throws {
    let whole = try stereo(url).left, part = try stereo(url, from: start).left
    let skipped = Int((start * 48_000).rounded())
    #expect(abs(whole.count - skipped - part.count) <= 2)
    // Resampling takes there to be silence before the start, which shows in the first millisecond.
    let worst = zip(whole[skipped...], part).map { abs($0 - $1) }.enumerated().dropFirst(48)
        .max { $0.element < $1.element }
    #expect(try #require(worst).element < 0.001, "\(String(describing: worst))")
}

@Test func stereoKeepsTheChannelsApart() async throws {
    let folder = try Folder()
    var settings = pcm16
    settings[AVNumberOfChannelsKey] = 2
    let url = folder.url.appending(path: "left.wav")
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 88_200))
    buffer.frameLength = 88_200
    let channels = try #require(buffer.floatChannelData)
    for frame in 0..<88_200 {
        channels[0][frame] = 0.5
        channels[1][frame] = -0.25
    }
    try file.write(from: buffer)
    file.close()

    let (left, right) = try stereo(url)
    #expect(left.count == 96_000)
    #expect(abs(left[48_000] - 0.5) < 0.01)
    #expect(abs(right[48_000] + 0.25) < 0.01)
}

/// A 7.5 s song in 3 s blocks overlapping by 1 s: starts every 2 s, the last one short.
@Test func blocksOverlapAndCoverTheSong() async throws {
    let folder = try Folder()
    let song = try await SongFile(url: folder.write("long.wav", seconds: 7.5))
    let whole = try await decoded(song)
    let blocks = try await allBlocks(song, seconds: 3, overlap: 1)
    #expect(blocks.map(\.start) == [0, 2, 4, 6])
    #expect(blocks.map(\.samples.count) == [144_000, 144_000, 144_000, 72_000])
    for block in blocks {
        let first = Int(block.start * 48_000)
        #expect(block.samples == Array(whole[first..<first + block.samples.count]))
    }
}

/// No extra block that would only repeat the overlap of the one before.
@Test func blocksStopAtTheEndOfTheSong() async throws {
    let folder = try Folder()
    let song = try await SongFile(url: folder.write("exact.wav", seconds: 5))
    let blocks = try await allBlocks(song, seconds: 3, overlap: 1)
    #expect(blocks.map(\.start) == [0, 2])
    #expect(blocks.map(\.samples.count) == [144_000, 144_000])
}
