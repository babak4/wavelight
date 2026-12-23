# Live waveform and note columns: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show the song's real waveform on the horizon, and spread the ink drops so that the song's own notes fill the full width.

**Architecture:** The analysis keeps a reduced mono copy of the song in the `Score`. `SceneDirector` cuts a steadied 40 ms window from it for each frame, plus three earlier ones as echoes, and the shader draws them. Separately, `SceneDirector` gives each note that is shown an equal column. Pad detection then has no use and goes.

**Tech stack:** Swift, Metal, Accelerate, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-23-live-waveform-and-note-columns-design.md`

## Global constraints

- Everything is deterministic from the frame number. Randomness only from `SeededRandom`. Live, export and scrubbing give the same pictures.
- `WaveCore` imports Foundation only. `WaveScene` never imports AVFoundation. `WaveAnalysis` never imports Metal.
- Structures shared with shaders are declared on both sides: change both.
- No compiler warnings. British English. Tests are silent and write only to temporary folders. Never weaken a threshold to pass: report it.
- Every subagent runs on Sonnet (`model: "sonnet"`), reviewers included. Never Fable.
- Test command: `swift test --package-path WaveKit` (add `--filter <name>` for one test). The whole suite passes before each commit.

## Review focus

1. A song with one note, or none: no crash; one note uses the whole width and the middle colour.
2. The first and last frames: samples outside the song are silence, never an index out of range.
3. A very quiet master: its waves are scaled to its own loud parts, but near-silence is not blown up.
4. A note whose drops are all lost to the 12-a-second limit: it leaves no empty column.
5. A song longer than one 30 s analysis block: no gap, repeat or jump in the waveform at the joins.

---

### Task 1: Note columns

**Files:**
- Create: `WaveKit/Sources/WaveCore/NoteColumns.swift`
- Modify: `WaveKit/Sources/WaveCore/SceneDirector.swift` (the "Drops" extension)
- Test: `WaveKit/Tests/WaveCoreTests/NoteColumnsTests.swift` (new), `SceneDirectorTests.swift`

**Interfaces:**
- Produces: `struct NoteColumns { init(pitches: [Double]); let count: Int; func column(of pitch: Double) -> Int }` (internal). `pitches` has one entry per drop shown.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func eachNoteHasItsColumn() {
    let columns = NoteColumns(pitches: [40, 52, 41, 90, 40, 52, 41, 90])
    #expect(columns.count == 4)
    #expect([40, 41, 52, 90].map(columns.column) == [0, 1, 2, 3])
}

@Test func rareNotesShareTheNearestColumn() {
    // 41 notes of 3 pitches: a quarter of the average is 3.4, so 90 is rare.
    let columns = NoteColumns(pitches: Array(repeating: 50, count: 20) + Array(repeating: 60, count: 20) + [90])
    #expect(columns.count == 2)
    #expect(columns.column(of: 90) == 1)
}

@Test func noNotesNoColumns() { #expect(NoteColumns(pitches: []).count == 0) }
```

In `SceneDirectorTests`, replace `pitchSetsPlaceAndColour` with these, using the file's `note` and `drops` helpers:

```swift
@Test func notesFillTheWidth() {
    // Unevenly spaced pitches, in a narrow range.
    let pitches: [Double] = [50, 51, 55, 62, 63]
    let notes = (0..<200).map { note(1 + Double($0) / 4, pitch: pitches[$0 % 5]) }
    let shown = drops(SceneDirector(score: Score(duration: 60, notes: notes), settings: SceneSettings()))
    #expect(shown.count == 200)
    for (index, drop) in shown.enumerated() {
        let column = Double(index % 5)
        #expect(drop.x > 0.03 + 0.94 * column / 5 && drop.x < 0.03 + 0.94 * (column + 1) / 5)
    }
    let low = shown[0].colour, high = shown[4].colour
    #expect(low.x > low.y && low.x > low.z)
    #expect(high.x < high.y && high.x < high.z)
}

@Test func aSingleNoteUsesTheWholeWidth() {
    let notes = (1...100).map { note(Double($0)) }
    let shown = drops(SceneDirector(score: Score(duration: 110, notes: notes), settings: SceneSettings()))
    #expect(shown.map(\.x).min()! < 0.25 && shown.map(\.x).max()! > 0.75)
    #expect(Set(shown.map(\.colour)).count == 1)
}

@Test func crowdedOutNotesLeaveNoGap() {
    // 40 is always the weakest in a second that is already full.
    let notes = (0..<20).flatMap { second in
        (0..<12).map { note(Double(second) + Double($0) / 13, pitch: $0 % 2 == 0 ? 60 : 70) }
            + [note(Double(second) + 0.95, pitch: 40, strength: 0.1)]
    }
    let shown = drops(SceneDirector(score: Score(duration: 21, notes: notes), settings: SceneSettings()))
    #expect(shown.map(\.x).min()! < 0.25)
}
```

- [ ] **Step 2: Run them.** `--filter "NoteColumns|SceneDirector"`. Expected: they fail to build, as `NoteColumns` is missing.
- [ ] **Step 3: Write `NoteColumns`.** A pitch is rare when it has fewer than a quarter of the average number of entries per distinct pitch. Kept pitches are numbered from low to high. A rare pitch, or an unknown one, takes the column of the nearest kept pitch, the lower if two are as near.
- [ ] **Step 4: Use it in `SceneDirector`.**
  - Split the choosing out of `add`: decide which notes are left after the clarity and 12-a-second limits first, then build `NoteColumns` from the pitches of those only, then make their drops. Hits use the same limit.
  - Draw both random numbers for every note, hidden or not, as now.
  - `x = 0.03 + 0.94 * (column + 0.5 + 0.7 * jitter) / count`, with `jitter` in -0.5..<0.5.
  - `colour(column / (count - 1))`, or `colour(0.5)` when there is one column.
  - Distance, radius and amount stay as they are, by actual pitch.
- [ ] **Step 5: Run the whole suite.** Expected: PASS. `hidesUnclearNotes` and `limitsCrowding` must pass unchanged.
- [ ] **Step 6: Commit.** `feat: give every note in the song its own column`

### Task 2: Keep the song's waveform in the score

**Files:**
- Create: `WaveKit/Sources/WaveCore/Waveform.swift`, `WaveKit/Sources/WaveAnalysis/WaveformReducer.swift`
- Modify: `WaveKit/Sources/WaveCore/Score.swift`, `WaveKit/Sources/WaveAnalysis/SongAnalyser.swift`
- Test: `WaveKit/Tests/WaveCoreTests/WaveformTests.swift` (new), `WaveKit/Tests/WaveAnalysisTests/SongAnalyserTests.swift`

**Interfaces:**
- Produces:

```swift
/// The song's sound, reduced to what the picture needs: mono, 6000 samples a second.
public struct Waveform: Codable, Equatable, Sendable {
    public static let rate = 6000
    /// Points in a window: 40 ms.
    public static let windowCount = 240
    public let samples: [Int16]
    public init(samples: [Int16] = [])
    /// The sound around a time, -1...1, lined up on a rising wave.
    public func window(at time: Double) -> [Float]
}
```

  `Score.waveform: Waveform`, last in its initialiser with a default of `Waveform()`. In WaveAnalysis, `func reducedWaveform(_ samples: [Float]) -> [Int16]`.

- [ ] **Step 1: Write the failing tests**

```swift
private func tone(_ hertz: Double, level: Double, seconds: Double = 2) -> Waveform {
    Waveform(samples: (0..<Int(seconds * 6000)).map {
        Int16(level * 32767 * sin(2 * .pi * hertz * Double($0) / 6000))
    })
}

@Test(arguments: [55.0, 110, 220]) func showsTheTone(hertz: Double) {
    let wave = tone(hertz, level: 0.5).window(at: 1)
    #expect(wave.count == 240)
    let rises = zip(wave, wave.dropFirst()).count { $0 < 0 && $1 >= 0 }
    #expect(abs(Double(rises) - hertz * 0.04) <= 1)
}

@Test func holdsSteadyBetweenFrames() {
    let wave = tone(110, level: 0.5)
    for frame in 30..<90 {
        let now = wave.window(at: Double(frame) / 60), next = wave.window(at: Double(frame + 1) / 60)
        #expect(zip(now, next).allSatisfy { abs($0 - $1) < 0.15 })
    }
}

@Test func scalesToTheSong() {
    let quiet = tone(110, level: 0.05).window(at: 1).max()!, loud = tone(110, level: 0.9).window(at: 1).max()!
    #expect(abs(quiet - loud) < 0.02 && loud > 0.7 && loud <= 1)
    // Far below -60 dB there is next to nothing to see.
    #expect(tone(110, level: 0.0001).window(at: 1).max()! < 0.15)
}

@Test func silentOutsideTheSong() {
    let wave = tone(110, level: 0.5)
    #expect(wave.window(at: -1) == [Float](repeating: 0, count: 240))
    #expect(wave.window(at: 10) == [Float](repeating: 0, count: 240))
    #expect(wave.window(at: 0).count == 240 && wave.window(at: 2).count == 240)
    #expect(Waveform().window(at: 0) == [Float](repeating: 0, count: 240))
}
```

In `SongAnalyserTests`, following its existing way of writing and analysing a `TestSong`:

- `keepsTheWaveform`: for `TestSong.sequence(seconds: 70)`, which spans several blocks, `score.waveform.samples.count` is within 1 of `70 * 6000`, and the samples equal `reducedWaveform(song.samples)` to within 1 step of `Int16` throughout.
- `reducingDropsHighSounds`: `reducedWaveform` of a full-level 1 kHz sine at 48 kHz peaks within 2% of full level, and of a 5 kHz sine under 1% of it, both ignoring the first and last 100 samples.

- [ ] **Step 2: Run them.** Expected: they fail to build.
- [ ] **Step 3: Write `Waveform`.**
  - Full level: take the peak magnitude of every 600 samples (0.1 s); full is the 95th percentile of those, never less than 33 (-60 dB). Work it out once, in `init`.
  - Decoding must work it out again too, so code only `samples`.
  - A value shown is `tanh(sample / full)`. Samples outside the song are 0.
  - Lining up: with `c = Int((time * 6000).rounded())`, try each centre from `c - 60` to `c + 60`. Take the one with the greatest (sum of the 30 samples from it on) minus (sum of the 30 before it), and among equals the nearest to `c`, then the earlier. The window is the 240 samples from 120 before that centre. Use whole-number running sums.
- [ ] **Step 4: Write `reducedWaveform` and join the blocks.**
  - Low-pass with a symmetrical windowed-sinc filter centred on each sample kept, cutting at 2.4 kHz and long enough for the test above, then keep every 8th sample from the first (`vDSP`). Beyond the ends of the block is silence. Clamp to `Int16`.
  - Add `waveform: [Int16]` to `Findings`, cut with `part(step: 8)` as the curves are, and join them in `score(of:duration:)`.
- [ ] **Step 5: Run the whole suite.** Expected: PASS.
- [ ] **Step 6: Commit.** `feat: keep the song's waveform in the score`

### Task 3: Draw the waveform on the horizon

**Files:**
- Modify: `WaveKit/Sources/WaveCore/SceneDirector.swift`, `WaveKit/Sources/WaveScene/SceneRenderer.swift`, `WaveKit/Sources/WaveScene/Shaders/Scene.metal`, `WaveKit/Sources/wave-preview/main.swift`
- Test: `SceneDirectorTests.swift`, `SceneRendererTests.swift`, `TextTests.swift`

**Interfaces:**
- Consumes: `Score.waveform`, `Waveform.window(at:)`, `Waveform.windowCount`.
- Produces: `FrameState.waves: [Float]`, default `[]`, which means calm. Otherwise 4 windows of 240 end to end, the current one first. `FrameState.padLevel` and `padRatios` are gone.

- [ ] **Step 1: Write the failing tests**
  - `SceneDirectorTests.wavesFollowTheSong`: with a 110 Hz `Waveform` in a 5 s score, `state(frame: 120).waves` has 960 values, and its four parts equal `score.waveform.window(at:)` for frames 120, 117, 114 and 111. For frame 0 the last three parts are all 0. On the last frame of the tail all are 0.
  - Add a waveform to the score in `sameEveryTime`. In `quietScoreIsCalm`, expect every wave value to be 0 in place of the pad checks. Move the loudness checks of `padFollowsTheChord` to a new `loudnessIsEased`, then delete it and `widePadChordsAreFoldedDown`.
  - `SceneRendererTests.wavesShowOnTheHorizon`: draw frames with `waves` empty and with a 5-cycle sine at height 1 (both with `loudness: 1`). In the sine picture, the brightest row between 0.6 and 0.8 up the picture is above 0.75 in the column where the sine peaks nearest the middle, and below 0.66 where it dips nearest the middle. In the calm picture it is within 0.01 of 0.70 in both.
  - In `SceneRendererTests` and `TextTests`, give states that had `padLevel: 1` a full-height sine instead. Give `busySong` a waveform instead of pads.
  - `TextTests`: the title test now expects the same height at progress 0.4, 0.5 and 0.6, with or without waves; 0.155 above the horizon at loudness 0 and 0.225 at loudness 1.
- [ ] **Step 2: Run them.** Expected: they fail to build, as `waves` is missing.
- [ ] **Step 3: Make the waves in `SceneDirector`.** Work them out in `state(frame:)`, not in advance, for frames n, n-3, n-6 and n-9. A frame before 0 is silent. `curves` returns only loudness.
- [ ] **Step 4: Send them to the shader.** `setFragmentBytes` at buffer index 2, always 960 floats (3840 bytes, under Metal's 4096 limit), zeros when `waves` is empty. Remove the pad fields from both `Scene` structures, and add `loudness` to both.
- [ ] **Step 5: Draw them in `Scene.metal`.** Rename the pad functions to `waveLines`, `waveReach` and so on.
  - Line height: `horizon + 0.10 + value * 0.09 * waveReach(p.x)`, with `value` from the 240 points spread over the full width by Catmull-Rom interpolation. `waveReach` is the present `padReach`.
  - Steep parts must be as thick as flat ones: divide the vertical distance by `sqrt(1 + s * s)`, where `s` is the line's slope over `aspect`.
  - Keep the present core, glow and colours. Strengths of the four lines: 1, 0.5, 0.3, 0.18. All times `0.35 + 0.65 * loudness`.
  - The reflection and its dimming behind the artist name stay.
  - Title centre: `horizon + 0.155 + 0.07 * loudness`.
- [ ] **Step 6: Change `wave-preview`.** In place of the pad line, draw `score.waveform.window(at: time)` as one line across the picture, centred 0.14 up, 0.1 high either way. Drop the "Pads" line it prints.
- [ ] **Step 7: Run the whole suite, then `make build`.** Expected: PASS, no warnings.
- [ ] **Step 8: Look at it.** With a throwaway test or script outside the repository, render `TestSong.fullMix()` through `Exporter` to the scratchpad, and look at stills from a loud passage, the silent gap (14-17 s) and the title crossing, and at 6 frames in a row. The line must be unbroken, the title clear of it, and the frames in a row must look like one moving wave. Report the stills' paths. Do not change the numbers above without reporting it.
- [ ] **Step 9: Commit.** `feat: show the song's waveform on the horizon`

### Task 4: Remove pad detection, and bring the documents up to date

**Files:**
- Delete: `WaveKit/Sources/WaveAnalysis/PadTracker.swift`
- Modify: `Score.swift`, `SongAnalyser.swift`, `WaveKit/Sources/WaveTestSupport/TestSong.swift`, and the tests for each; `README.md`, `CLAUDE.md`, `docs/measurements.md`, `docs/superpowers/specs/2026-12-22-wavelight-design.md`

**Interfaces:**
- Produces: `Score` without `pads` or `pad(at:)`. `PadFrame` moves to WaveTestSupport, with `TestSong.pads: [PadFrame]` and `TestSong.pad(at:)` (nearest entry) in place of `truth.pads`, so that the generated songs can still be checked.

- [ ] **Step 1: Remove it.** Delete the pad code, its tests, and anything in WaveAnalysis that nothing else then uses. Point `TestSongTests` at `song.pads`. Generated songs must sound exactly as before.
- [ ] **Step 2: Check.** `rg -n "padLevel|padRatios|trackPads|ratePads|padFrames|score\.pad" WaveKit App` finds nothing. The whole suite passes with no warnings.
- [ ] **Step 3: Update the documents.**
  - `README.md`: the waves on the horizon are the song's own waveform, the title sails above them, and each note has its own place across the water.
  - `CLAUDE.md`: link the new spec and say that it wins over the mockup where they disagree; drop "pad" from the analysis row; change the audio rule to "Never load a whole song's audio into memory. Read it in blocks or chunks. The one exception is `Score.waveform`, a 6 kHz mono copy of about 43 MB an hour."
  - The 2026-12-22 spec: one line under its status saying that the new spec changes sections 5, 7 and 10.
- [ ] **Step 4: Run the speed tests** (command in `CLAUDE.md`, without the 60-minute one) and put the new figures in `docs/measurements.md`, dated. The targets still hold: a 5-minute song analysed in under 15 s, 1080p export at least as fast as real time. Mark the 60-minute figures as measured before this change.
- [ ] **Step 5: Commit.** `refactor: remove pad detection`

## After the last task

The owner opens a real mix and judges the waves and the columns. No real mix has been tried yet, so the height of the waves, the echoes and the rare-note rule may need adjusting then.
