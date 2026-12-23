import Foundation
import WaveCore

/// The song is analysed a block at a time, so that it never sits in memory whole. Each block overlaps the next,
/// and what each found is taken up to the middle of the overlap, well away from where it had to guess what came
/// before or after.
private let blockSeconds = 30.0
/// From where a block starts to the cut between it and the one before. What was already sounding has settled by
/// then, so no note is taken from where it would look new.
private let cutIn = noteSettlingTime
private let overlapSeconds = 2 * cutIn
/// Blocks analysed at once. Each is heavy on memory while it is worked on, and three keep the whole analysis
/// to about half a gigabyte.
private let blocksAtOnce = 3

private let blockLength = Int(blockSeconds * outputRate)
private let blockHop = blockLength - Int(overlapSeconds * outputRate)
/// A note is not found at quite the same time in two blocks, so the earlier one is heard until this much after
/// the cut, and what both heard is then taken once.
private let noteLeeway = 0.03

/// Finds everything in a song that the picture needs.
public struct SongAnalyser: Sendable {
    public init() {}

    /// Reports how far it has got, from 0 to 1. Cancelling the task stops it within a block, and it then throws
    /// `CancellationError`.
    public func analyse(_ song: SongFile, progress: @Sendable (Double) -> Void) async throws -> Score {
        progress(0)
        let total = Int((song.duration * outputRate).rounded())
        let count = 1 + max(total - blockLength + blockHop - 1, 0) / blockHop
        var found = [Findings?](repeating: nil, count: count)

        try await withThrowingTaskGroup(of: (Int, Findings).self) { group in
            var started = 0, finished = 0
            func takeOne() async throws {
                guard let (number, findings) = try await group.next() else { return }
                found[number] = findings
                finished += 1
                // Weighing it all up comes after the last block.
                progress(Double(finished) / Double(count + 1))
            }

            for try await block in song.blocks(seconds: blockSeconds, overlap: overlapSeconds) {
                if started - finished >= blocksAtOnce { try await takeOne() }
                let number = started
                group.addTask {
                    (number, try findings(in: block.samples, isFirst: number == 0, isLast: number == count - 1))
                }
                started += 1
            }
            while finished < started { try await takeOne() }
        }
        // The blocks just end early when the task is cancelled.
        try Task.checkCancellation()

        let score = score(of: found.compactMap { $0 }, duration: song.duration)
        progress(1)
        return score
    }
}

/// What one block holds of the part of the song that is taken from it, before any of it is weighed against the
/// rest. Times and frames are counted from the start of the block.
private struct Findings: Sendable {
    var notes: [NoteCandidate]
    var kicks, hits: [Rise]
    var pads: [PadFrame]
    var meanSquares: [Float]
    var waveform: [Int16]
}

private func findings(in samples: [Float], isFirst: Bool, isLast: Bool) throws -> Findings {
    /// The part taken from this block of something with an entry every `step` samples.
    func part(step: Int) -> Range<Int> {
        let start = isFirst ? 0 : Int(cutIn * outputRate) / step
        let end = isLast ? Int.max : Int((blockSeconds - cutIn) * outputRate) / step
        return start..<end
    }

    try Task.checkCancellation()
    let drums = hitRises(samples)
    try Task.checkCancellation()
    let notes = noteCandidates(samples, kicks: rateRises(drums.kicks))
    try Task.checkCancellation()
    let pads = padFrames(samples)
    let meanSquares = meanSquares(samples)
    let waveform = reducedWaveform(samples)

    // Hits are found in exactly the same frames by both blocks, and the curves have the same entries.
    let frames = part(step: hopSamples), entries = part(step: curveStep).clamped(to: pads.indices)
    let sound = part(step: waveformStep).clamped(to: waveform.indices)
    let from = isFirst ? 0 : cutIn, to = isLast ? .infinity : blockSeconds - cutIn + noteLeeway
    return Findings(
        notes: notes.filter { $0.time >= from && $0.time < to },
        kicks: drums.kicks.filter { frames.contains($0.frame) },
        hits: drums.hits.filter { frames.contains($0.frame) },
        pads: Array(pads[entries]),
        meanSquares: Array(meanSquares[entries]),
        waveform: Array(waveform[sound]))
}

/// Joins the blocks and rates everything against the whole song.
private func score(of blocks: [Findings], duration: Double) -> Score {
    let starts = blocks.indices.map { $0 * blockHop }
    let notes = zip(blocks, starts).flatMap { block, start in
        block.notes.map { note in
            var note = note
            note.time += Double(start) / outputRate
            return note
        }
    }
    func joined(_ rises: KeyPath<Findings, [Rise]>) -> [Rise] {
        zip(blocks, starts).flatMap { block, start in
            block[keyPath: rises].map { rise in
                var rise = rise
                // A block starts on a whole number of the spectrograms' frames.
                rise.frame += start / hopSamples
                return rise
            }
        }
    }
    let meanSquares = blocks.flatMap(\.meanSquares)

    return Score(
        duration: duration,
        notes: rateNotes(distinct(notes.sorted { $0.time < $1.time })).sorted { $0.time < $1.time },
        kicks: rateRises(joined(\.kicks)),
        hits: rateHits(joined(\.hits)),
        pads: ratePads(blocks.flatMap(\.pads), loud: loudMeanSquare(meanSquares)),
        loudness: rateLoudness(meanSquares),
        waveform: Waveform(samples: blocks.flatMap(\.waveform)))
}
