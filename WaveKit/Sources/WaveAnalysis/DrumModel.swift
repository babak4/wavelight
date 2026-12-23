import Accelerate
import Foundation

// A typical strike of a bass drum is a pitch that falls fast and then rings on, with whatever notes are played
// with most strikes beside it. This tells the drum from the notes.

// MARK: - Fitting

/// The least-squares sizes of `shapes` that together come nearest to `signal`.
func sizes(of shapes: [[Float]], in signal: [Float]) -> [Double] {
    let count = shapes.count
    var matrix = shapes.map { row in shapes.map { Double(vDSP.dot(row, $0)) } }
    var sizes = shapes.map { Double(vDSP.dot($0, signal)) }
    // A slight ridge, so that shapes that are nearly the same cannot cancel each other out.
    for row in 0..<count { matrix[row][row] = matrix[row][row] * (1 + 1e-6) + 1e-12 }
    for row in 0..<count {
        for other in row + 1..<count {
            let share = matrix[other][row] / matrix[row][row]
            for column in row..<count { matrix[other][column] -= share * matrix[row][column] }
            sizes[other] -= share * sizes[row]
        }
    }
    for row in (0..<count).reversed() {
        for column in row + 1..<count { sizes[row] -= matrix[row][column] * sizes[column] }
        sizes[row] /= matrix[row][row]
    }
    return sizes
}

/// `shapes` of these sizes, added up.
private func sum(_ shapes: [[Float]], _ sizes: some Sequence<Double>, count: Int) -> [Float] {
    zip(shapes, sizes).reduce([Float](repeating: 0, count: count)) { vDSP.add($0, vDSP.multiply(Float($1.1), $1.0)) }
}

/// What the best fit of `shapes` leaves of `signal`.
private func rest(of signal: [Float], without shapes: [[Float]]) -> [Float] {
    vDSP.subtract(signal, sum(shapes, sizes(of: shapes, in: signal), count: signal.count))
}

private func clamp(_ value: Double, _ most: Double) -> Double { min(max(value, -most), most) }

/// A sine that dies away.
struct DyingTone {
    var frequency: Double
    /// Its level falls by a factor of e this many times a second.
    var decay: Double
    /// The amplitudes of its cosine and sine at time zero, when the drum is struck.
    var cosine: Float = 0, sine: Float = 0

    /// Its cosine and sine at `times`, in seconds after the strike, as if each were 1 at time zero.
    func waves(_ times: [Float]) -> [[Float]] {
        let angle = vDSP.multiply(Float(2 * .pi * frequency), times)
        let level = vForce.exp(vDSP.multiply(Float(-decay), times))
        return [vDSP.multiply(level, vForce.cos(angle)), vDSP.multiply(level, vForce.sin(angle))]
    }

    func sound(_ times: [Float]) -> [Float] {
        let waves = waves(times)
        return vDSP.add(vDSP.multiply(cosine, waves[0]), vDSP.multiply(sine, waves[1]))
    }

    /// The same a quarter of a turn on.
    func turned(_ times: [Float]) -> [Float] {
        DyingTone(frequency: frequency, decay: decay, cosine: sine, sine: -cosine).sound(times)
    }

    /// How its sound changes with its frequency and with its decay.
    func slopes(_ times: [Float]) -> [[Float]] {
        [vDSP.multiply(Float(2 * Double.pi), vDSP.multiply(times, turned(times))),
         vDSP.multiply(-1, vDSP.multiply(times, sound(times)))]
    }

    /// Moves it by steps of frequency and decay, but not far at once.
    mutating func move(_ frequencyStep: Double, _ decayStep: Double, share: Double = 1) {
        frequency = max(frequency + share * clamp(frequencyStep, 1.5), 25)
        decay = min(max(decay + share * clamp(decayStep, 4), 0), 40)
    }

    func level(at time: Double = 0.1) -> Float { hypot(cosine, sine) * Float(exp(-time * decay)) }
}

// MARK: - The drum

/// The drum in a typical strike.
struct Drum {
    /// It alone, from `beforeKick` samples before the strike.
    private(set) var sound: [Float] = []
    /// Whether it has overtones.
    private(set) var distorted = false

    /// Samples from each one looked at to the next. There is nothing in a typical strike above 700 Hz.
    private static let step = 24
    /// Where the pitch has mostly settled, from the start of the typical strike.
    private static let settled = beforeKick + Int(outputRate) * 95 / 1000

    /// One way to tell a strike apart: the tone the drum settles on, how it gets there, the notes beside it,
    /// and what of the start of the strike is not those notes.
    private struct Account {
        let own: Int
        var sweep: Sweep
        let glide: Glide
        var notes: [Int]
        var opening: [Float]
    }

    private static func seconds(_ samples: some Sequence<Int>) -> [Float] {
        samples.map { Float(Double($0 - beforeKick) / outputRate) }
    }

    /// `typical` is the middle of `strikes`. `beyond` gives the same for a stretch after the end of it, if
    /// enough strikes go on that long.
    init(typical: [Float], strikes: [[Float]], beyond: (Range<Int>) -> [Float]?) {
        let step = Self.step
        let low = stride(from: 0, to: typical.count, by: step).map { typical[$0] }
        func times(_ range: Range<Int>) -> [Float] { Self.seconds(range.map { $0 * step }) }
        let tail = Self.settled / step..<low.count - 3
        let tailTimes = times(tail), ending = Array(low[tail])
        var (tones, unexplained) = Self.tones(in: ending, tailTimes)

        let peak = vDSP.maximumMagnitude(low)
        let began = low.firstIndex { abs($0) > 0.1 * peak } ?? 0
        let start = min(began + 6, tail.lowerBound - 40)
        let startTimes = times(start..<tail.lowerBound), opening = Array(low[start..<tail.lowerBound])
        let wholeTimes = times(start..<tail.upperBound), whole = Array(low[start..<tail.upperBound])
        let clear = max(vDSP.sumOfSquares(opening), 1e-12)

        // Notes: tones that are loud enough, last long enough, and are there at most strikes.
        let often = Self.presence(of: tones, in: strikes.map { strike in tail.map { strike[$0 * step] } }, tailTimes)
        let notes = tones.indices.filter { index in
            tones[index].decay < 16 && tones[index].level() > 0.02 * peak && often[index] > 0.6
                && (tones[index].frequency < 150 || Self.soundsFromTheStart(tones[index].frequency, ending, tailTimes))
        }.sorted { tones[$0].level() > tones[$1].level() }
        // What the drum may settle on, the loudest first.
        let choices = tones.indices.filter {
            tones[$0].frequency < 130 && tones[$0].decay < 35 && tones[$0].level(at: 0.04) > 0.02 * peak
        }.sorted { tones[$0].level(at: 0.04) > tones[$1].level(at: 0.04) }.prefix(4)

        /// Accounts for the strike as a fall to one tone beside certain notes.
        func attempt(_ own: Int, beside notes: [Int]) -> Account {
            let opening = notes.reduce(opening) { vDSP.subtract($0, tones[$1].sound(startTimes)) }
            let rest = notes.reduce(whole) { vDSP.subtract($0, tones[$1].sound(wholeTimes)) }
            var sweep = Sweep(to: tones[own], opening, startTimes, against: clear)
            let glide = Glide(near: sweep, rest, wholeTimes, tail: tail.lowerBound - start)
            sweep.consider(glide.phase(startTimes, turned: true), opening, startTimes, against: clear)
            return Account(own: own, sweep: sweep, glide: glide, notes: notes, opening: opening)
        }
        /// The same beside whichever notes make the start plainest: a note that sounds with every strike began
        /// with it, and the fall is plainer without it.
        func account(_ own: Int) -> Account {
            let notes = notes.filter { $0 != own }
            var best = attempt(own, beside: notes)
            guard !notes.isEmpty else { return best }
            let bare = attempt(own, beside: [])
            if bare.sweep.left < best.sweep.left { best = bare }
            for note in notes {
                let sound = tones[note].sound(startTimes), has = best.notes.contains(note)
                let opening = has ? vDSP.add(best.opening, sound) : vDSP.subtract(best.opening, sound)
                let left = Sweep.left(of: opening, best.sweep.phase, startTimes, against: clear)
                guard left < best.sweep.left else { continue }
                best.sweep.left = left
                best.opening = opening
                if has { best.notes.removeAll { $0 == note } } else { best.notes.append(note) }
            }
            return best
        }

        var found: Account?
        if let fit = StrikeFit.best(of: tones, choices: Array(choices), notes: notes, whole, wholeTimes), fit.left < 0.004 {
            // A plain fall and steady notes account for the whole of it, and that settles which is which.
            for (index, note) in zip(fit.numbers, fit.notes) { tones[index] = note }
            if abs(tones[fit.own].frequency - fit.glide.end) > 0.3 { tones[fit.own] = fit.glide.tone }
            let best = account(fit.own)
            let other = attempt(fit.own, beside: fit.numbers.filter { tones[$0].level() > 0.01 * peak })
            found = other.sweep.left < best.sweep.left ? other : best
        } else if let falling = choices.first(where: { index in
            // The drum was still falling to its own tone, so this cannot be followed back to the start.
            let sound = tones[index].sound(startTimes)
            return vDSP.dot(sound, opening) <= 0.25 * max(vDSP.sumOfSquares(sound), 1e-12)
        }) {
            found = account(falling)
        } else {
            found = choices.map(account).min { $0.sweep.left < $1.sweep.left }
        }
        var short = false
        if let account = found, let without = Self.withoutShortNote(account, tones, startTimes, against: clear) {
            found = without
            short = true
        }

        // A pitch that is still falling at the end has no tone of its own.
        let lasting = found.map(\.glide).flatMap { $0.left < 0.02 && $0.toFall(at: 0.095) > 2 ? $0 : nil }
        let own = lasting?.tone ?? found.map { tones[$0.own] }
        var drum = own.map { [$0] } ?? [], beside: [DyingTone] = []
        if lasting != nil {
            unexplained = ending
        } else {
            for (index, tone) in tones.enumerated() where index != found?.own {
                if let own, Self.isOvertone(tone, of: own) {
                    drum.append(tone)
                } else if found?.notes.contains(index) ?? notes.contains(index) {
                    beside.append(tone)
                }
            }
            if let own { drum += Self.moreOvertones(of: own, drum, beside, unexplained, tailTimes) }
        }
        distorted = drum.count > 1

        // Once the fall is over it is its own tone.
        let count = Int(outputRate) * 7 / 10
        let seconds = Self.seconds(0..<count), first = Array(seconds.prefix(typical.count))
        sound = drum.reduce([Float](repeating: 0, count: count)) { vDSP.add($0, $1.sound(seconds)) }
        // Until then it is all that was heard but the notes, unless something is left that the fall does not
        // explain: then it is only the fall.
        let opens = began * step
        let noted = beside.reduce([Float](repeating: 0, count: first.count)) { vDSP.add($0, $1.sound(first)) }
        let plain = typical.indices.map { typical[$0] - min(max(Float($0 - opens + 120) / 240, 0), 1) * noted[$0] }
        var swept = plain
        if let found, lasting == nil, found.sweep.left < 0.5 {
            let (sound, left) = found.sweep.sound(found.opening, startTimes, overtones: distorted ? [2, 3, 5, 7, 9] : [], at: first)
            if short || left > 0.006 { swept = sound }
        }
        for index in 0..<Self.settled {
            // The fall is not known in the first moment.
            let known = min(max(Float(index - opens - 6 * step) / 192, 0), 1)
            let mix = min(Float(Self.settled - index) / 480, 1)
            sound[index] = mix * (plain[index] + known * (swept[index] - plain[index])) + (1 - mix) * sound[index]
        }
        if let lasting {
            let glide = lasting.sound(first)
            for index in Self.settled - 480..<typical.count {
                let mix = min(Float(index - Self.settled + 480) / 480, Float(typical.count - index) / 480, 1)
                sound[index] += mix * (glide[index] - sound[index])
            }
        }
        if let own {
            follow(own, drum, beside, typical, beyond, from: lasting == nil ? Self.settled : typical.count - 480)
        }
    }

    /// The tones that make up `signal`, and what they leave of it.
    private static func tones(in signal: [Float], _ times: [Float]) -> (tones: [DyingTone], left: [Float]) {
        let whole = vDSP.sumOfSquares(signal)
        var tones: [DyingTone] = [], left = signal

        /// The energy that a tone takes from `signal`.
        func worth(_ frequency: Double, _ decay: Double, _ signal: [Float]) -> Float {
            let waves = DyingTone(frequency: frequency, decay: decay).waves(times)
            let cc = vDSP.sumOfSquares(waves[0]), ss = vDSP.sumOfSquares(waves[1]), cs = vDSP.dot(waves[0], waves[1])
            let c = vDSP.dot(signal, waves[0]), s = vDSP.dot(signal, waves[1])
            let apart = cc * ss - cs * cs
            return apart > 1e-6 * cc * ss ? (c * c * ss - 2 * c * s * cs + s * s * cc) / apart : 0
        }
        /// Finds how loud each is again.
        func refit() {
            let waves = tones.flatMap { $0.waves(times) }, found = sizes(of: waves, in: signal)
            for index in tones.indices {
                tones[index].cosine = Float(found[2 * index])
                tones[index].sine = Float(found[2 * index + 1])
            }
            left = vDSP.subtract(signal, sum(waves, found, count: signal.count))
        }

        let grid = (0..<440).map { 30 * pow(2, Double($0) / 96) }
        while tones.count < 12, whole > 1e-9, vDSP.sumOfSquares(left) > 0.0015 * whole {
            // The one that takes the most of what is left.
            var best = (tone: DyingTone(frequency: 0, decay: 0), worth: Float(0))
            for frequency in grid {
                for decay in [3.0, 8, 20] {
                    let worth = worth(frequency, decay, left)
                    if worth > best.worth { best = (DyingTone(frequency: frequency, decay: decay), worth) }
                }
            }
            if best.worth < 0.00075 * whole { break }
            tones.append(best.tone)
            refit()
            // Then each again beside the others.
            for size in [1, 0.6, 0.36] {
                for index in tones.indices {
                    let tone = tones[index], mine = vDSP.add(tone.sound(times), left)
                    var top = (tone, Float(-1))
                    for up in [-1.5, -0.75, 0, 0.75, 1.5] {
                        for faster in [-4.0, 0, 4] {
                            let frequency = max(tone.frequency + up * size, 25), decay = min(max(tone.decay + faster * size, 0), 40)
                            let worth = worth(frequency, decay, mine)
                            if worth > top.1 { top = (DyingTone(frequency: frequency, decay: decay), worth) }
                        }
                    }
                    tones[index] = top.0
                    refit()
                }
            }
            // Then all together, or tones close to each other settle too slowly.
            for _ in 0..<6 {
                let steps = sizes(of: tones.flatMap { $0.waves(times) + $0.slopes(times) }, in: left)
                let old = (tones, left)
                for index in tones.indices { tones[index].move(steps[4 * index + 2], steps[4 * index + 3]) }
                refit()
                if vDSP.sumOfSquares(left) >= vDSP.sumOfSquares(old.1) {
                    (tones, left) = old
                    break
                }
            }
        }
        return (tones, left)
    }

    /// At how many of the strikes, 0...1, each tone is there, in the same phase and about as loud.
    private static func presence(of tones: [DyingTone], in tails: [[Float]], _ times: [Float]) -> [Float] {
        let waves = tones.flatMap { $0.waves(times) }
        var counts = [Float](repeating: 0, count: tones.count)
        for tail in tails {
            let found = sizes(of: waves, in: tail)
            for (index, tone) in tones.enumerated() {
                let along = (Float(found[2 * index]) * tone.cosine + Float(found[2 * index + 1]) * tone.sine)
                    / max(tone.cosine * tone.cosine + tone.sine * tone.sine, 1e-12)
                if along > 0.5, along < 2 { counts[index] += 1 / Float(tails.count) }
            }
        }
        return counts
    }

    /// Whether a frequency is about as loud where `signal` begins as where it ends. A note that is struck
    /// after the drum is not.
    private static func soundsFromTheStart(_ frequency: Double, _ signal: [Float], _ times: [Float]) -> Bool {
        let block = 80
        let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: block, isHalfWindow: false)
        let waves = DyingTone(frequency: frequency, decay: 0).waves(times)
        func loud(_ first: Int) -> Float {
            let range = first..<first + block, piece = vDSP.multiply(hann, signal[range])
            return hypot(vDSP.dot(piece, waves[0][range]), vDSP.dot(piece, waves[1][range]))
        }
        return loud(0) > 0.6 * loud(signal.count - block)
    }

    /// A note struck with the drum may be over before the fall is, and so not be among the tones that are left
    /// at the end. This looks for one in the start of the strike, and takes it away.
    private static func withoutShortNote(_ account: Account, _ tones: [DyingTone], _ times: [Float], against whole: Float) -> Account? {
        guard account.sweep.left > 0.01 else { return nil }
        var sweep = account.sweep, least = sweep.left, pitch: Double?, note: [Float] = []

        func fit(_ frequency: Double) -> (frequency: Double, left: Float, note: [Float]) {
            let fall = Sweep.shapes(sweep.phase, times)
            let harmonics = (1...4).map { Double($0) * frequency }.filter { $0 < 650 }
                .flatMap { DyingTone(frequency: $0, decay: 3).waves(times) }
            let sizes = sizes(of: fall + harmonics, in: account.opening)
            let note = sum(harmonics, sizes[fall.count...], count: times.count)
            let rest = vDSP.subtract(vDSP.subtract(account.opening, note), sum(fall, sizes[..<fall.count], count: times.count))
            return (frequency, vDSP.sumOfSquares(rest) / whole, note)
        }
        // The better the note is known, the better the fall is, and the other way about.
        for _ in 0..<4 {
            let near = pitch.map { pitch in (-8...8).map { pitch * pow(2, Double($0) / 192) } }
                ?? (0..<130).map { 65 * pow(2, Double($0) / 48) }
            guard let best = near.map(fit).min(by: { $0.left < $1.left }), best.left < least else { break }
            (pitch, least, note) = best
            let rest = vDSP.subtract(account.opening, note)
            var next = Sweep(to: tones[account.own], rest, times, against: whole)
            next.consider(sweep.phase, rest, times, against: whole)
            sweep = next
        }
        guard !note.isEmpty, sweep.left < 0.4 * account.sweep.left else { return nil }
        var found = account
        found.sweep = sweep
        found.opening = vDSP.subtract(account.opening, note)
        return found
    }

    /// A distorted drum has overtones: strong odd ones, or weak even ones.
    private static func isOvertone(_ tone: DyingTone, of own: DyingTone) -> Bool {
        let multiple = (tone.frequency / own.frequency).rounded()
        return multiple >= 2 && abs(tone.frequency - multiple * own.frequency) < 2.5
            && tone.level() < (Int(multiple) % 2 == 1 ? 0.4 : 0.04) * own.level()
    }

    /// A drum that is distorted enough to be heard to be so has more overtones than were found.
    private static func moreOvertones(of own: DyingTone, _ drum: [DyingTone], _ beside: [DyingTone],
                                      _ unexplained: [Float], _ times: [Float]) -> [DyingTone] {
        guard let third = drum.first(where: { abs($0.frequency - 3 * own.frequency) < 2.5 }) else { return [] }
        var missing = stride(from: 5.0, through: 15, by: 2).map { $0 * third.frequency / 3 }
            .filter { frequency in frequency < 740 && (drum + beside).allSatisfy { abs($0.frequency - frequency) > 5 } }
            .map { DyingTone(frequency: $0, decay: third.decay) }
        let found = sizes(of: missing.flatMap { $0.waves(times) }, in: unexplained)
        for index in missing.indices {
            missing[index].cosine = Float(found[2 * index])
            missing[index].sine = Float(found[2 * index + 1])
        }
        return missing
    }

    /// Fits the drum's own tone again to each 40 ms, as its pitch may still be settling, and to find how long
    /// it goes on.
    private mutating func follow(_ own: DyingTone, _ drum: [DyingTone], _ beside: [DyingTone], _ typical: [Float],
                                 _ beyond: (Range<Int>) -> [Float]?, from settled: Int) {
        guard hypot(own.cosine, own.sine) > 0 else { return }
        let block = 1920, half = block / 2, first = settled - half
        let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: block, isHalfWindow: false)
        // How much of it is there in its own phase, and a quarter of a turn on.
        var turns: [(along: Float, across: Float)] = []
        for start in stride(from: first, through: sound.count - block, by: half) {
            let range = start..<start + block, seconds = Self.seconds(range), known = range.upperBound <= typical.count
            var turn: (along: Float, across: Float) = (0, 0)
            if turns.last?.along != 0, var heard = known ? Array(typical[range]) : beyond(range) {
                if known {
                    for tone in beside + drum where tone.frequency != own.frequency { heard = vDSP.subtract(heard, tone.sound(seconds)) }
                }
                let found = sizes(of: [own.sound(seconds), own.turned(seconds)].map { vDSP.multiply($0, hann) },
                                  in: vDSP.multiply(heard, hann))
                turn = (Float(found[0]), Float(found[1]))
                let length = hypot(turn.along, turn.across)
                if turn.along < 0.3 || abs(turn.across) > turn.along {
                    turn = (0, 0)
                } else if length > 1.25 {
                    turn = (turn.along * 1.25 / length, turn.across * 1.25 / length)
                }
            }
            turns.append(turn)
        }

        let range = settled - 480..<sound.count, seconds = Self.seconds(range)
        let between = range.map { index -> (length: Float, angle: Float) in
            let place = Float(index - settled) / Float(half)
            let low = min(max(Int(place), 0), turns.count - 1), high = min(low + 1, turns.count - 1)
            let part = min(max(place - Float(low), 0), 1)
            let along = turns[low].along + (turns[high].along - turns[low].along) * part
            let across = turns[low].across + (turns[high].across - turns[low].across) * part
            return (hypot(along, across), atan2(across, along))
        }
        // The overtones go on as long as it does, and turn as many times as far.
        for tone in drum {
            let multiple = Float((tone.frequency / own.frequency).rounded())
            let straight = tone.sound(seconds), turned = tone.turned(seconds)
            for (offset, index) in range.enumerated() {
                let (length, angle) = between[offset]
                let mix = min(Float(offset) / 480, 1)
                sound[index] += mix * ((length * cos(multiple * angle) - 1) * straight[offset] + length * sin(multiple * angle) * turned[offset])
            }
        }
    }
}

// MARK: - Falls

/// A sine whose pitch falls to a tone, in whatever way it does.
private struct Sweep {
    let tone: DyingTone
    /// The fall that the search began from: its first pitch, and the seconds it takes.
    private(set) var from: Double, time: Double
    /// Its phase at each time looked at.
    private(set) var phase: [Float] = []
    /// The share of the energy that it leaves unexplained.
    var left: Float = 1

    /// The fall to `tone` that explains `signal` best. `whole` is the energy it is measured against.
    init(to tone: DyingTone, _ signal: [Float], _ times: [Float], against whole: Float) {
        self.tone = tone
        let settled = vDSP.add(Float(atan2(-tone.sine, tone.cosine)), vDSP.multiply(Float(2 * .pi * tone.frequency), times))
        typealias Fall = (from: Double, time: Double, shape: Double)
        func phase(_ fall: Fall) -> [Float] {
            vDSP.subtract(settled, Sweep.turns(fall.from - tone.frequency, fall.time, fall.shape, times))
        }
        func left(_ fall: Fall) -> Float { Sweep.left(of: signal, phase(fall), times, against: whole) }

        var best: Fall = (tone.frequency * 2, 0.02, 1), least = Float.greatestFiniteMagnitude
        func consider(_ fall: Fall) -> Bool {
            let left = left(fall)
            guard left < least else { return false }
            (best, least) = (fall, left)
            return true
        }
        for higher in 0..<12 {
            for longer in 0..<9 {
                for shape in [1.0, 1.8] {
                    _ = consider((tone.frequency * pow(2, 0.3 + 0.25 * Double(higher)), 0.006 * pow(1.4, Double(longer)), shape))
                }
            }
        }
        let changes: [Fall] = [(1.08, 1, 0), (1 / 1.08, 1, 0), (1, 1.15, 0), (1, 1 / 1.15, 0),
                               (1.05, 1 / 1.1, 0), (1 / 1.05, 1.1, 0), (1, 1, 0.25), (1, 1, -0.25)]
        var size = 1.0
        for _ in 0..<14 {
            var better = false
            for change in changes {
                let next = (best.from * pow(change.from, size), best.time * pow(change.time, size),
                            min(max(best.shape + change.shape * size, 0.6), 4))
                if consider(next) { better = true }
            }
            if !better { size *= 0.5 }
        }
        (from, time) = (best.from, best.time)
        self.phase = phase(best)
        self.left = least
        refine(signal, times, against: whole)
    }

    /// Takes a fall of this phase instead if that explains more.
    mutating func consider(_ phase: [Float], _ signal: [Float], _ times: [Float], against whole: Float) {
        var other = self
        other.phase = phase
        other.left = Sweep.left(of: signal, phase, times, against: whole)
        other.refine(signal, times, against: whole)
        if other.left < left { self = other }
    }

    /// Follows the phase as it is, where it goes another way than any fall that was tried.
    private mutating func refine(_ signal: [Float], _ times: [Float], against whole: Float) {
        for reach in [30, 24, 20, 16, 16, 16] {
            let c = vDSP.multiply(signal, vForce.cos(phase)), s = vDSP.multiply(signal, vForce.sin(phase))
            let next = phase.indices.map { index -> Float in
                var along: Float = 0, across: Float = 0
                for other in max(index - reach, 0)...min(index + reach, phase.count - 1) {
                    let weight = 1 + cos(.pi * Float(other - index) / Float(reach + 1))
                    along += weight * c[other]
                    across -= weight * s[other]
                }
                return phase[index] + min(max(atan2(across, along), -1), 1)
            }
            let left = Sweep.left(of: signal, next, times, against: whole)
            guard left < self.left else { return }
            (phase, self.left) = (next, left)
        }
    }

    /// The angle still to be turned at each time by a pitch `above` its end that falls in about `time`.
    private static func turns(_ above: Double, _ time: Double, _ shape: Double, _ times: [Float]) -> [Float] {
        let step = 0.0005, first = -0.03
        let count = Int((Double(times.last!) + 0.25) / step) + 60
        // Added up from the end backwards.
        var sums = [Double](repeating: 0, count: count + 1)
        for index in (0..<count).reversed() {
            let t = max((Double(index) + 0.5) * step + first, 0)
            sums[index] = sums[index + 1] + above * exp(-pow(t / time, shape)) * step
        }
        return times.map { t in
            let place = min(max((Double(t) - first) / step, 0), Double(count - 1)), low = Int(place)
            return Float(2 * .pi * (sums[low] + (sums[low + 1] - sums[low]) * (place - Double(low))))
        }
    }

    /// Shapes of a sine of this phase whose level changes slowly, mostly in the phase that it ends in.
    static func shapes(_ phase: [Float], _ times: [Float]) -> [[Float]] {
        let c = vForce.cos(phase), s = vForce.sin(phase)
        return [c, vDSP.multiply(c, times), vDSP.multiply(c, vDSP.multiply(times, times)), vDSP.multiply(s, times)]
    }

    /// The energy, as a share of `whole`, that `signal` holds besides a sine of this phase.
    static func left(of signal: [Float], _ phase: [Float], _ times: [Float], against whole: Float) -> Float {
        vDSP.sumOfSquares(rest(of: signal, without: shapes(phase, times))) / whole
    }

    /// The fall as it sounds in `signal`, at times `all`, and the share of the energy it leaves there.
    func sound(_ signal: [Float], _ times: [Float], overtones: [Int], at all: [Float]) -> (sound: [Float], left: Float) {
        let first = times[0], last = times[times.count - 1]
        // Levels are straight lines between knots.
        func shapes(_ phase: [Float], _ times: [Float]) -> [[Float]] {
            func knots(_ count: Int) -> [[Float]] {
                (0..<count).map { knot in
                    times.map { max(1 - abs(min(max(($0 - first) / (last - first), 0), 1) * Float(count - 1) - Float(knot)), 0) }
                }
            }
            return ([1] + overtones).flatMap { multiple -> [[Float]] in
                let angle = vDSP.multiply(Float(multiple), phase)
                let c = vForce.cos(angle), s = vForce.sin(angle)
                return knots(multiple == 1 ? 4 : 2).map { vDSP.multiply($0, c) } + knots(2).map { vDSP.multiply($0, s) }
            }
        }
        let known = shapes(phase, times), sizes = sizes(of: known, in: signal)
        let left = vDSP.subtract(signal, sum(known, sizes, count: times.count))
        let finer = all.map { t -> Float in
            let place = min(max((t - first) / (times[1] - first), 0), Float(times.count - 1)), low = min(Int(place), times.count - 2)
            return phase[low] + (phase[low + 1] - phase[low]) * (place - Float(low))
        }
        return (sum(shapes(finer, all), sizes, count: all.count), vDSP.sumOfSquares(left) / max(vDSP.sumOfSquares(signal), 1e-12))
    }
}

/// A sine that dies away while its pitch falls evenly: each moment by the same share of what it has still to fall.
private struct Glide {
    /// The pitch it falls to and the one it starts from, the seconds it takes, and how fast it dies away.
    var end: Double, from: Double, time: Double, decay: Double
    /// The multiples of its pitch that it has besides.
    var overtones: [Int] = []
    /// The amplitudes of the cosine and sine of each.
    var sizes: [Double] = []
    /// The share of the end of the strike that it leaves unexplained.
    private(set) var left: Float = 1

    init(end: Double, from: Double, time: Double, decay: Double, overtones: [Int] = []) {
        (self.end, self.from, self.time, self.decay, self.overtones) = (end, from, time, decay, overtones)
    }

    /// The one that explains `signal` best, starting from `sweep`. The end of the strike begins at `tail`.
    init(near sweep: Sweep, _ signal: [Float], _ times: [Float], tail: Int) {
        self.init(end: sweep.tone.frequency, from: sweep.from, time: sweep.time, decay: 0)
        func left(_ one: Glide) -> Float { vDSP.sumOfSquares(rest(of: signal, without: one.waves(times))) }
        var best = self, least = Float.greatestFiniteMagnitude
        func consider(_ change: (inout Glide) -> Void, _ glide: Glide) -> Bool {
            var one = glide
            change(&one)
            let left = left(one)
            guard left < least else { return false }
            (best, least) = (one, left)
            return true
        }
        for lower in [0.0, 2, 4, 7] {
            for longer in [1, 1.5, 2.2] {
                for decay in [5.0, 9, 15] {
                    _ = consider({ $0.end -= lower; $0.time *= longer; $0.decay = decay }, self)
                }
            }
        }
        var size = 1.0
        for _ in 0..<30 {
            var better = false
            for by in [size, -size] {
                if consider({ $0.end += by }, best) { better = true }
                if consider({ $0.from *= 1 + 0.06 * by }, best) { better = true }
                if consider({ $0.time *= 1 + 0.12 * by }, best) { better = true }
                if consider({ $0.decay += 2 * by }, best) { better = true }
            }
            if !better { size *= 0.6 }
        }
        for _ in 0..<12 {
            best.fit(signal, times)
            let steps = WaveAnalysis.sizes(of: best.waves(times) + best.slopes(times), in: vDSP.subtract(signal, best.sound(times)))
            var next = best, now = Float.greatestFiniteMagnitude, share = 1.0
            for _ in 0..<6 where now >= least {
                next = best
                next.move(steps[2...], share: share)
                now = left(next)
                share /= 2
            }
            if now >= 0.9999 * least { break }
            (best, least) = (next, now)
        }
        best.fit(signal, times)
        self = best
        let over = vDSP.subtract(signal, sound(times))
        self.left = vDSP.sumOfSquares(over[tail...]) / max(vDSP.sumOfSquares(signal[tail...]), 1e-12)
    }

    /// Finds how loud it is in `signal`.
    mutating func fit(_ signal: [Float], _ times: [Float]) { sizes = WaveAnalysis.sizes(of: waves(times), in: signal) }

    /// The angle turned since the strike. `turned` counts it from where a cosine of the same phase began.
    func phase(_ times: [Float], turned: Bool = false) -> [Float] {
        let first = turned ? atan2(-sizes[1], sizes[0]) : 0
        return times.map { t in Float(first + angle(Double(t))) }
    }

    private func angle(_ t: Double) -> Double { 2 * .pi * (end * t - (from - end) * time * exp(-t / time)) }

    /// How far its pitch has still to fall, in Hz.
    func toFall(at time: Double) -> Double { abs(from - end) * exp(-time / self.time) }

    func waves(_ times: [Float]) -> [[Float]] {
        let phase = phase(times), level = vForce.exp(vDSP.multiply(Float(-decay), times))
        return ([1] + overtones).flatMap { multiple -> [[Float]] in
            let angle = vDSP.multiply(Float(multiple), phase)
            return [vDSP.multiply(level, vForce.cos(angle)), vDSP.multiply(level, vForce.sin(angle))]
        }
    }

    func sound(_ times: [Float]) -> [Float] { sum(waves(times), sizes, count: times.count) }

    /// How its sound changes with its end, its start and time as shares of themselves, and its decay.
    func slopes(_ times: [Float]) -> [[Float]] {
        let sound = sound(times)
        func slope(_ size: Double, _ change: (inout Glide) -> Void) -> [Float] {
            var one = self
            change(&one)
            return vDSP.multiply(Float(1 / size), vDSP.subtract(one.sound(times), sound))
        }
        return [slope(0.01) { $0.end += 0.01 }, slope(0.001) { $0.from *= 1.001 },
                slope(0.001) { $0.time *= 1.001 }, slope(0.01) { $0.decay += 0.01 }]
    }

    /// Moves it by steps of those four, but not far at once.
    mutating func move(_ steps: ArraySlice<Double>, share: Double) {
        let steps = Array(steps)
        end += share * clamp(steps[0], 2)
        from *= 1 + share * clamp(steps[1], 0.2)
        time *= 1 + share * clamp(steps[2], 0.2)
        decay = max(decay + share * clamp(steps[3], 4), 0)
    }

    /// The steady tone that it has become 0.22 s after the strike.
    var tone: DyingTone {
        let at = 0.22, frequency = end + (from - end) * exp(-at / time)
        let phase = angle(at) - 2 * .pi * frequency * at
        return DyingTone(frequency: frequency, decay: decay, cosine: Float(sizes[0] * cos(phase) + sizes[1] * sin(phase)),
                         sine: Float(sizes[1] * cos(phase) - sizes[0] * sin(phase)))
    }
}

/// A whole strike put down to one fall, its overtones, and steady notes beside it, all fitted together.
private struct StrikeFit {
    /// The number of the tone that the drum settles on, and of each note.
    let own: Int, numbers: [Int]
    private(set) var glide: Glide
    private(set) var notes: [DyingTone]
    /// The share of the strike's energy that is left.
    private(set) var left: Float = 1

    /// The best with any of the first three `choices` as the drum's own tone.
    static func best(of tones: [DyingTone], choices: [Int], notes: [Int], _ signal: [Float], _ times: [Float]) -> StrikeFit? {
        guard var best = choices.prefix(3).map({ own in
            StrikeFit(own: own, tones, notes: notes.filter { $0 != own }, signal, times)
        }).min(by: { $0.left < $1.left }) else { return nil }
        let first = choices[0], frequency = tones[first].frequency
        if best.left > 0.004,
           let second = choices.dropFirst().first(where: { abs(log2(tones[$0].frequency / frequency)) < 0.15 }) {
            // Two tones about a semitone apart are easily taken for two others: look for them afresh.
            let high = notes.filter { tones[$0].frequency > 1.5 * frequency }
            for middle in [-1, -0.5, 0, 0.5, 1] {
                for apart in [-1, 1, 1.4, -1.4] {
                    var tones = tones
                    tones[first] = DyingTone(frequency: frequency * pow(2, middle / 12), decay: 7)
                    tones[second] = DyingTone(frequency: frequency * pow(2, (middle + apart) / 12), decay: 7)
                    let next = StrikeFit(own: first, tones, notes: [second] + high, signal, times)
                    if next.left < best.left { best = next }
                }
            }
        }
        return best
    }

    private init(own: Int, _ tones: [DyingTone], notes: [Int], _ signal: [Float], _ times: [Float]) {
        self.own = own
        let base = tones[own], whole = max(vDSP.sumOfSquares(signal), 1e-12)
        // A distorted drum's overtones fall with it.
        let overtones = [3, 5, 7, 9, 11, 13, 15, 17, 19, 21, 23, 25, 27].filter { multiple in
            tones.contains { abs($0.frequency - Double(multiple) * base.frequency) < 2.5 }
        }
        numbers = Array(notes.filter { index in
            !overtones.contains { abs(tones[index].frequency - Double($0) * base.frequency) < 2.5 }
        }.prefix(7))
        self.notes = numbers.map { tones[$0] }
        glide = Glide(end: base.frequency, from: 3 * base.frequency, time: 0.02, decay: base.decay, overtones: overtones)

        func fit(_ glide: Glide, _ notes: [DyingTone]) -> (sizes: [Double], rest: [Float], left: Float) {
            let waves = glide.waves(times) + notes.flatMap { $0.waves(times) }, sizes = WaveAnalysis.sizes(of: waves, in: signal)
            let rest = vDSP.subtract(signal, sum(waves, sizes, count: signal.count))
            return (sizes, rest, vDSP.sumOfSquares(rest) / whole)
        }
        var now = fit(glide, self.notes)
        let start = glide
        for higher in [1.5, 2.2, 3.2, 4.5] {
            for time in [0.01, 0.018, 0.03, 0.05] {
                let one = Glide(end: start.end, from: higher * start.end, time: time, decay: start.decay, overtones: overtones)
                let next = fit(one, self.notes)
                if next.left < now.left { (glide, now) = (one, next) }
            }
        }

        let falls = 2 * (1 + overtones.count)
        func keepSizes() {
            glide.sizes = Array(now.sizes.prefix(falls))
            for index in self.notes.indices {
                self.notes[index].cosine = Float(now.sizes[falls + 2 * index])
                self.notes[index].sine = Float(now.sizes[falls + 2 * index + 1])
            }
        }
        keepSizes()
        for _ in 0..<25 {
            let shapes = glide.waves(times) + self.notes.flatMap { $0.waves(times) }
                + glide.slopes(times) + self.notes.flatMap { $0.slopes(times) }
            let steps = Array(WaveAnalysis.sizes(of: shapes, in: now.rest)[now.sizes.count...])
            let before = now.left
            var share = 1.0
            for _ in 0..<6 where now.left == before {
                var one = glide, others = self.notes
                one.move(steps[0..<4], share: share)
                for index in others.indices { others[index].move(steps[4 + 2 * index], steps[5 + 2 * index], share: share) }
                let next = fit(one, others)
                if next.left < now.left { (glide, self.notes, now) = (one, others, next) }
                share /= 2
            }
            keepSizes()
            if now.left >= 0.999 * before { break }
        }
        left = now.left
    }
}
