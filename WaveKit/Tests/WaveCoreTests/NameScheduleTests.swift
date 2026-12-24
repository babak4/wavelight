import Testing
import WaveCore

@Suite struct NameScheduleTests {
    struct Case: Sendable {
        let duration: Double
        var title = "Slow Meridian"
        let artist, song: [Double]
    }

    static let cases = [
        Case(duration: 600, artist: turns(29, every: 19, through: 28), song: turns(39, every: 29, through: 18)),
        Case(duration: 600, title: "", artist: turns(29, every: 19, through: 29),
             song: turns(39, every: 29, through: 19)),
        Case(duration: 60, artist: [29], song: []),
        Case(duration: 40, artist: [29], song: []),
        Case(duration: 36.5, artist: [29], song: []),
        Case(duration: 36.4, artist: [], song: []),
        Case(duration: 10, artist: [], song: []),
    ]

    @Test(arguments: cases)
    func turnsComeWhenTheyShould(_ expected: Case) {
        let names = names(director(expected.duration, title: expected.title))

        #expect(starts(names.map(\.artist)) == expected.artist)
        #expect(starts(names.map(\.song)) == expected.song)
    }

    @Test func eachTurnIsHeld() {
        let names = names(director(600))

        for (showings, starts) in [(names.map(\.artist), Self.artistTurns), (names.map(\.song), Self.songTurns)] {
            let levels = showings.map(\.level)
            for start in starts {
                let first = Int(start) * 60
                func level(after seconds: Double) -> Float { levels[first + Int(seconds * 60)] }

                #expect(level(after: 0) == 0)
                #expect(abs(level(after: 0.5) - 0.5) < 1e-5)
                #expect(levels[(first + 60)...(first + 6 * 60)].allSatisfy { $0 == 1 })
                #expect(abs(level(after: 6.75) - 0.5) < 1e-5)
                #expect(level(after: 7.5) == 0)
            }
            #expect(levels.allSatisfy { $0 >= 0 && $0 <= 1 })
            expectSmooth(levels, step: 0.03)
        }
    }

    @Test func lightSwellsAndSettles() {
        let names = names(director(600))

        for (showings, starts) in [(names.map(\.artist), Self.artistTurns), (names.map(\.song), Self.songTurns)] {
            let light = showings.map(\.light)

            #expect(showings.allSatisfy { $0.level > 0 || $0.light == 0 })
            #expect(light.allSatisfy { $0 >= 0 && $0 <= 1.25 })
            for start in starts {
                let first = Int(start) * 60
                #expect(light[(first + 150)...(first + 360)].allSatisfy { $0 >= 0.92 && $0 <= 1.08 })
                #expect(light[(first + 54)...(first + 72)].contains { $0 > 1.05 })
            }
            expectSmooth(light, step: 0.05)
        }
    }

    /// The flicker hides the light's one rise and one fall, so it is averaged out first: over 105 frames, or 1.75 s,
    /// in which the slower part of it comes round once.
    @Test func lightRisesOnceAndFallsOnce() {
        let names = names(director(600)), window = 105

        for (showings, starts) in [(names.map(\.artist), Self.artistTurns), (names.map(\.song), Self.songTurns)] {
            for start in starts {
                // With dark on both sides of the turn.
                let first = Int(start) * 60
                let light = showings[(first - window)..<(first + 450 + window)].map(\.light)
                let average = (0...(light.count - window)).map { light[$0..<($0 + window)].reduce(0, +) / Float(window) }
                let top = average.max()!
                let peak = average.firstIndex(of: top)!

                #expect(average.first == 0 && average.last == 0 && top > 1)
                // Going up to the peak it never drops back, nor going down from it climbs again.
                for side in [Array(average[...peak]), average[peak...].reversed()] {
                    var highest: Float = 0, drop: Float = 0
                    for value in side {
                        highest = max(highest, value)
                        drop = max(drop, highest - value)
                    }
                    #expect(drop < 0.005, "It turns back by \(drop) in the turn at \(start) s")
                }
            }
        }
    }

    @Test func placesVaryWithinTheirRanges() {
        let names = names(director(600, title: ""))

        let artist = places(names.map(\.artist)), song = places(names.map(\.song))

        #expect(artist.count == 30 && song.count == 20)
        #expect(artist.allSatisfy { $0.x >= 0.40 && $0.x <= 0.60 && $0.y >= 0.84 && $0.y <= 0.87 })
        #expect(song.allSatisfy { $0.x >= 0.40 && $0.x <= 0.60 && $0.y >= 0.24 && $0.y <= 0.34 })
        // Each turn has a place of its own.
        #expect(Set(artist).count == artist.count && Set(song).count == song.count)

        let again = self.names(director(600, title: ""))
        #expect(again.map(\.artist) == names.map(\.artist) && again.map(\.song) == names.map(\.song))

        let note = NoteEvent(time: 1, duration: 0.2, pitch: 60, strength: 0.8, clarity: 1)
        let other = self.names(SceneDirector(score: Score(duration: 600, notes: [note]), settings: SceneSettings()))
        #expect(Set(places(other.map(\.artist))).isDisjoint(with: artist))
        #expect(Set(places(other.map(\.song))).isDisjoint(with: song))
    }

    @Test func titleComingAndGoingMovesNothing() {
        var director = director(600)
        let titled = names(director)

        director.updateLook(settings: SceneSettings(title: " "))
        let untitled = names(director)

        #expect(starts(untitled.map(\.artist)) == Self.artistTurns + [580])
        #expect(starts(untitled.map(\.song)) == Self.songTurns + [590])
        // The turns there were before are just as they were.
        #expect(zip(titled, untitled).allSatisfy { $0.artist.level == 0 || $0.artist == $1.artist })
        #expect(zip(titled, untitled).allSatisfy { $0.song.level == 0 || $0.song == $1.song })

        director.updateLook(settings: SceneSettings(title: "Slow Meridian"))
        #expect(names(director).map(\.artist) == titled.map(\.artist))
        #expect(names(director).map(\.song) == titled.map(\.song))
    }

    /// The turns of a 10-minute song with a title, whose second crossing takes the last of each.
    private static let artistTurns = turns(29, every: 19, through: 28)
    private static let songTurns = turns(39, every: 29, through: 18)

    private static func turns(_ first: Double, every: Double, through last: Int) -> [Double] {
        (0...last).map { first + every * Double($0) }
    }

    private func director(_ duration: Double, title: String = "Slow Meridian") -> SceneDirector {
        SceneDirector(score: Score(duration: duration), settings: SceneSettings(title: title))
    }

    private func names(_ director: SceneDirector) -> [(artist: NameShowing, song: NameShowing)] {
        (0..<director.frameCount).map {
            let state = director.state(frame: $0)
            return (state.artistName, state.songName)
        }
    }

    /// The times at which turns start: each the last frame before the name begins to show.
    private func starts(_ showings: [NameShowing]) -> [Double] {
        showings.indices.dropFirst()
            .filter { showings[$0 - 1].level == 0 && showings[$0].level > 0 }
            .map { Double($0 - 1) / 60 }
    }

    /// The place of each turn, which is to stay the same all through it.
    private func places(_ showings: [NameShowing]) -> [SIMD2<Float>] {
        var places: [SIMD2<Float>] = []
        for (frame, showing) in showings.enumerated() where showing.level > 0 {
            if showings[frame - 1].level == 0 {
                places.append(showing.place)
            } else {
                #expect(showing.place == places.last, "moved at frame \(frame)")
            }
        }
        return places
    }

    private func expectSmooth(_ values: [Float], step: Float) {
        let largest = zip(values, values.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        #expect(largest < step)
    }
}
