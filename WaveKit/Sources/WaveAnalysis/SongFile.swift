@preconcurrency import AVFoundation
import Accelerate
import AudioToolbox

/// Why a song could not be read.
public enum SongError: Error, Equatable {
    /// Not an audio file, damaged, or not there.
    case unreadable
    /// The file has DRM.
    case protected
    /// No sample rises above -60 dBFS.
    case silent
    /// Under 1 s.
    case tooShort
}

/// The rate every song is delivered at, whatever it was recorded at.
let outputRate = 48_000.0

/// A finished song on disk, read a piece at a time so that it never sits in memory whole.
public struct SongFile: Sendable {
    public let url: URL
    /// In seconds.
    public let duration: Double
    /// The file's title tag, else the file name without its extension.
    public let title: String
    /// The file's album tag, or nil if it has none or a blank one.
    public let album: String?

    /// Reads through the whole file once, to measure it and to check that it can be heard.
    public init(url: URL) async throws {
        let asset = AVURLAsset(url: url)
        if (try? await asset.load(.hasProtectedContent)) == true { throw SongError.protected }

        var reader = try ChunkReader(url: url)
        var frames = 0
        var peak: Float = 0
        while let chunk = try reader.next() {
            try Task.checkCancellation()
            let count = Int(chunk.frameLength)
            frames += count
            for channel in chunk.channels {
                peak = max(peak, vDSP.maximumMagnitude(UnsafeBufferPointer(start: channel, count: count)))
            }
        }

        let duration = Double(frames) / reader.sampleRate
        guard duration >= 1 else { throw SongError.tooShort }
        guard peak > 0.001 else { throw SongError.silent }

        self.url = url
        self.duration = duration
        let title = await tag(.commonIdentifierTitle, orInfo: kAFInfoDictionary_Title, of: asset, at: url)
        self.title = title ?? url.deletingPathExtension().lastPathComponent
        album = await tag(.commonIdentifierAlbumName, orInfo: kAFInfoDictionary_Album, orInWav: "IPRD",
                          of: asset, at: url)
    }

    /// The song as mono 48 kHz samples, in blocks that each start `seconds - overlap` after the one before.
    /// `start` is the song time of a block's first sample.
    ///
    /// The whole song is `(duration * 48_000).rounded()` samples. Every block but the last holds exactly
    /// `seconds` of them. The last is the first block to reach the end of the song: it stops there, with no
    /// padding, so it is usually shorter. It always holds more than `overlap` seconds, except when it is the
    /// only block, so no block merely repeats the end of the one before.
    ///
    /// The file is decoded only as blocks are asked for. `seconds` must be greater than `overlap`.
    public func blocks(seconds: Double, overlap: Double)
        -> AsyncThrowingStream<(start: Double, samples: [Float]), Error> {
        let length = Int((seconds * outputRate).rounded())
        let hop = length - Int((overlap * outputRate).rounded())
        precondition(overlap >= 0 && hop > 0, "blocks need seconds > overlap >= 0")
        let cutter = BlockCutter(url: url, total: Int((duration * outputRate).rounded()),
                                 length: length, hop: hop)
        return AsyncThrowingStream(unfolding: { try await cutter.next() })
    }
}

/// Cuts the stream of samples into overlapping blocks.
private actor BlockCutter {
    private let url: URL
    private let total, length, hop: Int
    private var reader: SongReader?
    /// Samples read but not yet finished with, beginning at sample `position`.
    private var pending: [Float] = []
    private var position = 0
    private var finished = false

    init(url: URL, total: Int, length: Int, hop: Int) {
        self.url = url
        self.total = total
        self.length = length
        self.hop = hop
    }

    func next() throws -> (start: Double, samples: [Float])? {
        try Task.checkCancellation()
        guard !finished else { return nil }
        let reader = try self.reader ?? SongReader(url: url, channels: 1)
        self.reader = reader

        let wanted = min(length, total - position)
        while pending.count < wanted {
            // Resampling can end a sample or two short of the measured length: make it up with silence.
            pending += try reader.next() ?? [Float](repeating: 0, count: wanted - pending.count)
        }
        let block = (start: Double(position) / outputRate, samples: Array(pending[..<wanted]))

        if position + wanted >= total {
            finished = true
            pending = []
            self.reader = nil
        } else {
            pending.removeFirst(hop)
            position += hop
        }
        return block
    }
}

/// Decodes a file a chunk at a time, at its own sample rate and channel count.
private struct ChunkReader {
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    /// The frame after the last one that belongs to the song.
    private let end: AVAudioFramePosition

    var sampleRate: Double { file.processingFormat.sampleRate }

    /// Starts at the frame nearest to a song time.
    init(url: URL, from start: Double = 0) throws {
        do { file = try AVAudioFile(forReading: url) } catch { throw SongError.unreadable }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32_768)
        else { throw SongError.unreadable }
        self.buffer = buffer
        let padding = leftoverPadding(of: url)
        let first = AVAudioFramePosition(padding.lead)
            + AVAudioFramePosition((start * file.processingFormat.sampleRate).rounded())
        file.framePosition = min(first, file.length)
        end = file.length - AVAudioFramePosition(padding.tail)
    }

    /// The next chunk, or nil at the end. The buffer is reused by the following call.
    mutating func next() throws -> AVAudioPCMBuffer? {
        guard file.framePosition < end else { return nil }
        let count = AVAudioFrameCount(min(end - file.framePosition, AVAudioFramePosition(buffer.frameCapacity)))
        do { try file.read(into: buffer, frameCount: count) } catch { throw SongError.unreadable }
        return buffer.frameLength > 0 ? buffer : nil
    }
}

private extension AVAudioPCMBuffer {
    /// One pointer per channel of a deinterleaved float buffer.
    var channels: [UnsafeMutablePointer<Float>] {
        guard let data = floatChannelData else { return [] }
        return (0..<Int(format.channelCount)).map { data[$0] }
    }
}

/// A song's sound at 48 kHz. Analysis, export and live playback all read it through this, so that all count time
/// from the same moment. Used by one task at a time.
public final class SongReader: @unchecked Sendable {
    private var reader: ChunkReader
    private let converter: AVAudioConverter
    private let input, output: AVAudioPCMBuffer
    private var readError: Error?

    /// One channel is the average of all the file's. Two are its first two, or its only one twice.
    /// - Parameter start: The song time of the first sample, in seconds from 0.
    public init(url: URL, channels: Int, from start: Double = 0) throws {
        precondition(channels == 1 || channels == 2, "a song is read as one channel or two")
        reader = try ChunkReader(url: url, from: start)
        let count = AVAudioChannelCount(channels)
        guard let source = AVAudioFormat(standardFormatWithSampleRate: reader.sampleRate, channels: count),
              let target = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: count),
              let converter = AVAudioConverter(from: source, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 32_768),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 32_768)
        else { throw SongError.unreadable }
        self.converter = converter
        self.input = input
        self.output = output
    }

    /// The next samples, the two channels of stereo taking turns, or nil at the end.
    public func next() throws -> [Float]? {
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { [self] _, inputStatus in
            do {
                if let chunk = try reader.next() {
                    take(chunk)
                    inputStatus.pointee = .haveData
                    return input
                }
            } catch {
                readError = error
            }
            inputStatus.pointee = .endOfStream
            return nil
        }
        if let readError { throw readError }
        guard status != .error else { throw SongError.unreadable }
        let frames = Int(output.frameLength), channels = output.channels
        guard frames > 0, !channels.isEmpty else { return nil }
        var samples = [Float](repeating: 0, count: frames * channels.count)
        samples.withUnsafeMutableBufferPointer { samples in
            guard let base = samples.baseAddress else { return }
            for (number, channel) in channels.enumerated() {
                var one: Float = 1
                vDSP_vsmul(channel, 1, &one, base + number, vDSP_Stride(channels.count), vDSP_Length(frames))
            }
        }
        return samples
    }

    /// Puts the chunk into `input`, which has one channel or two.
    private func take(_ chunk: AVAudioPCMBuffer) {
        let count = vDSP_Length(chunk.frameLength)
        let from = chunk.channels, to = input.channels
        guard let first = from.first, let mixed = to.first else { return }
        input.frameLength = chunk.frameLength
        if to.count == 1 {
            vDSP_vclr(mixed, 1, count)
            for channel in from { vDSP_vadd(mixed, 1, channel, 1, mixed, 1, count) }
            var share = 1 / Float(from.count)
            vDSP_vsmul(mixed, 1, &share, mixed, 1, count)
        } else {
            mixed.update(from: first, count: Int(count))
            to[1].update(from: from.count > 1 ? from[1] : first, count: Int(count))
        }
    }
}

// MARK: - What AVFoundation leaves out

private func withAudioFile<Result>(_ url: URL, _ body: (AudioFileID) -> Result?) -> Result? {
    var file: AudioFileID?
    guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr, let file else { return nil }
    defer { AudioFileClose(file) }
    return body(file)
}

/// A tag of a file, trimmed, or nil if it has none or a blank one.
private func tag(_ identifier: AVMetadataIdentifier, orInfo key: String, orInWav entry: String? = nil,
                 of asset: AVURLAsset, at url: URL) async -> String? {
    var written = await writtenTag(identifier, orInfo: key, of: asset, at: url)
    if written == nil, let entry { written = wavInfo(entry, of: url) }
    let found = written?.trimmingCharacters(in: .whitespacesAndNewlines)
    return found.flatMap { $0.isEmpty ? nil : $0 }
}

/// AVFoundation finds tags in MP3 and M4A files, but not in WAV files and not in every AIFF: for those, Core Audio
/// is asked, by another name.
private func writtenTag(_ identifier: AVMetadataIdentifier, orInfo key: String,
                        of asset: AVURLAsset, at url: URL) async -> String? {
    if let metadata = try? await asset.load(.commonMetadata),
       let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier).first,
       let value = try? await item.load(.stringValue) {
        return value
    }
    let info: String? = withAudioFile(url) { file in
        var dictionary: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout.size(ofValue: dictionary))
        guard AudioFileGetProperty(file, kAudioFilePropertyInfoDictionary, &size, &dictionary) == noErr,
              let entries = dictionary?.takeRetainedValue() as? [String: Any]
        else { return nil }
        return entries[key] as? String
    }
    guard let value = info else { return nil }
    // Core Audio takes these tags to be in an old single-byte encoding, but most programs now write UTF-8.
    for encoding in [String.Encoding.windowsCP1252, .isoLatin1] {
        if let bytes = value.data(using: encoding), let repaired = String(data: bytes, encoding: .utf8) {
            return repaired
        }
    }
    return value
}

/// A real WAV file has some tens of chunks. A damaged one may seem to have millions: zeros read as one empty chunk
/// after another.
private let mostChunks = 500
/// The bytes read of a text in a WAV file.
private let longestText = 4_096

/// A text from a WAV file's list of information, for what Core Audio leaves there: the album, for one.
/// `visit` is called for each chunk looked at, for the tests to count.
func wavInfo(_ name: String, of url: URL, visit: () -> Void = {}) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    func read(_ count: Int) -> [UInt8]? {
        guard let data = try? handle.read(upToCount: count), data.count == count else { return nil }
        return [UInt8](data)
    }
    var visited = 0
    /// The name and length of the chunk starting here, and where the one after it starts.
    func chunk() -> (name: String, length: Int, next: UInt64)? {
        guard visited < mostChunks, let header = read(8), let start = try? handle.offset() else { return nil }
        visited += 1
        visit()
        let length = header[4...].reversed().reduce(0) { $0 << 8 | Int($1) }
        // A chunk of an odd length is followed by a byte of padding.
        return (String(decoding: header[..<4], as: UTF8.self), length, start + UInt64(length + length % 2))
    }

    /// The chunk starting here, if that is before `end`.
    func chunk(before end: UInt64) -> (name: String, length: Int, next: UInt64)? {
        guard let offset = try? handle.offset(), offset < end else { return nil }
        return chunk()
    }

    // The RIFF chunk holds all the others, and what lies past its end is not part of the file.
    guard let riff = chunk(), riff.name == "RIFF", read(4) == Array("WAVE".utf8) else { return nil }
    while let outer = chunk(before: riff.next) {
        if outer.name == "LIST", read(4) == Array("INFO".utf8) {
            while let entry = chunk(before: min(outer.next, riff.next)) {
                if entry.name == name {
                    guard let bytes = read(min(entry.length, longestText)) else { return nil }
                    let text = bytes.prefix { $0 != 0 }
                    // A text too long to be read whole may be cut inside a UTF-8 character, leaving up to 3 bytes
                    // of it to drop.
                    let isCut = entry.length > longestText && text.count == bytes.count
                    // Most programs now write UTF-8; older ones an old single-byte encoding.
                    for dropped in 0...(isCut ? 3 : 0) {
                        if let whole = String(bytes: text.dropLast(dropped), encoding: .utf8) { return whole }
                    }
                    return String(bytes: text, encoding: .windowsCP1252)
                }
                guard (try? handle.seek(toOffset: entry.next)) != nil else { return nil }
            }
        }
        guard (try? handle.seek(toOffset: outer.next)) != nil else { return nil }
    }
    return nil
}

/// The encoder padding, in frames, that reading an MP3 would still return at its start and end.
/// Core Audio removes it only when LAME itself wrote the tag that records it, not, say, FFmpeg.
private func leftoverPadding(of url: URL) -> (lead: Int, tail: Int) {
    let alreadyRemoved = withAudioFile(url) { file in
        var table = AudioFilePacketTableInfo()
        var size = UInt32(MemoryLayout.size(ofValue: table))
        return AudioFileGetProperty(file, kAudioFilePropertyPacketTableInfo, &size, &table) == noErr
            && (table.mPrimingFrames > 0 || table.mRemainderFrames > 0)
    }
    return alreadyRemoved == false ? recordedPadding(of: url) : (0, 0)
}

/// The delay and padding written in the Xing header of an MP3's first frame, or zeros if there are none.
private func recordedPadding(of url: URL) -> (lead: Int, tail: Int) {
    let none = (lead: 0, tail: 0)
    guard let handle = try? FileHandle(forReadingFrom: url) else { return none }
    defer { try? handle.close() }

    // Skip the ID3v2 tag, whose length is four bytes of seven bits each.
    let id3 = [UInt8]((try? handle.read(upToCount: 10)) ?? Data())
    var start = 0
    if id3.count == 10, id3.starts(with: "ID3".utf8) {
        start = 10 + id3[6...9].reduce(0) { $0 << 7 | Int($1) } + (id3[5] & 0x10 == 0 ? 0 : 10)
    }
    guard (try? handle.seek(toOffset: UInt64(start))) != nil,
          let data = try? handle.read(upToCount: 200), data.count == 200
    else { return none }
    let frame = [UInt8](data)

    // An MPEG layer III frame, holding "Xing" or "Info" just after its side information.
    guard frame[0] == 0xFF, frame[1] & 0xE6 == 0xE2 else { return none }
    let mpeg1 = frame[1] & 0x18 == 0x18
    let mono = frame[3] >> 6 == 3
    var offset = 4 + (mpeg1 ? (mono ? 17 : 32) : (mono ? 9 : 17))
    let name = String(decoding: frame[offset..<offset + 4], as: UTF8.self)
    guard name == "Xing" || name == "Info" else { return none }

    // Four flags say which optional fields come before the encoder's own part.
    let flags = frame[offset + 7]
    offset += 8
    for (flag, length) in [(1, 4), (2, 4), (4, 100), (8, 4)] where flags & UInt8(flag) != 0 { offset += length }

    let encoder = String(decoding: frame[offset..<offset + 4], as: UTF8.self)
    guard ["LAME", "Lavc", "Lavf"].contains(encoder) else { return none }
    // Two 12-bit numbers, 21 bytes in.
    return (lead: Int(frame[offset + 21]) << 4 | Int(frame[offset + 22]) >> 4,
            tail: Int(frame[offset + 22] & 0x0F) << 8 | Int(frame[offset + 23]))
}
