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

private func clamp(_ value: Double, _ most: Double) -> Double { min(max(value, -most), most) }

/// A sine that dies away.
private struct DyingTone {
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
    private func turned(_ times: [Float]) -> [Float] {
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
    private(set) var sound: [Float]
    /// Whether it has overtones.
    let distorted: Bool
    /// The seconds that its pitch takes to fall.
    let fall: Double

    /// Samples from each one looked at to the next. There is nothing in a typical strike above 700 Hz.
    private static let step = 24

    /// `typical` is the middle of `strikes`. `beyond` gives the same for a stretch after the end of it, if
    /// enough strikes go on that long.
    init(typical: [Float], strikes: [[Float]], beyond: (Range<Int>) -> [Float]?) {
        func seconds(_ samples: some Sequence<Int>) -> [Float] {
            samples.map { Float(Double($0 - beforeKick) / outputRate) }
        }
        let peak = vDSP.maximumMagnitude(typical)
        // With other sound going on before it, the start of the strike does not show.
        let first = typical.firstIndex { abs($0) > 0.1 * peak } ?? 0, began = first < 240 ? beforeKick : first
        // The first 3 ms may be a click.
        let looked = Array(stride(from: min(began + 144, typical.count / 2), to: typical.count - 72, by: Self.step))
        let times = seconds(looked)
        let fit = StrikeFit(looked.map { typical[$0] }, times)
        fall = fit.glide.time
        distorted = (0..<fit.glide.overtones.count).contains { fit.glide.level(ofPart: $0 + 1) > 0.02 * fit.glide.level(ofPart: 0) }

        // Notes: tones that are loud enough, last long enough, and are there at most strikes.
        let falling = fit.glide.sound(times), waves = fit.notes.flatMap { $0.waves(times) }
        var often = [Float](repeating: 0, count: fit.notes.count)
        for strike in strikes {
            let found = sizes(of: waves, in: vDSP.subtract(looked.map { strike[$0] }, falling))
            for (index, note) in fit.notes.enumerated() {
                let along = (Float(found[2 * index]) * note.cosine + Float(found[2 * index + 1]) * note.sine)
                    / max(note.cosine * note.cosine + note.sine * note.sine, 1e-12)
                if along > 0.5, along < 2 { often[index] += 1 / Float(strikes.count) }
            }
        }
        let notes = fit.notes.indices.filter {
            fit.notes[$0].decay < 16 && fit.notes[$0].level() > 0.02 * peak && often[$0] > 0.6
        }.map { fit.notes[$0] }

        // What is left over belongs to the drum if every strike has it and there is little of it, or no note
        // beside it. Otherwise it is rather notes, all but what is deeper than they go.
        let over = notes.reduce(vDSP.subtract(looked.map { typical[$0] }, falling)) { vDSP.subtract($0, $1.sound(times)) }
        let energy = max(vDSP.sumOfSquares(over), 1e-12)
        let steady = strikes.count { strike in
            let rest = notes.reduce(vDSP.subtract(looked.map { strike[$0] }, falling)) { vDSP.subtract($0, $1.sound(times)) }
            return abs(vDSP.dot(rest, over) / energy - 1) < 0.4
        }
        let everywhere = Double(steady) >= 0.8 * Double(strikes.count), whole = everywhere && fit.left < (notes.isEmpty ? 0.1 : 0.006)

        // The drum is all that a typical strike holds but the notes, and then goes on as it was.
        let all = seconds(0..<Int(outputRate)), early = Array(all.prefix(typical.count))
        // What dies away at once is the drum's as well.
        let ringing = fit.notes.filter { $0.decay >= 16 }.reduce(fit.glide.sound(all)) { sound, tone in
            vDSP.add(sound, tone.sound(all).enumerated().map { $0 < began ? 0 : $1 })
        }
        sound = ringing
        let noted = notes.reduce([Float](repeating: 0, count: early.count)) { vDSP.add($0, $1.sound(early)) }
        let deep = whole || !everywhere ? [Float](repeating: 0, count: typical.count)
            : bottom(of: vDSP.subtract(vDSP.subtract(typical, noted), Array(ringing.prefix(typical.count))), below: 90, reach: 960)
        for index in typical.indices {
            var heard = typical[index] - min(max(Float(index - began + 120) / 240, 0), 1) * noted[index]
            if !whole { heard += min(max(Float(index - began - 144) / 192, 0), 1) * (ringing[index] + deep[index] - heard) }
            sound[index] += min(Float(typical.count - index) / 480, 1) * (heard - sound[index])
            // What sounds before the strike is not the drum.
            sound[index] *= min(max(Float(index - began + 360) / 120, 0), 1)
        }

        // How long it goes on, from where the typical strike ends.
        let half = 960, from = typical.count - 480
        var levels: [Float] = [1]
        for middle in stride(from: from + half, through: sound.count - half, by: half) {
            let range = middle - half..<middle + half
            var level: Float = 0
            if levels.last! > 0, let heard = beyond(range) {
                level = min(vDSP.dot(heard, ringing[range]) / max(vDSP.sumOfSquares(ringing[range]), 1e-12), 1.25)
            }
            levels.append(level < 0.3 ? 0 : level)
        }
        for index in typical.count..<sound.count {
            let place = Float(index - from) / Float(half), low = min(Int(place), levels.count - 1)
            let high = min(low + 1, levels.count - 1)
            sound[index] *= levels[low] + (levels[high] - levels[low]) * (place - Float(low))
        }
    }
}

// MARK: - Falls

/// A sine that dies away while its pitch falls, and overtones that fall with it.
private struct Glide {
    /// The pitch it falls to, how far above that it starts, and the seconds the fall takes.
    var end: Double, above: Double, time: Double
    /// How the fall goes. At 0 each moment takes the same share of what is left, below 0 it comes to an
    /// end at once, above 0 it draws out.
    var shape = 0.0
    var decay: Double
    /// The multiples of its pitch that it has besides.
    var overtones: [Int] = []
    /// The amplitudes of the cosine and sine of each.
    var sizes: [Double] = []

    var from: Double { end + above }

    /// At each time, the share of the fall still to come, and what that share adds up to since the strike.
    static func course(_ times: [Float], time: Double, shape: Double) -> (left: [Float], area: [Float]) {
        var left: [Float] = [], area: [Float] = []
        for t in times {
            let t = Double(t)
            if abs(shape) < 1e-3 {
                left.append(Float(exp(-t / time)))
                area.append(Float(time * (1 - exp(-t / time))))
            } else {
                let base = max(1 + shape * t / time, shape < 0 ? 0 : 0.05)
                left.append(Float(pow(base, -1 / shape)))
                area.append(Float(time / (shape - 1) * (pow(base, 1 - 1 / shape) - 1)))
            }
        }
        return (left, area)
    }

    func waves(_ times: [Float]) -> [[Float]] {
        let course = Self.course(times, time: time, shape: shape), level = vForce.exp(vDSP.multiply(Float(-decay), times))
        let phase = vDSP.multiply(2 * .pi, vDSP.add(vDSP.multiply(Float(end), times), vDSP.multiply(Float(above), course.area)))
        return ([1] + overtones).flatMap { multiple -> [[Float]] in
            let angle = vDSP.multiply(Float(multiple), phase)
            // A typical strike has nothing above the ceiling.
            let level = multiple == 1 ? level : zip(level, course.left).map { level, left in
                level * min(max((Float(drumCeiling) + 100 - Float(multiple) * Float(end + above * Double(left))) / 200, 0), 1)
            }
            return [vDSP.multiply(level, vForce.cos(angle)), vDSP.multiply(level, vForce.sin(angle))]
        }
    }

    func sound(_ times: [Float]) -> [Float] { sum(waves(times), sizes, count: times.count) }

    /// How loud its own sine is, or an overtone's, at the strike.
    func level(ofPart index: Int) -> Double { hypot(sizes[2 * index], sizes[2 * index + 1]) }

    /// How its sound changes with its end, how far it falls and in what time as shares of themselves, its
    /// shape and its decay.
    func slopes(_ times: [Float]) -> [[Float]] {
        let sound = sound(times)
        func slope(_ size: Double, _ change: (inout Glide) -> Void) -> [Float] {
            var one = self
            change(&one)
            return vDSP.multiply(Float(1 / size), vDSP.subtract(one.sound(times), sound))
        }
        return [slope(0.01) { $0.end += 0.01 }, slope(0.001) { $0.above *= 1.001 },
                slope(0.001) { $0.time *= 1.001 }, slope(0.002) { $0.shape += 0.002 }, slope(0.01) { $0.decay += 0.01 }]
    }

    /// Moves it by steps of those five, but not far at once.
    mutating func move(_ steps: ArraySlice<Double>, share: Double) {
        let steps = Array(steps)
        end = max(end + share * clamp(steps[0], 2), 25)
        above *= 1 + share * clamp(steps[1], 0.2)
        time *= 1 + share * clamp(steps[2], 0.2)
        shape = min(max(shape + share * clamp(steps[3], 0.2), -1), 0.6)
        decay = min(max(decay + share * clamp(steps[4], 4), 0), 60)
    }
}

/// A whole strike put down to one fall, its overtones, and steady notes beside it, all fitted together.
private struct StrikeFit {
    private(set) var glide: Glide
    private(set) var notes: [DyingTone] = []
    /// The share of the strike's energy that is left.
    private(set) var left: Float = 1

    init(_ signal: [Float], _ times: [Float]) {
        let evens = stride(from: 0, to: times.count, by: 2), fewer = evens.map { times[$0] }, coarse = evens.map { signal[$0] }
        // The likeliest falls, each first by itself, and then beside the note that lasts longest: a loud bass note
        // hides the fall.
        func likeliest(beside notes: [DyingTone]) -> [StrikeFit] {
            Self.falls(notes.reduce(coarse) { vDSP.subtract($0, $1.sound(fewer)) }, fewer).map { glide -> StrikeFit in
                var fit = StrikeFit(glide: glide, notes: notes)
                fit.settle(coarse, fewer)
                return fit
            }.sorted { $0.left < $1.left }
        }
        let late = coarse.count * 6 / 10
        let lasting = Self.strongest(in: Array(coarse[late...]), Array(fewer[late...]))
        let tries = Array(likeliest(beside: []).prefix(7) + likeliest(beside: [lasting]).prefix(4))
        self = tries[0]
        var least = Float.infinity
        for var fit in tries {
            fit.glide.overtones = [2, 3, 5, 7, 9, 11, 13].filter { Double($0) * fit.glide.end < drumCeiling }
            fit.settle(signal, times)
            // Each overtone is quieter than the one before, or it is something else.
            let levels = fit.glide.overtones.indices.map { fit.glide.level(ofPart: $0 + 1) }
            if let loud = levels.indices.dropFirst(2).first(where: { levels[$0] > max(levels[$0 - 1], 0.01 * fit.glide.level(ofPart: 0)) }) {
                fit.glide.overtones.removeSubrange(loud...)
                fit.settle(signal, times)
            }
            // Then whatever steady note takes the most of what is left, one at a time.
            while fit.left > 0.002, fit.notes.count < 12 {
                var next = fit
                next.notes.append(Self.strongest(in: fit.notes.reduce(vDSP.subtract(signal, fit.glide.sound(times))) {
                    vDSP.subtract($0, $1.sound(times))
                }, times))
                next.settle(signal, times)
                guard next.left < 0.8 * fit.left else { break }
                fit = next
            }
            // Few notes are likelier than many, and what dies away at once is hardly a note.
            let worth = fit.notes.reduce(max(fit.left, 0.0005)) { $0 * ($1.decay < 16 ? 1.2 : 1.5) }
            if worth < least { (self, least) = (fit, worth) }
            if worth < 0.002 { break }
        }
    }

    private init(glide: Glide, notes: [DyingTone]) { (self.glide, self.notes) = (glide, notes) }

    /// For each speed and shape of the fall, the one that leaves the least.
    private static func falls(_ signal: [Float], _ times: [Float]) -> [Glide] {
        let levels = [4.0, 16].map { decay in (decay, vForce.exp(vDSP.multiply(Float(-decay), times))) }
        return [0.0, -0.6].flatMap { shape in
            [0.007, 0.01, 0.014, 0.018, 0.023, 0.03, 0.037, 0.045, 0.052, 0.06, 0.069, 0.08, 0.092].map { time -> Glide in
                let area = Glide.course(times, time: time, shape: shape).area
                var best = (glide: Glide(end: 50, above: 50, time: time, shape: shape, decay: 5), taken: -Float.infinity)
                for end in stride(from: 32.0, through: 78, by: 1.5) {
                    let steady = vDSP.multiply(Float(2 * .pi * end), times)
                    // How far it turns on the way decides whether two are alike.
                    for turns in stride(from: 0.25, through: min(500 * time, 26), by: 0.25) {
                        let phase = vDSP.add(steady, vDSP.multiply(Float(2 * .pi * turns / time), area))
                        let cosine = vForce.cos(phase), sine = vForce.sin(phase)
                        for (decay, level) in levels {
                            let c = vDSP.multiply(level, cosine), s = vDSP.multiply(level, sine)
                            let cc = vDSP.sumOfSquares(c), ss = vDSP.sumOfSquares(s), cs = vDSP.dot(c, s)
                            let a = vDSP.dot(signal, c), b = vDSP.dot(signal, s)
                            let taken = (a * a * ss - 2 * a * b * cs + b * b * cc) / max(cc * ss - cs * cs, 1e-12)
                            if taken > best.taken {
                                best = (Glide(end: end, above: turns / time, time: time, shape: shape, decay: decay), taken)
                            }
                        }
                    }
                }
                return best.glide
            }
        }
    }

    /// The steady note that takes the most of `signal`.
    private static func strongest(in signal: [Float], _ times: [Float]) -> DyingTone {
        var best = (tone: DyingTone(frequency: 100, decay: 6), left: Float.greatestFiniteMagnitude)
        for step in 0..<220 {
            for decay in [2.0, 8] {
                let tone = DyingTone(frequency: 35 * pow(2, Double(step) / 50), decay: decay), waves = tone.waves(times)
                let left = vDSP.sumOfSquares(vDSP.subtract(signal, sum(waves, sizes(of: waves, in: signal), count: signal.count)))
                if left < best.left { best = (tone, left) }
            }
        }
        let waves = best.tone.waves(times), found = sizes(of: waves, in: signal)
        (best.tone.cosine, best.tone.sine) = (Float(found[0]), Float(found[1]))
        return best.tone
    }

    /// Moves everything together to where the least is left.
    private mutating func settle(_ signal: [Float], _ times: [Float]) {
        let whole = max(vDSP.sumOfSquares(signal), 1e-12), falls = 2 * (1 + glide.overtones.count)
        func fitted(_ fit: StrikeFit) -> (fit: StrikeFit, rest: [Float]) {
            var fit = fit
            let waves = fit.glide.waves(times) + fit.notes.flatMap { $0.waves(times) }
            let found = sizes(of: waves, in: signal)
            fit.glide.sizes = Array(found[..<falls])
            for index in fit.notes.indices {
                fit.notes[index].cosine = Float(found[falls + 2 * index])
                fit.notes[index].sine = Float(found[falls + 2 * index + 1])
            }
            let rest = vDSP.subtract(signal, sum(waves, found, count: signal.count))
            fit.left = vDSP.sumOfSquares(rest) / whole
            return (fit, rest)
        }
        var now = fitted(self)
        for _ in 0..<25 {
            let shapes = now.fit.glide.waves(times) + now.fit.notes.flatMap { $0.waves(times) }
                + now.fit.glide.slopes(times) + now.fit.notes.flatMap { $0.slopes(times) }
            let steps = Array(sizes(of: shapes, in: now.rest)[(falls + 2 * now.fit.notes.count)...])
            let before = now.fit.left
            var share = 1.0
            for _ in 0..<6 where now.fit.left == before {
                var next = now.fit
                next.glide.move(steps[..<5], share: share)
                for index in next.notes.indices { next.notes[index].move(steps[5 + 2 * index], steps[6 + 2 * index], share: share) }
                let moved = fitted(next)
                if moved.fit.left < before { now = moved }
                share /= 2
            }
            if now.fit.left >= 0.999 * before { break }
        }
        self = now.fit
    }
}
