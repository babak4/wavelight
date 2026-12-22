# Wavelight: build plan

## In short

Nothing has been built yet. Comment on anything here, then tell me to start.

1. **Stage 1, listening (Tasks 1-7).** Wavelight learns to find notes, bass drums, other hits and pads in a finished mix.
2. **Your first check (Task 8).** You get a plain video of your own track with simple circles and flashes in time. **Work stops here until you say it matches the music.**
3. **Stage 2, the picture (Tasks 9-12).** The night sea, ink, lightning, title and artist name, matched to the approved mockup.
4. **Stage 3, the app (Tasks 13-15).** Video export, live playback, and the window with its settings.
5. **Your second check (Task 16).** You watch one of your songs live and exported, and decide whether you'd publish it.

**What I need from you:** the path to one finished mix with a sequencer, pads and a bass drum. Tasks 1-7 can start without it. Task 8 can't finish without it.

**What starting will do:** give `wavelight/` its own git repository, as your sampler has, and commit after each task. Nothing is pushed anywhere.

**How it gets built:** I recommend a fresh Sonnet helper for each task, with a separate Sonnet reviewer checking it before the next one starts. The tasks build on each other, so an early mistake in the listening part would spread. The alternative is one session doing every task with a single review at the end, which is cheaper but catches problems later.

---

# Wavelight Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Pass `model: "sonnet"` to every subagent. Never use Fable.

**Goal:** A native Mac app that turns a finished song into the "Night sea" picture, live and as an HD video.

**Architecture:** Analysis turns a song file into a `Score`. A pure `SceneDirector` turns score, settings and frame number into drawing instructions. A Metal `SceneRenderer` draws them. Live playback and export both drive that same director and renderer.

**Tech stack:** Swift 6, SwiftUI with AppKit, Metal, AVFoundation, Accelerate, CoreText, Swift Testing, XcodeGen. No third-party code dependencies.

**Spec:** `docs/superpowers/specs/2026-12-22-wavelight-design.md`. Visual reference: `docs/superpowers/specs/reference/night-sea-mockup.html` ("the mockup"). Read both.

## Global constraints

- macOS 15.0 or later, arm64 only. `swift-tools-version: 6.0`, no compiler warnings.
- No network access, no accounts. Tests and tools write only to temporary folders.
- Song time is in seconds (`Double`). Frame *n* is song time *n*/60. The simulation steps at exactly 1/60 s.
- All randomness comes from `SeededRandom`. Never use system random or wall-clock time in WaveCore or WaveScene.
- WaveCore imports Foundation only. WaveScene never imports AVFoundation. WaveAnalysis never imports Metal.
- Shaders are bundled as text and compiled at launch with `makeLibrary(source:)`, so `swift test` can run them.
- Where the spec and the mockup disagree about appearance, the mockup wins.
- British English in all text the user sees.

## Review focus

Each of these is pinned by a test in the task named.

- A piece with no bass drum, or no pads: a calm scene, no false lightning, title still travels (Tasks 5, 9).
- Silence, fades and quiet hiss inside a song: no drops made from noise (Task 6).
- Mono, 44.1 kHz, 96 kHz and 24-bit files: right pitch and right timing (Task 2).
- Empty, very long, or non-Latin titles and names: nothing clipped, missing or crashed (Task 12).
- Headphones unplugged while playing, or the app quit during export: playback carries on in sync, and quitting asks first (Tasks 14, 15).

## Files

- `project.yml`, `Makefile`, `.gitignore`, `README.md`, `CLAUDE.md`
- `WaveKit/Package.swift` with these targets under `WaveKit/Sources/`:
  - `WaveCore`: `Score.swift`, `SceneSettings.swift`, `SeededRandom.swift`, `SceneDirector.swift`, `LightningLimiter.swift`, `TitleSchedule.swift`
  - `WaveAnalysis`: `SongFile.swift`, `Spectrogram.swift`, `HitDetector.swift`, `NoteDetector.swift`, `PadTracker.swift`, `SongAnalyser.swift`
  - `WaveScene`: `FluidSimulation.swift`, `SceneRenderer.swift`, `TextTexture.swift`, `Shaders/*.metal`, `Fonts/*`
  - `WavePlayers`: `VideoWriter.swift`, `Exporter.swift`, `LivePlayer.swift`
  - `WaveTestSupport`: `TestSong.swift`
  - `wave-preview`: command-line tool for the first check
- `WaveKit/Tests/`: one test target per library
- `App/`: `WavelightApp.swift`, `AppModel.swift`, `MainView.swift`, `SceneView.swift`, `ControlsBar.swift`, `SettingsPanel.swift`, `ExportSheet.swift`

## How every task runs

- [ ] Write the listed tests. Run `swift test --package-path WaveKit --filter <TestSuite>` and see them fail.
- [ ] Implement the listed interfaces until those tests pass.
- [ ] Run `swift test --package-path WaveKit` and see every test pass with no warnings.
- [ ] Commit with the message given.

---

## Stage 1: listening

### Task 1: Project and score

**Files:** `.gitignore` (including `.superpowers/`, `build/`, `.build/`, `*.xcodeproj`), `Package.swift`, `Score.swift`, `SceneSettings.swift`, `SeededRandom.swift`, `ScoreTests.swift`. Run `git init` in `wavelight/` first and commit the existing `docs/`.

**Produces:**
~~~swift
public struct NoteEvent: Codable, Equatable, Sendable { public var time, duration: Double; public var pitch: Double /* MIDI */; public var strength: Float /* 0...1 */; public var clarity: Float /* 0...1 */ }
public struct HitEvent: Codable, Equatable, Sendable { public var time: Double; public var strength: Float }
public struct PadFrame: Codable, Equatable, Sendable { public var level: Float; public var pitches: [Double] /* up to 3, strongest first */ }
public struct Score: Codable, Equatable, Sendable {
  public var duration: Double
  public var notes: [NoteEvent]; public var kicks, hits: [HitEvent]   // each sorted by time
  public var pads: [PadFrame]; public var loudness: [Float]           // one entry per 0.1 s
  public func pad(at: Double) -> PadFrame; public func loudness(at: Double) -> Float   // interpolated, clamped at the ends
}
public struct SceneSettings: Codable, Equatable, Sendable { title = "", artist = "", fontName = "Jost-Light", artistStrength = 0.5, linger = 1.0 /* 0.3...4 */, noteDetail = 0.5 /* 0...1 */ }
public struct SeededRandom: Sendable { public init(seed: UInt64); public mutating func next() -> Double /* 0..<1 */ }
~~~

- [ ] `interpolatesCurves`: loudness `[0, 1]` at 0.05 s gives 0.5; at 99 s gives 1.
- [ ] `emptyScoreIsSafe`: with no curves, both lookups return 0 and no pitches.
- [ ] `sameSeedSameNumbers`: two generators with seed 7 agree for 1,000 values, all in 0..<1.
- [ ] Commit: `feat: add project, score and settings`

### Task 2: Reading songs

**Files:** `SongFile.swift`, `SongFileTests.swift`

**Produces:**
~~~swift
public enum SongError: Error, Equatable { case unreadable, protected, silent, tooShort /* under 1 s */ }
public struct SongFile: Sendable {
  public init(url: URL) async throws
  public let url: URL; public let duration: Double; public let title: String
  public func blocks(seconds: Double, overlap: Double) -> AsyncThrowingStream<(start: Double, samples: [Float]), Error>  // mono, 48 kHz
}
~~~
Title is the file's title tag, else the file name without its extension. Decode in blocks, so an hour-long song never sits in memory whole. MP3 encoder padding must not shift the start.

- [ ] `keepsPitchAndTiming`: a 440 Hz tone with a click at 1.000 s, written as 44.1 kHz mono 16-bit, 48 kHz stereo 24-bit and 96 kHz stereo WAV: the peak is within 1 Hz of 440 and the click within 1 ms, in all three.
- [ ] `readsEveryFormat`: WAV, AIFF, M4A and a small MP3 fixture made with ffmpeg all open, with the click within 5 ms.
- [ ] `titleFallsBackToFileName`: untagged `Night Drive.wav` gives "Night Drive".
- [ ] `refusesBadFiles`: a text file named `.mp3` throws `.unreadable`; ten seconds of zeros throws `.silent`; half a second throws `.tooShort`.
- [ ] Commit: `feat: read songs in blocks`

### Task 3: Songs with known answers

**Files:** `TestSong.swift`, `TestSongTests.swift`

**Produces:**
~~~swift
public struct TestSong { public var truth: Score; public var samples: [Float] /* 48 kHz mono */; public func write(to: URL) throws
  public static func sequence() -> TestSong     // saw arpeggio, MIDI 45-84, 16ths at 106 bpm, 20 s
  public static func kickOverBass() -> TestSong // kick every beat over an 8th-note bass at MIDI 34-50, with dotted-8th echoes
  public static func padsOnly() -> TestSong     // two slow three-note chords, 20 s, no drums
  public static func hats() -> TestSong         // filtered noise bursts, no pitch
  public static func fullMix() -> TestSong      // all of the above plus -50 dB hiss and a 3 s silent gap
  public static func clicks(every: Double, count: Int) -> TestSong
}
public struct Match { public let found, missed, extra: Int }
public func match(_ found: [Double], _ truth: [Double], within: Double) -> Match  // one-to-one
~~~
Port the synth sounds from `tone`, `kickS` and `padS` in the mockup.

- [ ] `matchIsOneToOne`: found `[1.0, 1.01]` against truth `[1.0]` within 0.03 gives 1 found, 0 missed, 1 extra.
- [ ] `songsAreRepeatable`: generating `fullMix()` twice gives identical samples.
- [ ] Commit: `test: add songs with known notes`

### Task 4: Spectrogram and splitting

**Files:** `Spectrogram.swift`, `SpectrogramTests.swift`

**Produces:**
~~~swift
struct Spectrogram { let hop: Double /* 0.01 s */; let window: Int; var frames: [[Float]]; func frequency(ofBin: Int) -> Double }
func spectrogram(_ samples: [Float], window: Int) -> Spectrogram            // Hann; frame i is centred on i * 0.01 s
func split(_ s: Spectrogram) -> (sustained: Spectrogram, percussive: Spectrogram)  // median filters across time and across frequency, soft masks
~~~
Use window 2048 for timing and 16384 for low-pitch detail.

- [ ] `framesAreCentred`: a click at 0.500 s peaks in frame 50.
- [ ] `splitsToneFromClick`: for a steady tone plus clicks, at least 90% of the tone's energy is in `sustained` and at least 80% of the clicks' is in `percussive`.
- [ ] Commit: `feat: split sustained and percussive sound`

### Task 5: Bass drums and other hits

**Files:** `HitDetector.swift`, `HitDetectorTests.swift`

**Produces:** `func detectHits(_ samples: [Float]) -> (kicks: [HitEvent], hits: [HitEvent])`

A kick is a sudden rise at 30-120 Hz whose strongest low frequency falls by more than 2 semitones in its first 80 ms, or which never holds a steady pitch for 100 ms. A low hit that does hold one is a bass note and is ignored here. Other hits are unpitched rises above 1.5 kHz.

- [ ] `findsKicks`: `kickOverBass()` kicks: at least 90% found within 30 ms.
- [ ] `bassIsNotAKick`: the same song without its kick gives 0 kicks.
- [ ] `noDrumsNoLightning`: `padsOnly()` and `sequence()` give 0 kicks.
- [ ] `findsHats`: `hats()`: at least 90% found within 30 ms, and 0 kicks.
- [ ] Commit: `feat: find bass drums and other hits`

### Task 6: Notes

**Files:** `NoteDetector.swift`, `NoteDetectorTests.swift`

**Produces:** `func detectNotes(_ samples: [Float]) -> [NoteEvent]`

Find rises per semitone (MIDI 28-100), then drop those explained as overtones of a stronger, simultaneous lower note. `clarity` is how far the rise stands above its surroundings. Strength is relative to the loudest notes within 30 s, blended half and half with the whole song, so quiet passages stay visible but quieter.

- [ ] `findsTheSequence`: `sequence()`: at least 90% found within 30 ms, 85% within one semitone, extras under 10% of the true count.
- [ ] `findsPluckedBass`: `kickOverBass()` bass notes: at least 90% found within 30 ms.
- [ ] `echoesAreWeaker`: every detected echo in that song has lower strength than the note it repeats.
- [ ] `padsAreNotDrops`: `padsOnly()` gives at most 6 notes (one per chord tone).
- [ ] `silenceStaysEmpty`: no notes inside the silent gap of `fullMix()`, nor in 10 s of hiss at -50 dB.
- [ ] Commit: `feat: find notes in a mix`

### Task 7: Pads, loudness and the whole song

**Files:** `PadTracker.swift`, `SongAnalyser.swift`, `SongAnalyserTests.swift`

**Produces:**
~~~swift
func trackPads(_ samples: [Float]) -> [PadFrame]      // sustained energy held longer than 0.5 s
public struct SongAnalyser: Sendable { public init(); public func analyse(_ song: SongFile, progress: @Sendable (Double) -> Void) async throws -> Score }
~~~
Work in 30 s blocks with 2 s overlap, dropping duplicate events in the overlap. Cancelling the task stops it within one block.

- [ ] `followsPads`: in `padsOnly()`, level is above 0.5 mid-chord, and the pitches match the chord within half a semitone.
- [ ] `blocksJoinCleanly`: a 70 s sequence has no duplicate or missing notes within 100 ms of any join.
- [ ] `fullMixMeetsTheBar`: `fullMix()` finds at least 90% of clear notes and kicks within 30 ms.
- [ ] `isFastEnough` (release build): a 5-minute song takes under 15 s on the owner's M3.
- [ ] Commit: `feat: analyse a whole song`

### Task 8: First check with a real mix

**Files:** `VideoWriter.swift`, `Sources/wave-preview/main.swift`, `VideoWriterTests.swift`

**Produces:**
~~~swift
public enum VideoSize: Sendable { case preview /* 1280x720 */, hd /* 1920x1080 */, uhd /* 3840x2160 */ }
public final class VideoWriter { public init(to: URL, size: VideoSize, song: URL, tail: Double) throws
  public func append(_ buffer: CVPixelBuffer, frame: Int) async throws; public func finish() async throws; public func cancel() }
~~~
`swift run -c release --package-path WaveKit wave-preview <song> <out.mp4>` draws plain coloured circles for notes (low left, high right), a grey flash for kicks, small dots for other hits, and one line for pads. It also prints the counts of each.

- [ ] `videoKeepsTime`: export `clicks(every: 1, count: 10)` with a white frame at each click; reading it back, each white frame and its click are within 1/60 s.
- [ ] Make the preview from the owner's mix. Watch it yourself first and fix anything plainly wrong.
- [ ] Commit: `feat: preview what the analysis hears`
- [ ] **STOP.** Give the owner the video. Ask what is missed, what is wrong, and what is early or late. Tune Tasks 5-7 until they say it matches the music, keeping every test green. Do not start Task 9 before that.

---

## Stage 2: the picture

### Task 9: Director

**Files:** `SceneDirector.swift`, `LightningLimiter.swift`, `TitleSchedule.swift`, `SceneDirectorTests.swift`

**Produces:**
~~~swift
public struct Drop: Equatable, Sendable { public var x, distance: Double /* 0...1, near to far */; public var radius, amount: Float; public var colour: SIMD3<Float>; public var isInk: Bool }
public struct FrameState: Equatable, Sendable { public var drops: [Drop] /* starting on this frame */; public var lightning: Float; public var lightningPlace: SIMD2<Float>
  public var padLevel: Float; public var padRatios: SIMD3<Float>; public var loudness, titleProgress /* below 0 when hidden */, artistLevel, fade: Float }
public struct SceneDirector: Sendable { public init(score: Score, settings: SceneSettings); public let frameCount: Int; public func state(frame: Int) -> FrameState }
~~~
Values: colours and lightning decay from `pal`, `colour` and `step` in the mockup; drop sizes from `drop`, scaled by strength. Pitch 34-92 maps to left-right. Notes with `clarity < 1 - noteDetail` are hidden. The title takes 14 s, starting at 3 s and ending 5 s before the music ends. The tail is 3 s.

- [ ] `pitchSetsPlaceAndColour`: pitch 34 is left of 0.15 with red the strongest channel; pitch 92 is right of 0.85 with red the weakest.
- [ ] `limitsCrowding`: 40 notes in one second give at most 12 drops, and they are the 12 strongest.
- [ ] `lightningIsSafe`: kicks at 2, 4, 8 and 16 per second never give more than 3 flashes in any one-second window. A flash is a rise and fall of at least 10% of full brightness.
- [ ] `titleTimes`: a 300 s song shows it during 3-17 s and 281-295 s only; a 50 s song shows it once.
- [ ] `artistMakesWay`: `artistLevel` is 0 while the title is mid-screen, and equals `artistStrength` at 60 s.
- [ ] `quietScoreIsCalm`: an empty 30 s score gives no drops or lightning, and the title still travels.
- [ ] `endsDark`: `frameCount` is (duration + 3) x 60, and the last frame's `fade` is 0.
- [ ] `sameEveryTime`: two directors agree on every frame, whatever order frames are asked for.
- [ ] Commit: `feat: turn a score into scene instructions`

### Task 10: Ink

**Files:** `FluidSimulation.swift`, `Shaders/Fluid.metal`, `FluidSimulationTests.swift`

**Produces:** `final class FluidSimulation { init(device: MTLDevice) throws; func reset(); func step(_ state: FrameState, frame: Int, linger: Double, into: MTLCommandBuffer); var ink: MTLTexture { get } }`

Port `pInk`, `pForce`, `pDiv`, `pPr`, `pGr` and `pAdv` from the mockup, for its view 0 only. Keep its fixed grids (flow 256x144, ink 1536x864) at every output size, and its 22 pressure passes.

- [ ] `inkFadesOnTime`: with linger 1.0, one drop's total ink after 60 steps is 7-13% of its start; with 4.0, that takes 240 steps.
- [ ] `inkSpreads`: after 20 steps the drop covers at least 1.5 times its first area.
- [ ] `repeatable`: two runs of 300 steps give identical ink textures.
- [ ] `staysFinite`: 12 drops a second for 60 s gives no NaN or infinite values.
- [ ] Commit: `feat: simulate ink in water`

### Task 11: Night sea

**Files:** `SceneRenderer.swift`, `Shaders/Scene.metal`, `SceneRendererTests.swift`

**Produces:**
~~~swift
public final class SceneRenderer { public init(device: MTLDevice) throws
  public func prepare(_ director: SceneDirector, settings: SceneSettings, at frame: Int)   // reset, then run the preceding frames silently
  public func advance(to frame: Int)                                                       // runs every simulation step in between
  public func draw(into: MTLTexture, commandBuffer: MTLCommandBuffer) }
~~~
Port `pShow` for view 0: sky, clouds, lightning, pad lines, reflection, ripples, ink and grain. Loudness changes sky and water brightness by at most 25%. `prepare` runs back twice the linger time, but at least 2 s.

- [ ] `skyIsNavy`: with an empty score, average sky colour has blue at least twice red, and is not black.
- [ ] `lightningStaysInTheSky`: at full lightning, average brightness of the whole frame rises by less than 20 percentage points.
- [ ] `sizeDoesNotChangeShapes`: a 4K frame scaled to 1080p differs from the 1080p frame by under 2% on average.
- [ ] `scrubbingMatchesPlaying`: frame 600 after `prepare(at: 600)` differs from frame 600 played from 0 by under 2% on average.
- [ ] Render five stills beside the mockup at matching moments. Fix differences in colour, glow, size and softness, and save the pairs in `docs/reference-stills/`.
- [ ] Commit: `feat: draw the night sea`

### Task 12: Title and artist name

**Files:** `TextTexture.swift`, `Fonts/` (Jost, Michroma, Cormorant Garamond and Poiret One, each with its licence), additions to `Scene.metal` and `SceneRenderer.swift`, `TextTests.swift`

**Produces:** `public enum SceneFonts { public static let bundled: [String]; public static func register() }` and `func textTexture(_ text: String, font: String, device: MTLDevice) -> MTLTexture?` (nil for blank text)

Port `title`, `tx` and the artist lines from the mockup's shader, including the dimmed reflection. If a chosen font is missing, use Jost.

- [ ] `longTextFits`: an 80-character title leaves the texture's outer 1% empty on every side.
- [ ] `otherScriptsDraw`: "夜の海", "Ночь" and "شب" each draw something in Jost, using the system's fallback fonts.
- [ ] `blankShowsNothing`: empty and all-space text return nil, and the scene still draws.
- [ ] `missingFontFallsBack`: font "NoSuchFont" draws the same as Jost.
- [ ] Compare stills with the mockup, as in Task 11.
- [ ] Commit: `feat: add song title and artist name`

---

## Stage 3: the app

### Task 13: Export

**Files:** `Exporter.swift`, `ExporterTests.swift`, changes to `VideoWriter.swift`

**Produces:** `public struct Exporter { public func export(song: SongFile, score: Score, settings: SceneSettings, size: VideoSize, to: URL, progress: @Sendable (Double) -> Void) async throws }` and `public enum ExportError: Error { case notEnoughSpace(needed: Int64), failed(String) }`

1080p: H.264, 20 Mbit/s. 4K: HEVC, 60 Mbit/s. 60 fps, Rec. 709, AAC 48 kHz stereo at 320 kbit/s. Write to a temporary file beside the target and move it into place at the end. Prevent sleep while running.

- [ ] `matchesTheSpec`: a 5 s export has the right size, codec, 60 fps, colour tags, and lasts 8 s.
- [ ] `staysInSync`: with `clicks(every: 1, count: 10)`, the matching light or drop appears within one frame of each click.
- [ ] `cancelLeavesNothing`: cancelling halfway leaves no file, and an older file with that name is untouched.
- [ ] `checksSpaceFirst`: with free space reported as 1 MB, it throws `notEnoughSpace` before writing.
- [ ] `keepsUp` (release build): 60 s at 1080p exports in under 60 s on the M3.
- [ ] Commit: `feat: export video`

### Task 14: Live playback

**Files:** `LivePlayer.swift`, `LivePlayerTests.swift`

**Produces:** `@MainActor @Observable public final class LivePlayer { public init(song: SongFile, director: SceneDirector) throws; public func play(), pause(), seek(to: Double); public var time: Double { get } /* what is being heard now */; public var isPlaying: Bool { get }; public var volume: Float; public func frameToShow() -> Int }`

Take time from the audio clock minus the output's reported delay. Put the clock behind a protocol so tests can drive it.

- [ ] `allowsForDelay`: with a fake clock at 10.0 s and 0.2 s of output delay, `frameToShow()` is 588.
- [ ] `neverSkipsSteps`: if drawing stalls for 0.5 s, the renderer still runs all 30 steps in between.
- [ ] `survivesDeviceChange`: after an output-change notice while playing, it is still playing and time has moved by less than 0.3 s.
- [ ] `liveEqualsExport`: frames 120, 600 and 1,200 from the live path equal the export path before encoding.
- [ ] Commit: `feat: play live with the picture`

### Task 15: The window

**Files:** everything in `App/`, `project.yml`, `Makefile` (`make run`), and `ExportSheet.swift`. `AppModel` keeps its rules in WavePlayers as `SessionState.swift`, with `SessionStateTests.swift`.

**Produces:** `SessionState`, with states `empty`, `analysing(Double)`, `ready`, `exporting(Double)` and `failed(message: String)`

Layout as sketched in section 6 of the spec: 16:9 picture, controls bar, settings panel, Export button. Open by drop or File > Open. Space plays and pauses. Controls hide in full screen after 2 s without mouse movement. The font picker lists the bundled four first, then installed fonts. Settings changes show immediately, without analysing again.

- [ ] `remembersTheRightThings`: artist, font and sliders survive a relaunch; the title comes from the new song.
- [ ] `plainMessages`: every `SongError` and `ExportError` has a message that says what happened and what to do, with no error codes.
- [ ] `newSongCancelsOld`: opening a second song during analysis shows only the second.
- [ ] `quitDuringExportAsks`: a quit request while exporting needs confirmation, and confirming removes the partial file.
- [ ] Build with `xcodegen generate` and `xcodebuild`, then use the real app: open, play, scrub, change each setting, go full screen, export. Check every control by keyboard and with VoiceOver labels.
- [ ] Commit: `feat: add the Wavelight window`

### Task 16: Final check

**Files:** `README.md`, `CLAUDE.md`, `docs/measurements.md`

- [ ] Export a generated 60-minute song at 1080p. It finishes, memory stays within 200 MB of its level at minute 5, and sync at minute 59 is within one frame.
- [ ] Measure live playback at 1080p on the M3: 60 fps, with under 1% of frames late over 5 minutes.
- [ ] Record both results in `docs/measurements.md`, including anything that missed its target.
- [ ] Write the README (how to use it) and CLAUDE.md (commands, structure, and the model rule: Opus only for planning, Sonnet for all other work, never Fable).
- [ ] Have a fresh Sonnet reviewer check the whole branch against the spec. Fix what it finds.
- [ ] Commit: `docs: add guide and measurements`
- [ ] **STOP.** The owner watches one of their own songs, live and exported, and decides whether they would publish it.
