import Metal
import Testing
import WaveCore
@testable import WaveScene

/// The artist name in full, above the middle of the picture.
let artistInFull = NameShowing(level: 1, light: 1, place: SIMD2(0.5, 0.855))

@Suite struct NameTests {
    private let settings = SceneSettings(artist: "Artist Name", link: "https://soundcloud.com/your-name")
    private let shown = FrameState(artistName: artistInFull)

    /// The picture of a state, and the same with the artist name between turns.
    private func pictures(
        _ state: FrameState, waves: [Wave] = [], text: SceneSettings, on stage: Stage
    ) -> (named: Picture, bare: Picture) {
        var without = state
        (without.artistName.level, without.artistName.light) = (0, 0)
        return (stage.show(state, waves: waves, text: text), stage.show(without, waves: waves, text: text))
    }

    // MARK: - Lettering

    @Test func artistIsASilhouette() throws {
        let (named, bare) = pictures(shown, text: settings, on: try Stage())

        let bands = named.letters(comparedWith: bare)
        try #require(bands.count == 2, "\(bands)")
        #expect(bands.allSatisfy { abs($0.centre.x - 0.5) < 0.01 }, "\(bands)")
        // Areas count from the top.
        #expect(abs(1 - bands[0].centre.y - 0.883) < 0.015, "\(bands)")
        #expect(abs(1 - bands[1].centre.y - 0.795) < 0.015, "\(bands)")
        for band in bands {
            let (letters, sky) = named.brightnessInAndAroundLetters(of: band, comparedWith: bare)
            #expect(sky - letters >= 0.15, "The letters are \(letters) and the sky \(sky)")
        }
    }

    @Test(arguments: [("Artist Name", ""), ("", "soundcloud.com/your-name")])
    func oneOfTheTwoAlone(artist: String, link: String) throws {
        let (named, bare) = pictures(shown, text: SceneSettings(artist: artist, link: link), on: try Stage())

        let bands = named.letters(comparedWith: bare)
        try #require(bands.count == 1, "\(bands)")
        #expect(abs(1 - bands[0].centre.y - 0.855) < 0.015, "\(bands)")
    }

    @Test func neitherShowsNothing() throws {
        let (named, bare) = pictures(shown, text: SceneSettings(title: "Slow Meridian"), on: try Stage())

        #expect(named == bare)
    }

    @Test(arguments: [0.40, 0.60] as [Float])
    func longNamesStayInside(x: Float) throws {
        let artist = String(String(repeating: "Slow Meridian ", count: 6).prefix(80))
        let link = String(String(repeating: "soundcloud.com/slow-meridian/", count: 3).prefix(80))
        #expect(artist.count == 80 && link.count == 80)
        var state = shown
        state.artistName.place.x = x

        let (named, bare) = pictures(state, text: SceneSettings(artist: artist, link: link), on: try Stage())

        let bands = named.letters(comparedWith: bare)
        try #require(bands.count == 2, "\(bands)")
        for band in bands {
            #expect(band.x.lowerBound >= 0.1 && band.x.upperBound <= 0.9 && band.size.x <= 0.7, "\(band)")
        }
    }

    @Test(arguments: ["夜の海", "شب", "🌊 Sea 🌙"])
    func everyScriptIsLit(artist: String) throws {
        let (named, bare) = pictures(shown, text: SceneSettings(artist: artist), on: try Stage())

        #expect(!named.letters(comparedWith: bare).isEmpty)
        #expect(named.greatestRise(from: bare) > 0.15)
    }

    // MARK: - Light

    @Test func lightStaysNearTheName() throws {
        let (named, bare) = pictures(shown, text: settings, on: try Stage())

        let columns = named.lightInColumns(addedTo: bare, between: 0..<1)
        let far = columns.enumerated().filter { abs((Double($0.offset) + 0.5) / Double(columns.count) - 0.5) > 0.45 }
        let most = Double(far.map(\.element).max()!) / Double(3 * 255 * named.height)
        #expect(most < 0.05, "A column far from it is brighter by \(most)")
        // The approved mockup's own light brightens the whole picture by 0.068.
        #expect(named.brightness - bare.brightness < 0.075)
        // There is light to stay there.
        #expect(named.greatestRise(from: bare) > 0.15)
    }

    @Test func theWaterReflectsIt() throws {
        let stage = try Stage()
        func reflectedLight(title: String, songLevel: Float) -> Float {
            var state = shown, text = settings
            state.songName.level = songLevel
            text.title = title
            let (named, bare) = pictures(state, text: text, on: stage)
            // Between heights of 0.25 and 0.45.
            return (named.average(rows: 0.55..<0.75) - bare.average(rows: 0.55..<0.75)).sum() / 3
        }
        let whole = reflectedLight(title: "Slow Meridian", songLevel: 0)

        #expect(whole > 0.01, "It is brighter by \(whole)")
        let beneath = reflectedLight(title: "Slow Meridian", songLevel: 1)
        #expect(beneath > 0 && beneath <= 0.15 * whole, "\(beneath) of \(whole)")
        // With no title there is nothing to make way for.
        #expect(reflectedLight(title: "", songLevel: 1) == whole)
    }

    @Test func wavesDimBehindTheAddress() throws {
        let stage = try Stage()
        let waving = pictures(shown, waves: sineWaves, text: settings, on: stage)
        let calm = pictures(shown, text: settings, on: stage)
        let address = try #require(calm.named.letters(comparedWith: calm.bare).last)
        func light(in area: Area, of pictures: (waving: Picture, calm: Picture)) -> Float {
            (pictures.waving.average(of: area) - pictures.calm.average(of: area)).sum()
        }
        /// How much of the waves' light is left when the name shows.
        func left(in area: Area) -> Float {
            light(in: area, of: (waving.named, calm.named)) / light(in: area, of: (waving.bare, calm.bare))
        }

        let across = left(in: address)
        #expect(across > 0 && across <= 0.4, "\(across) is left")
        // The same heights, and those of the waves' ends.
        let beside = left(in: Area(x: 0.045..<0.055, y: address.y.lowerBound..<0.4))
        #expect(beside >= 0.95, "\(beside) is left")
    }

    @Test func editingTheNameChangesItsLight() throws {
        let stage = try Stage()
        let old = stage.show(shown, text: settings)
        let other = SceneSettings(artist: "Someone Else", link: settings.link)

        stage.renderer.updateLook(settings: other)
        #expect(stage.picture() != old)
        #expect(stage.picture() == (try Stage()).show(shown, text: other))

        stage.renderer.updateLook(settings: SceneSettings(artist: " "))
        #expect(stage.picture() == (try Stage()).show(FrameState(), text: SceneSettings()))
    }
}

// MARK: - Helpers

private extension Picture {
    func light(_ pixel: Int) -> Int { (0..<3).reduce(0) { $0 + Int(bytes[pixel * 4 + $1]) } }

    /// Whether a pixel is plainly darker than in another picture of its size.
    func isLetter(_ pixel: Int, comparedWith bare: Picture) -> Bool { light(pixel) < bare.light(pixel) - 6 }

    /// The lines of dark lettering in the sky, from the top down.
    func letters(comparedWith bare: Picture) -> [Area] {
        let sky = width * height * 4 / 10
        // Small, thin letters may have a row or two too faint to count, which does not end the line.
        return lines { $0 < sky && isLetter($0, comparedWith: bare) }.reduce(into: []) { bands, next in
            if let last = bands.last, next.y.lowerBound - last.y.upperBound < 0.004 {
                bands[bands.count - 1] = Area(
                    x: min(last.x.lowerBound, next.x.lowerBound)..<max(last.x.upperBound, next.x.upperBound),
                    y: last.y.lowerBound..<next.y.upperBound
                )
            } else {
                bands.append(next)
            }
        }
    }

    /// The average brightness of a line of letters, and of what is a few pixels to the left and right of them.
    func brightnessInAndAroundLetters(of band: Area, comparedWith bare: Picture) -> (letters: Float, sky: Float) {
        var inside = (sum: 0, count: 0), outside = (sum: 0, count: 0)
        for row in Int(band.y.lowerBound * Double(height))..<Int(band.y.upperBound * Double(height)) {
            let columns = Int(band.x.lowerBound * Double(width)) - 6..<Int(band.x.upperBound * Double(width)) + 6
            let isInked = columns.map { isLetter(row * width + $0, comparedWith: bare) }
            for (index, column) in columns.enumerated() {
                let pixel = row * width + column
                if isInked[index] {
                    inside = (inside.sum + light(pixel), inside.count + 1)
                } else if isInked[max(index - 6, 0)...min(index + 6, isInked.count - 1)].contains(true) {
                    outside = (outside.sum + light(pixel), outside.count + 1)
                }
            }
        }
        return (Float(inside.sum) / Float(inside.count * 3 * 255), Float(outside.sum) / Float(outside.count * 3 * 255))
    }
}
