import Metal
import Testing
import WaveCore
@testable import WaveScene

/// The artist name in full, above the middle of the picture.
let artistInFull = NameShowing(level: 1, light: 1, place: SIMD2(0.5, 0.855))
/// The song name in full, below the middle of the picture.
let songInFull = NameShowing(level: 1, light: 1, place: SIMD2(0.5, 0.29))

@Suite struct NameTests {
    private let settings = SceneSettings(artist: "Artist Name", link: "https://soundcloud.com/your-name")
    private let shown = FrameState(artistName: artistInFull)

    private let sung = FrameState(songName: songInFull)

    /// The picture of a state, and the same with one of the names between turns.
    private func pictures(
        _ state: FrameState, waves: [Wave] = [], text: SceneSettings, on stage: Stage,
        without name: WritableKeyPath<FrameState, NameShowing> = \.artistName
    ) -> (named: Picture, bare: Picture) {
        var without = state
        (without[keyPath: name].level, without[keyPath: name].light) = (0, 0)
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
            let (letters, sky) = named.brightnessInAndAroundLetters(of: band) {
                named.isLetter($0, comparedWith: bare)
            }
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

    // MARK: - The song name

    @Test func songLiesInTheWater() throws {
        let (named, bare) = pictures(sung, text: SceneSettings(title: "Slow Meridian"), on: try Stage(),
                                     without: \.songName)

        let bands = named.paleLetters(comparedWith: bare)
        try #require(bands.count == 1, "\(bands)")
        // Areas count from the top, and the horizon is 0.4 of the way down.
        #expect(bands[0].y.lowerBound > 0.4, "\(bands)")
        #expect(abs(bands[0].centre.x - 0.5) < 0.01, "\(bands)")
        #expect(abs(1 - bands[0].centre.y - 0.29) < 0.02, "\(bands)")
        #expect(named.sky == bare.sky)
    }

    /// Nearer the viewer, the letters are wider.
    @Test func songLiesFlat() throws {
        let (named, bare) = pictures(sung, text: SceneSettings(title: "HHHHHHHH"), on: try Stage(),
                                     without: \.songName)
        let letters = try #require(named.paleLetters(comparedWith: bare).first)

        /// The lit width between two heights in the letters, 0 at their top to 1.
        func width(_ part: Range<Double>) throws -> Double {
            let rows = letters.y.lowerBound + part.lowerBound * letters.size.y
                ..< letters.y.lowerBound + part.upperBound * letters.size.y
            return try #require(named.area(changedFrom: bare, rows: rows, by: Picture.paleRise)).size.x
        }
        let top = try width(0.1..<0.2), bottom = try width(0.8..<0.9)
        #expect(bottom >= 1.04 * top, "\(bottom) at the bottom and \(top) at the top")
    }

    /// The second title is about as wide as can be with its letters still full size, so that its near side, down
    /// to the foot of the last one, spreads the most. It spreads more the further up the picture it is.
    @Test(arguments: [0.40, 0.60] as [Float], [
        (longTitle, 0.24), ("Slow Meridian Fog", 0.24), ("Slow Meridian Fog", 0.34),
    ] as [(String, Float)])
    func longTitlesStayInside(x: Float, title: (text: String, y: Float)) throws {
        var state = sung
        state.songName.place = SIMD2(x, title.y)

        let (named, bare) = pictures(state, text: SceneSettings(title: title.text), on: try Stage(),
                                     without: \.songName)

        // Any light counts here, however faint. On some other frames, and with other titles, the faint halo around the
        // letters reaches a little past 0.9, to 0.906 at most seen, while the letters themselves stay within it.
        let lit = try #require(named.area(changedFrom: bare, rows: 0..<1, by: 3))
        #expect(lit.x.lowerBound >= 0.1 && lit.x.upperBound <= 0.9, "\(lit)")
    }

    /// The swell bends small letters no further, for their size, than large ones.
    @Test func smallLettersBendLess() throws {
        let stage = try Stage()
        // All as high as each other, so that their tops lie level but for the swell, and their feet too.
        stage.renderer.updateLook(settings: SceneSettings(title: String(repeating: "H", count: 80)))
        var areas: [Area] = []
        for frame in stride(from: 600, through: 660, by: 5) {
            let named = stage.show(sung, frame: frame), bare = stage.show(FrameState(), frame: frame)
            // A few letters at a time.
            areas += try stride(from: 0.2, to: 0.8, by: 0.03).map { left in
                try #require(named.area(changedFrom: bare, rows: 0..<1, columns: left..<left + 0.03,
                                        by: Picture.paleRise))
            }
        }

        let height = areas.map(\.size.y).min()!
        for edge in [areas.map(\.y.lowerBound), areas.map(\.y.upperBound)] {
            #expect(edge.max()! - edge.min()! <= height / 4, "\(edge), and the letters are \(height) high")
        }
    }

    @Test func inkDoesNotHideTheSong() throws {
        let stage = try Stage()
        stage.renderer.updateLook(settings: SceneSettings(title: "Slow Meridian"))
        // A loud, long note's, in each of the colours of ink, all along the letters.
        let colours: [SIMD3<Float>] = [
            SIMD3(1, 0.36, 0.04), SIMD3(1, 0.10, 0.36), SIMD3(0.72, 0.16, 1), SIMD3(0.16, 0.5, 1),
            SIMD3(0.06, 0.95, 0.85),
        ]
        let drops = colours.enumerated().map { index, colour in
            Drop(x: 0.3 + 0.1 * Double(index), distance: 0.29 / 0.6, radius: 0.0552, amount: 3, colour: colour,
                 isInk: true)
        }
        func show(_ song: NameShowing, drops: [Drop]) -> Picture {
            stage.renderer.prepare(linger: 1, at: 30) { FrameState(drops: $0 == 0 ? drops : [], songName: song) }
            return stage.picture()
        }
        let calm = show(songInFull, drops: []), bare = show(NameShowing(), drops: [])
        let inked = show(songInFull, drops: drops)
        let band = try #require(calm.paleLetters(comparedWith: bare).first)

        // The ink does lie over them.
        #expect(inked.average(of: band).sum() > 1.5 * calm.average(of: band).sum())
        let (letters, ink) = inked.brightnessInAndAroundLetters(of: band) { calm.isPale($0, comparedWith: bare) }
        #expect(letters - ink >= 0.08, "The letters are \(letters) and the ink \(ink)")
    }

    @Test func blankSongShowsNothing() throws {
        let text = SceneSettings(title: " ", artist: "Artist Name")
        let (named, bare) = pictures(FrameState(artistName: artistInFull, songName: songInFull), text: text,
                                     on: try Stage(), without: \.songName)

        #expect(named == bare)
    }

    // MARK: - Both

    /// At 31 s the artist name shows, and at 41 s the song name. Ink is slightly different after starting part of
    /// the way through, so with notes only the sky is sure to be the same after playing through. Without them the whole
    /// picture is, the song name in the water too.
    @Test(arguments: [31, 41], [true, false])
    func namesAreTheSameAfterAScrub(second: Int, inked: Bool) throws {
        var song = busySong
        song.duration = 120
        song.notes = busySong.notes.map { note in
            var later = note
            later.time += 30
            return later
        }
        if !inked { song.notes = [] }
        let text = SceneSettings(title: "Slow Meridian", artist: "Artist Name", link: "soundcloud.com/your-name")
        let director = SceneDirector(score: song, settings: text), frame = second * framesPerSecond
        let state = director.state(frame: frame)
        #expect((second == 31 ? state.artistName : state.songName).level == 1)
        let returned = try Stage(), prepared = try Stage(), played = try Stage()

        returned.renderer.prepare(director, settings: text, at: frame)
        returned.renderer.advance(to: 50 * framesPerSecond)
        returned.renderer.move(to: frame)
        prepared.renderer.prepare(director, settings: text, at: frame)
        played.renderer.prepare(director, settings: text, at: 25 * framesPerSecond)
        played.renderer.advance(to: frame)

        let picture = prepared.picture()
        #expect(returned.picture() == picture)
        if inked {
            #expect(played.picture().sky == picture.sky)
        } else {
            #expect(played.picture() == picture)
        }
    }
}

// MARK: - Helpers

/// 80 letters.
private let longTitle = String(String(repeating: "Slow Meridian ", count: 6).prefix(80))

private extension Picture {
    /// How much brighter, of a sum of red, green and blue, a pixel of the song name is than the water. The soft light
    /// around the letters is fainter.
    static let paleRise = 50

    /// The bytes of all that is above the horizon.
    var sky: ArraySlice<UInt8> { bytes[..<(width * (height * 4 / 10) * 4)] }

    /// Whether a pixel is plainly brighter than in another picture of its size.
    func isPale(_ pixel: Int, comparedWith bare: Picture) -> Bool { light(pixel) > bare.light(pixel) + Self.paleRise }

    /// The lines of pale lettering, from the top down.
    func paleLetters(comparedWith bare: Picture) -> [Area] { lines { isPale($0, comparedWith: bare) } }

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
    func brightnessInAndAroundLetters(
        of band: Area, isLetter: (_ pixel: Int) -> Bool
    ) -> (letters: Float, around: Float) {
        var inside = (sum: 0, count: 0), outside = (sum: 0, count: 0)
        for row in Int(band.y.lowerBound * Double(height))..<Int(band.y.upperBound * Double(height)) {
            let columns = Int(band.x.lowerBound * Double(width)) - 6..<Int(band.x.upperBound * Double(width)) + 6
            let isInked = columns.map { isLetter(row * width + $0) }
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
