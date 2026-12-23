import CoreText
import Foundation
import Metal
import Testing
import WaveCore
@testable import WaveScene

@Suite struct TextTests {
    @Test(arguments: SceneFonts.bundled)
    func longTextFits(font: String) throws {
        let title = "The Long Slow Drift of Evening Water over Quiet Harbours, and the Far Grey Hills"
        #expect(title.count == 80)
        let drawn = try TextImage(title, font: font)

        #expect(drawn.outerEdgesAreEmpty)
        // It is shrunk only as far as it must be.
        let columns = drawn.inkedColumns
        #expect(columns.last! - columns.first! > drawn.width * 9 / 10, "\(columns.first!) to \(columns.last!)")
    }

    /// Accents, descenders and marks stacked above and below the letters.
    @Test(arguments: ["ÅÉÎÕÜ gjpqy", "ǺǻẪỆ", "ที่นี่ปู่", "हिन्दी की धुन", "རྒྱུད་བསྒྲིགས", "🌊 Sea 🌙"])
    func tallTextFits(text: String) throws {
        let drawn = try TextImage(text, font: "Jost-Light")

        #expect(drawn.outerEdgesAreEmpty)
        #expect(!drawn.inkedRows.isEmpty)
    }

    @Test(arguments: ["夜の海", "Ночь", "شب"])
    func otherScriptsDraw(text: String) throws {
        let drawn = try TextImage(text, font: "Jost-Light")

        #expect(drawn.coverage > 1000)
        #expect(drawn.outerEdgesAreEmpty)
    }

    @Test(arguments: ["", "   ", " \n\t "])
    func blankShowsNothing(text: String) throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        #expect(textTexture(text, font: "Jost-Light", device: device) == nil)

        // The scene still draws, just as it does with no name to make way for.
        let stage = try Stage()
        let state = FrameState(loudness: 1, titleProgress: 0.5, artistLevel: 0.5)
        var bare = state
        bare.titleProgress = -1
        bare.artistLevel = 0
        let blank = stage.show(state, waves: sineWaves, text: SceneSettings(title: text, artist: text))

        #expect(blank == stage.show(bare, waves: sineWaves))
        #expect(blank.brightness > 0.05)
    }

    @Test func missingFontFallsBack() throws {
        let missing = try TextImage("Slow Meridian", font: "NoSuchFont")
        let jost = try TextImage("Slow Meridian", font: "Jost-Light")

        #expect(missing == jost)
    }

    // MARK: - Fonts

    @Test func bundledFontsAreThemselves() throws {
        SceneFonts.register()
        SceneFonts.register()
        #expect(SceneFonts.bundled.first == SceneSettings().fontName)
        #expect(SceneFonts.bundled.map(SceneFonts.displayName) == ["Jost", "Michroma", "Cormorant Garamond", "Poiret One"])
        #expect(SceneFonts.displayName(of: "Helvetica-Bold") == "Helvetica-Bold")

        let drawn = try SceneFonts.bundled.map { try TextImage("Slow Meridian", font: $0) }
        for (index, image) in drawn.enumerated() {
            #expect(!drawn[(index + 1)...].contains(image), "\(SceneFonts.bundled[index]) is drawn as another font")
        }
        // Jost and Cormorant Garamond are variable fonts, and these are the weights wanted of them.
        #expect(drawn[0].coverage < (try TextImage("Slow Meridian", font: "Jost-Regular")).coverage)
        #expect(SceneFonts.font(named: "CormorantGaramond-Regular", size: 100).weight == 400)
        #expect(SceneFonts.font(named: "Jost-Light", size: 100).weight == 300)
    }

    @Test func installedFontsAreChosenByPostScriptName() throws {
        let installed = try TextImage("Slow Meridian", font: "Courier-Bold")

        #expect(installed != (try TextImage("Slow Meridian", font: "Jost-Light")))
        #expect(CTFontCopyPostScriptName(SceneFonts.font(named: "Courier-Bold", size: 100)) as String == "Courier-Bold")
    }

    // MARK: - Spacing

    @Test func lettersAreSpacedOutExceptInJoinedScripts() {
        #expect(letterSpacing(for: "Slow Meridian") == 0.12)
        #expect(letterSpacing(for: "夜の海") == 0.12)
        for text in ["شب", "نیمه‌شب", "ܫܠܡܐ", "हिन्दी", "Night شب"] {
            #expect(letterSpacing(for: text) == 0, "\(text)")
        }
    }

    @Test func joinedLettersStayJoined() throws {
        let drawn = try TextImage("سسسسسس", font: "Jost-Light")

        #expect(drawn.inkedColumns.count == drawn.inkedColumns.last! - drawn.inkedColumns.first! + 1)
    }

    // MARK: - Failures

    @Test func reportsNamesThatCannotBeDrawn() throws {
        let stage = try Stage()
        let settings = SceneSettings(title: "Slow Meridian", artist: "Artist Name")
        let other = SceneSettings(title: "Other", artist: "Someone Else")
        let state = FrameState(loudness: 1, titleProgress: 0.5, artistLevel: 1)
        let bare = stage.show(state, text: SceneSettings())
        let named = stage.show(state, text: settings)
        #expect(stage.renderer.failure == nil)

        stage.renderer.makeTextBuffer = { _ in nil }
        // Blank text needs no drawing, so nothing fails.
        stage.renderer.updateLook(settings: SceneSettings())
        #expect(stage.renderer.failure == nil)
        stage.renderer.updateLook(settings: other)
        #expect(stage.renderer.failure != nil)
        // They are left out, and the names before them do not stay.
        #expect(stage.picture() == bare)

        // The same names are tried again, not taken as drawn. The failure is kept until `prepare`.
        stage.renderer.makeTextBuffer = { $0.makeCommandBuffer() }
        stage.renderer.updateLook(settings: other)
        #expect(stage.picture() != bare)
        stage.renderer.updateLook(settings: settings)
        #expect(stage.picture() == named)
        #expect(stage.renderer.failure != nil)
        _ = stage.show(state)
        #expect(stage.renderer.failure == nil)
    }

    /// `prepare` forgets the failures before it, but not its own.
    @Test func prepareReportsNamesThatCannotBeDrawn() throws {
        let stage = try Stage()
        stage.renderer.makeTextBuffer = { _ in nil }
        stage.play(Score(duration: 10), settings: SceneSettings(title: "Slow Meridian"), to: 0)

        #expect(stage.renderer.failure != nil)
    }

    /// Going back starts the ink afresh, which must neither hide a name that is missing nor leave it out for good.
    @Test func movingBackTriesNamesAgain() throws {
        let settings = SceneSettings(title: "Slow Meridian", artist: "Artist Name")
        let stage = try Stage(), whole = try Stage()
        whole.play(Score(duration: 10), settings: settings, to: 60)
        stage.renderer.makeTextBuffer = { _ in nil }
        stage.play(Score(duration: 10), settings: settings, to: 120)
        stage.renderer.move(to: 90)
        #expect(stage.renderer.failure != nil)

        stage.renderer.makeTextBuffer = { $0.makeCommandBuffer() }
        stage.renderer.move(to: 60)
        #expect(stage.renderer.failure == nil)
        #expect(stage.picture() == whole.picture())
    }

    // MARK: - In the picture

    @Test func titleCrossesFromRightToLeft() throws {
        let stage = try Stage()
        let settings = SceneSettings(title: "Slow Meridian")
        func changes(at progress: Float) -> Area? {
            let state = FrameState(loudness: 1, titleProgress: progress)
            var bare = state
            bare.titleProgress = -1
            return stage.show(state, text: settings).area(changedFrom: stage.show(bare), rows: 0..<0.4)
        }

        // Its box is just off an edge at either end.
        #expect(changes(at: 0) == nil)
        #expect(changes(at: 1) == nil)
        let early = try #require(changes(at: 0.25)), middle = try #require(changes(at: 0.5))
        let late = try #require(changes(at: 0.75))
        #expect(abs(middle.centre.x - 0.5) < 0.02, "\(middle)")
        // It moves 1.62 widths of the picture in all, at a constant speed.
        #expect(early.centre.x > 0.75)
        #expect(late.centre.x < 0.25)
        // At full loudness it glides 0.245 above the horizon.
        #expect(abs(middle.centre.y - (1 - 0.845)) < 0.03, "\(middle)")
    }

    @Test(arguments: [(0, 0.215), (1, 0.245)] as [(Float, Double)])
    func titleRisesWithLoudnessAndNotWithTheWaves(loudness: Float, aboveHorizon: Double) throws {
        let stage = try Stage()
        func height(waves: [Wave], progress: Float) throws -> Double {
            let state = FrameState(loudness: loudness, titleProgress: progress)
            var bare = state
            bare.titleProgress = -1
            // Only the title differs.
            let area = stage.show(state, waves: waves, text: SceneSettings(title: "I"))
                .area(changedFrom: stage.show(bare, waves: waves), rows: 0..<0.4)
            return 1 - (try #require(area)).centre.y - 0.6
        }
        let heights = try [[], sineWaves].flatMap { waves in
            try [0.4, 0.5, 0.6].map { try height(waves: waves, progress: $0) }
        }

        #expect(heights.max()! - heights.min()! < 0.01, "\(heights)")
        #expect(heights.allSatisfy { abs($0 - aboveHorizon) < 0.01 }, "\(heights)")
    }

    @Test func titleReflectsInTheWater() throws {
        let stage = try Stage()
        let state = FrameState(loudness: 1, titleProgress: 0.5)
        var bare = state
        bare.titleProgress = -1
        let area = stage.show(state, text: SceneSettings(title: "Slow Meridian"))
            .area(changedFrom: stage.show(bare), rows: 0.4..<1)

        // The horizon is 0.4 of the way down, and the title as far above it as its reflection is below.
        #expect(abs(try #require(area).centre.y - (1 - 0.355)) < 0.04, "\(String(describing: area))")
    }

    @Test func artistRestsOnTheWaterAtTheCentre() throws {
        let stage = try Stage()
        // The waves' reflection dims behind a name, so compare with a full stop shown just as strongly.
        func show(_ artist: String, at level: Float) -> Picture {
            stage.show(FrameState(loudness: 1, artistLevel: level), text: SceneSettings(artist: artist))
        }
        let bare = show(".", at: 1)
        let faint = show("Artist Name", at: 0.25), faintBare = show(".", at: 0.25)
        let strong = show("Artist Name", at: 1)

        let area = try #require(strong.area(changedFrom: bare, rows: 0..<1))
        #expect(abs(area.centre.x - 0.5) < 0.01, "\(area)")
        #expect(abs(area.centre.y - 0.47) < 0.02, "\(area)")
        #expect(area.size.x > 0.15 && area.size.x < 0.4, "\(area)")
        #expect(strong.greatestRise(from: bare) > 2 * faint.greatestRise(from: faintBare))
    }

    @Test func wavesReflectionDimsBehindTheArtist() throws {
        let stage = try Stage()
        let state = FrameState(loudness: 1)
        var named = state
        named.artistLevel = 0.5
        let bare = stage.show(state, waves: sineWaves)
        // A full stop leaves nearly all the water around the centre clear of letters.
        let dimmed = stage.show(named, waves: sineWaves, text: SceneSettings(artist: "."))

        let beside = Area(x: 0.55..<0.65, y: 0.42..<0.52)
        #expect(dimmed.average(of: beside).sum() < 0.9 * bare.average(of: beside).sum())
        let away = Area(x: 0.85..<0.95, y: 0.42..<0.52)
        #expect(abs(dimmed.average(of: away).sum() - bare.average(of: away).sum()) < 0.001)
    }

    @Test func textIsTheSameShapeAtAnySize() throws {
        let stage = try Stage()
        stage.renderer.updateLook(settings: SceneSettings(title: "Slow Meridian", artist: "Artist Name"))
        _ = stage.show(FrameState(loudness: 1, titleProgress: 0.5, artistLevel: 1))
        let hd = stage.picture()
        let ultraHD = stage.picture(width: 3840, height: 2160)

        let difference = ultraHD.halved().difference(from: hd)
        #expect(difference < 0.005, "They differ by \(difference)")
    }

    // MARK: - Credits

    /// The same letters in every field, so that the heights of the lines are those of their lettering.
    private let credited = SceneSettings(title: "MERIDIAN", artist: "MERIDIAN", album: "MERIDIAN", link: "MERIDIAN")

    @Test func creditsShowOnBlack() throws {
        let stage = try Stage()
        let ending = FrameState(creditsLevel: 1, fade: 0)
        let shown = stage.show(ending, text: credited)

        let lines = shown.lines()
        try #require(lines.count == 4, "\(lines)")
        #expect(lines.allSatisfy { abs($0.centre.x - 0.5) < 0.01 }, "\(lines)")
        #expect(abs((lines[0].y.lowerBound + lines[3].y.upperBound) / 2 - 0.5) < 0.02, "\(lines)")
        #expect(lines.dropFirst().allSatisfy { lines[0].size.y > $0.size.y }, "\(lines)")
        #expect(stage.show(FrameState(fade: 0), text: credited).brightness == 0)

        // The address is drawn as `Credits` has it, to be read.
        var address = credited
        address.link = "https://www.MERIDIAN/?si=abc"
        #expect(stage.show(ending, text: address) == shown)
    }

    @Test func creditsCloseUp() throws {
        let stage = try Stage()
        let ending = FrameState(creditsLevel: 1, fade: 0)
        var three = credited
        three.album = ""

        let lines = stage.show(ending, text: three).lines()
        try #require(lines.count == 3, "\(lines)")
        let gaps = [1, 2].map { lines[$0].y.lowerBound - lines[$0 - 1].y.upperBound }
        #expect(abs(gaps[0] - gaps[1]) < 0.015, "\(gaps)")
        #expect(abs((lines[0].y.lowerBound + lines[2].y.upperBound) / 2 - 0.5) < 0.02, "\(lines)")

        let alone = stage.show(ending, text: SceneSettings(artist: "MERIDIAN")).lines()
        try #require(alone.count == 1, "\(alone)")
        #expect(abs(alone[0].centre.x - 0.5) < 0.01 && abs(alone[0].centre.y - 0.5) < 0.02, "\(alone)")
    }

    @Test func longCreditsFit() throws {
        let text = String(String(repeating: "Slow Meridian ", count: 9).prefix(120))
        let address = String(String(repeating: "soundcloud.com/slow-meridian/", count: 5).prefix(120))
        #expect(text.count == 120 && address.count == 120)
        let stage = try Stage()
        let settings = SceneSettings(title: text, artist: text, album: text, link: address)

        // Small letters are faint, so any light counts.
        let lines = stage.show(FrameState(creditsLevel: 1, fade: 0), text: settings).lines(above: 30)

        try #require(lines.count == 4, "\(lines)")
        for line in lines {
            #expect(line.x.lowerBound > 0.02 && line.x.upperBound < 0.98, "\(line)")
            #expect(line.y.lowerBound > 0.02 && line.y.upperBound < 0.98, "\(line)")
        }
    }

    /// A title too long for its box is given a wider one, rather than smaller letters.
    @Test func longTitlesKeepTheirLettersInTheCredits() throws {
        let long = "Harbour gulls over a quiet evening bay"
        #expect(long.count == 38)
        let stage = try Stage()
        let ending = FrameState(creditsLevel: 1, fade: 0)
        let short = stage.show(ending, text: SceneSettings(title: "Harbour bay", artist: "Harbour bay")).lines()

        let lines = stage.show(ending, text: SceneSettings(title: long, artist: "Harbour bay")).lines()

        try #require(lines.count == 2 && short.count == 2, "\(lines), \(short)")
        #expect(abs(lines[0].size.y - short[0].size.y) < 0.004, "\(lines), \(short)")
        #expect(lines[0].size.y > lines[1].size.y, "\(lines)")
        #expect(lines[0].x.lowerBound > 0.02 && lines[0].x.upperBound < 0.98, "\(lines)")
    }

    /// A wider box is only for length: letters shrunk for their height must not grow out of their room.
    @Test func tallTitlesStayInTheirRoom() throws {
        let stage = try Stage()
        // Marks stacked above and below, which have to be made a fifth of the size to fit.
        let tall = "Z" + String(repeating: "\u{30A}\u{302}\u{323}\u{32D}", count: 6)

        let lines = stage.show(FrameState(creditsLevel: 1, fade: 0), text: SceneSettings(title: tall)).lines()

        let first = try #require(lines.first), last = try #require(lines.last)
        #expect(last.y.upperBound - first.y.lowerBound < 0.11, "\(lines)")
    }

    @Test func theAddressIsAsBrightAsTheArtist() throws {
        let stage = try Stage()
        let shown = stage.show(FrameState(creditsLevel: 1, fade: 0), text: credited)
        let lines = shown.lines()
        try #require(lines.count == 4, "\(lines)")

        let brightest = lines.map { shown.brightest(of: $0) }

        #expect(abs(brightest[3] - brightest[1]) < 0.02, "\(brightest)")
        #expect(brightest[2] < brightest[1] - 0.08, "\(brightest)")
    }

    /// The title has a soft blue light around it, and the other lines have none.
    @Test func onlyTheTitleGlowsInTheCredits() throws {
        let stage = try Stage()
        let shown = stage.show(FrameState(creditsLevel: 1, fade: 0),
                               text: SceneSettings(title: "I", artist: "I", album: "I", link: "I"))
        let lines = shown.lines()
        try #require(lines.count == 4, "\(lines)")

        // Just clear of the letter, to its left.
        let beside = lines.map { line in
            shown.average(of: Area(x: line.x.lowerBound - 0.004..<line.x.lowerBound - 0.002, y: line.y))
        }

        #expect(beside[0].z > 0.02 && beside[0].z > 1.5 * beside[0].x, "\(beside)")
        #expect(beside.dropFirst().allSatisfy { $0 == SIMD3() }, "\(beside)")
    }

    /// The album and address can change too, while the picture fades, and the ink carries on.
    @Test func creditsTakeUpNewText() throws {
        var before = credited, after = credited
        (before.album, after.album) = ("One", "Two")
        // A second and a half after the song, with the ink and the credits each half there.
        let playing = try Stage(), fresh = try Stage()
        playing.play(busySong, settings: before, to: 810)
        fresh.play(busySong, settings: after, to: 810)
        let old = playing.picture()

        playing.renderer.updateLook(settings: after)

        #expect(playing.picture() != old)
        #expect(playing.picture() == fresh.picture())
    }

    /// Text, font and strength can change while the song plays, and the ink carries on.
    @Test(arguments: ["First", ""])
    func textChangesWithoutRestarting(firstTitle: String) throws {
        var song = busySong
        song.duration = 30
        let before = SceneSettings(title: firstTitle, artist: "One", artistStrength: 0.2)
        let after = SceneSettings(title: "Second", artist: "Two", fontName: "Michroma-Regular", artistStrength: 0.9)
        // Three seconds into the title's crossing, as the artist name is making way.
        let playing = try Stage(), fresh = try Stage()
        playing.play(song, settings: before, to: 360)
        fresh.play(song, settings: after, to: 360)
        let old = playing.picture()

        playing.renderer.updateLook(settings: after)

        #expect(playing.picture() != old)
        #expect(playing.picture() == fresh.picture())
    }
}

// MARK: - Helpers

/// What `textTexture` draws.
private struct TextImage: Equatable {
    let width, height: Int
    let bytes: [UInt8]

    init(_ text: String, font: String) throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let texture = try #require(textTexture(text, font: font, device: device))
        width = texture.width
        height = texture.height
        #expect(texture.mipmapLevelCount > 1)
        var bytes = [UInt8](repeating: 0, count: width * height)
        texture.getBytes(&bytes, bytesPerRow: width, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        self.bytes = bytes
    }

    var coverage: Int { bytes.reduce(0) { $0 + Int($1) } / 255 }

    var inkedColumns: [Int] {
        (0..<width).filter { column in (0..<height).contains { bytes[$0 * width + column] > 0 } }
    }

    var inkedRows: [Int] {
        (0..<height).filter { row in bytes[row * width..<(row + 1) * width].contains { $0 > 0 } }
    }

    /// Whether the outer 1% is empty on every side.
    var outerEdgesAreEmpty: Bool {
        let across = (width + 99) / 100, down = (height + 99) / 100
        let columns = inkedColumns, rows = inkedRows
        return columns.allSatisfy { $0 >= across && $0 < width - across }
            && rows.allSatisfy { $0 >= down && $0 < height - down }
    }
}

/// Part of a picture, in shares of its width, and of its height from the top.
private struct Area {
    var x, y: Range<Double>

    var centre: SIMD2<Double> { SIMD2(x.lowerBound + x.upperBound, y.lowerBound + y.upperBound) / 2 }
    var size: SIMD2<Double> { SIMD2(x.upperBound - x.lowerBound, y.upperBound - y.lowerBound) }
}

private extension Picture {
    /// What holds all the pixels in some rows that differ plainly from another picture's, or nil if none do.
    func area(changedFrom other: Picture, rows: Range<Double>) -> Area? {
        var left = width, right = -1, top = height, bottom = -1
        for row in Int(rows.lowerBound * Double(height))..<Int(rows.upperBound * Double(height)) {
            for column in 0..<width {
                let pixel = (row * width + column) * 4
                let change = (0..<3).reduce(0) { $0 + abs(Int(bytes[pixel + $1]) - Int(other.bytes[pixel + $1])) }
                guard change > 30 else { continue }
                left = min(left, column)
                right = max(right, column)
                top = min(top, row)
                bottom = max(bottom, row)
            }
        }
        guard right >= 0 else { return nil }
        return Area(x: Double(left) / Double(width)..<Double(right + 1) / Double(width),
                    y: Double(top) / Double(height)..<Double(bottom + 1) / Double(height))
    }

    /// The lines of lettering on a black picture, from the top down: each run of rows with anything brighter than
    /// a sum of red, green and blue, with all that is in it. The sum to start with leaves out the title's glow.
    func lines(above light: Int = 150) -> [Area] {
        var lines: [Area] = []
        var run: (left: Int, right: Int, top: Int)?
        // A row past the last, to end a run that reaches it.
        for row in 0...height {
            let lit = row == height ? [] : (0..<width).filter { column in
                let pixel = (row * width + column) * 4
                return (0..<3).reduce(0) { $0 + Int(bytes[pixel + $1]) } > light
            }
            if let first = lit.first, let last = lit.last {
                run = (min(run?.left ?? first, first), max(run?.right ?? last, last), run?.top ?? row)
            } else if let ended = run {
                lines.append(Area(x: Double(ended.left) / Double(width)..<Double(ended.right + 1) / Double(width),
                                  y: Double(ended.top) / Double(height)..<Double(row) / Double(height)))
                run = nil
            }
        }
        return lines
    }

    /// The brightest pixel in part of the picture: the average of its red, green and blue.
    func brightest(of area: Area) -> Float {
        var most = 0
        for row in Int(area.y.lowerBound * Double(height))..<Int(area.y.upperBound * Double(height)) {
            for column in Int(area.x.lowerBound * Double(width))..<Int(area.x.upperBound * Double(width)) {
                let pixel = (row * width + column) * 4
                most = max(most, (0..<3).reduce(0) { $0 + Int(bytes[pixel + $1]) })
            }
        }
        return Float(most) / (3 * 255)
    }

    func average(of area: Area) -> SIMD3<Float> {
        var sums = SIMD3<Int>(), count = 0
        for row in Int(area.y.lowerBound * Double(height))..<Int(area.y.upperBound * Double(height)) {
            for column in Int(area.x.lowerBound * Double(width))..<Int(area.x.upperBound * Double(width)) {
                let pixel = (row * width + column) * 4
                sums &+= SIMD3(Int(bytes[pixel + 2]), Int(bytes[pixel + 1]), Int(bytes[pixel]))
                count += 1
            }
        }
        return SIMD3<Float>(sums) / Float(count * 255)
    }
}

private extension CTFont {
    /// Its place on a variable font's scale of weights.
    var weight: Int? {
        let variation = CTFontCopyVariation(self) as? [Int: Int]
        // "wght"
        return variation?[0x7767_6874]
    }
}

private extension Stage {
    /// The picture of one state with the given names, and no ink.
    func show(_ state: FrameState, waves: [Wave] = [], text settings: SceneSettings) -> Picture {
        renderer.updateLook(settings: settings)
        return show(state, waves: waves)
    }

    func play(_ score: Score, settings: SceneSettings, to frame: Int) {
        renderer.prepare(SceneDirector(score: score, settings: settings), settings: settings, at: 0)
        renderer.advance(to: frame)
    }
}
