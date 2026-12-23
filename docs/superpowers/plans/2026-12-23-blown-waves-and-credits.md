# Wind-blown waves and closing credits: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Earlier waves drift away into the horizon, up to 10 in all, and the video closes with credits.

**Architecture:** `SceneDirector` works out each frame's waves, with their ages, only when a picture is drawn; the shader places each by its age. The director also decides how long the ending is and how strongly the credits show. The renderer draws them over the faded picture from text textures.

**Tech stack:** Swift, Metal, AVFoundation, SwiftUI, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-23-blown-waves-and-credits-design.md`

## Global constraints

- Everything is deterministic from the frame number. Randomness only from `SeededRandom`, or noise worked out from song time in shaders. Live, export and scrubbing give the same pictures.
- `WaveCore` imports Foundation only. `WaveScene` never imports AVFoundation. `WaveAnalysis` never imports Metal. No SwiftUI in `WavePlayers`.
- Structures shared with shaders are declared on both sides: change both.
- Drawing takes under 6 ms at 1080p and 20 ms at 4K.
- No compiler warnings. British English. Tests are silent and write only to temporary folders. Never weaken a threshold to pass: report it.
- Every subagent runs on Sonnet (`model: "sonnet"`), reviewers included. Never Fable.
- Test command: `swift test --package-path WaveKit`. The whole suite passes before each task's commit.

## Review focus

1. Scrubbing to any frame, including the first second: the same waves as when played through.
2. Text cleared or typed while the song plays or during the credits: no crash, no stuck player, the right length.
3. A very long title or address: shrinks to fit, and lines never overlap.
4. A song with no album tag opened after one that has it: the other song's album is not kept.
5. A song under 14 s, where the title may still be crossing at the end: it fades with the picture.

---

### Task 1: Waves blown into the horizon

**Files:**
- Modify: `WaveCore/SceneSettings.swift`, `WaveCore/SceneDirector.swift`, `WaveScene/SceneRenderer.swift`, `WaveScene/Shaders/Scene.metal` (all under `WaveKit/Sources`)
- Test: `SceneDirectorTests.swift`, `SceneRendererTests.swift`, `TextTests.swift`, and others that give `FrameState` waves

**Interfaces:**
- Produces:

```swift
// SceneSettings, last in the initialiser
public var waveCount: Int          // default 10
public static let waveCounts = 1...10

/// A line of sound on the horizon.
public struct Wave: Equatable, Sendable {
    public var points: [Float]     // Waveform.windowCount of them, -1...1
    public var age: Float          // 0 for the current sound, up to 1 at the horizon
    public var strength: Float     // 0...1, before any fading with age
}
// SceneDirector
public func waves(frame: Int) -> [Wave]          // the current sound first, then ever older
public mutating func updateLook(settings: SceneSettings)   // was updateText; now takes up waveCount too
// SceneRenderer
public func updateLook(settings: SceneSettings)  // was updateText
```

  `FrameState.waves` and `waveCount` go. The internal `SceneRenderer.prepare(linger:at:states:)` gains `waves: @escaping (Int) -> [Wave] = { _ in [] }`. The renderer asks for waves only in `draw`, not for simulation steps. No waves means one calm line.

**Which waves:** a wave lives 54 frames. With `count = waveCount - 1` earlier waves, they are let go at frames `k * 54 / count` for k = 0, 1, 2... (whole-number division). At frame n, those let go at c with `0 < n - c < 54` show, with `age = (n - c) / 54` and the points of `waveform.window(at: c / 60)`. Strength is 1 for the front wave, and `smoothstep(0, 0.15, peak)` for the others, where `peak` is their largest magnitude; those with strength 0 are left out. An empty waveform gives `[]`.

- [ ] **Step 1: Write the failing tests** (a 110 Hz waveform, 5 s, unless said)
  - `theFrontWaveIsTheSound`: `waves(frame: 120)[0]` is `window(at: 2)`, age 0, strength 1.
  - `earlierWavesKeepTheirShape`: use a tone rising in pitch. For each earlier wave at frame 200, frame 201 has one with the same points and an age 1/54 greater, unless that age is 1 or more.
  - `asManyWavesAsAsked`: for each count from 1 to 10, frames 100 to 200 have `count` waves, or one fewer on the frames when a wave is let go; ages only rise along the list.
  - `startsWithOneWave`: frame 0 has just one. `silenceIsOneLine`: in 2 s of silence after 2 s of tone, by 1 s into the silence there is only the front wave.
  - `waveCountTakesEffectAtOnce`: `updateLook` with `waveCount: 3` changes `waves(frame:)` and leaves `state(frame:)` as it was.
  - Renderer, `wavesSinkIntoTheHorizon`: draw one front wave of zeros and one earlier wave of zeros at strength 1, at ages 0.3, 0.6 and 0.9. Against a picture with the front wave only, the row where they differ most gets nearer to 0.6 each time, and by age 0.9 the greatest difference is under a third of that at 0.3.
  - Renderer, `wavesNarrow`: at age 0.6, with loud points, nothing differs beyond x = 0.92 at the right edge.
  - Move the other tests over to `Wave`. `drawingIsFastEnough` must draw 10 waves.
- [ ] **Step 2: Run them.** Expected: they fail to build.
- [ ] **Step 3: Write the director's part.** Rename `updateText` everywhere, the app included.
- [ ] **Step 4: Send the waves.** 10 x 240 floats is over `setFragmentBytes`' 4 KB, so use an `MTLBuffer` made for each picture. Send the number of waves, and each one's age and strength.
- [ ] **Step 5: Place them in `Scene.metal`.** For age a:
  - Height of the middle: `horizon + 0.10 * pow(1 - a, 1.5)`. Height of the wave: `0.09 * (1 - 0.85 * a)`.
  - Across: `u = (x - (0.5 - 0.18 * a)) / (1 - 0.3 * a) + 0.5`, plus a ruffle of `0.03 * a * (layeredNoise(float2(x * 6 + time * 0.8, a * 3)) - 0.5)`. Read the points at u. Nothing outside 0...1, and ends that fade over the last 0.08 of u, coming in as a goes from 0 to 0.15 so that the front wave still runs to the edges.
  - The slope that keeps the line's thickness even must allow for the narrowing.
  - Core: `220000 / (1 + 6 * a)` in place of 220000. Glow only for a = 0 and in proportion to `1 - a` for others.
  - Strength: `(a == 0 ? 1 : 0.6 * pow(1 - a, 1.5)) * strength`. Colour goes from cyan to violet with a.
  - Skip a wave where the point is too far from it to show, to save time.
  - The front wave must look as it does now.
- [ ] **Step 6: Whole suite, `make build`, and `drawingIsFastEnough` in release.** Expected: PASS.
- [ ] **Step 7: Look at it.** Export `TestSong.fullMix()` as before. Stills of a loud passage with 10, 5 and 1 waves, 8 frames in a row, and the silent gap just after the sound stops. The waves must read as drifting away, not as a tangle.
- [ ] **Step 8: Commit.** `feat: let the wind take earlier waves into the horizon`

### Task 2: An ending with room for credits

**Files:**
- Modify: `WaveCore/SceneSettings.swift`, `SceneDirector.swift`, `TitleSchedule.swift`, `WaveAnalysis/SongFile.swift`, `WavePlayers/LivePlayer.swift`, `EngineOutput.swift`, `Exporter.swift`
- Create: `WaveCore/Credits.swift`
- Test: `CreditsTests.swift` (new), `SceneDirectorTests`, `SongFileTests`, `LivePlayerTests`, `ExporterTests`

**Interfaces:**
- Produces:

```swift
// SceneSettings, after artist in the initialiser, both "" by default
public var album: String
public var link: String
// Credits.swift
public struct Credits: Equatable, Sendable {
    public init(_ settings: SceneSettings)
    public let title, artist, album, link: String   // trimmed; the link as it is shown
    public var isEmpty: Bool
}
// SceneDirector, in place of the static tail
public static func tail(for settings: SceneSettings) -> Double   // 8 with credits, 3 without
public let tail: Double
// FrameState
public var creditsLevel: Float   // 0...1, default 0
// SongFile
public let album: String?        // nil if there is no tag or it is blank
// LivePlayer
public func follow(_ director: SceneDirector)   // takes up a new length, and plays on from the same time
```

- [ ] **Step 1: Write the failing tests**
  - `linksAreShownShort`: `"https://soundcloud.com/night-ferry"`, `"http://www.soundcloud.com/night-ferry/"`, `" soundcloud.com/night-ferry?si=abc&utm_source=x "` and `"HTTPS://SoundCloud.com/night-ferry"` all give an address without scheme, `www.`, closing slash or query, with the letters' case otherwise kept. `""`, `"  "` and `"https://"` give `""`.
  - `creditsComeAndGo`: for a 30 s song with a title, `frameCount == 38 * 60`; `creditsLevel` is 0 up to 30 s, 0.5 at 31.5 s, 1 from 33 to 37 s and 0 on the last frame; it changes by under 0.03 a frame. `fade` is 1 up to 30 s and 0 from 33 s on.
  - `noCreditsEndsAsBefore`: with all four blank, `frameCount == 33 * 60`, `creditsLevel` always 0, and `fade` as in `endsDark`.
  - `artistMakesWayForTheCredits`: with credits, `artistLevel` goes smoothly to 0 between 30 and 31 s.
  - The title's crossings are at the same times as before, with and without credits.
  - `readsTheAlbum`: from an M4A or MP3 tag and from a WAV's info, as the title tests do; nil without one.
  - `followsANewLength`: a playing player given a longer director plays on from the same time and stops at the new end; a stopped one stays where it is, and one beyond a shorter end goes to that end.
  - Exports last 8 s longer than the song with a title, and 3 s with no text at all.
- [ ] **Step 2: Run them.** Expected: they fail to build.
- [ ] **Step 3: Write it.**
  - Credits level: `smoothstep(0, 3, t) * (1 - smoothstep(7, 8 - 1/60, t))`, t counted from the end of the song. The picture's fade always takes the first 3 s.
  - The title schedule keeps using 3 s.
  - Whether there are credits is fixed when the director is made. `updateLook` does not change its length.
  - The sound output gets its end with each start: `start(from position: Double, to end: Double)`, in place of `EngineOutput`'s `end`.
  - Read the album as the title is read, sharing the code, with its repair of UTF-8.
- [ ] **Step 4: Whole suite.** Expected: PASS.
- [ ] **Step 5: Commit.** `feat: make room for credits after the song`

### Task 3: Draw the credits

**Files:**
- Modify: `WaveScene/SceneRenderer.swift`, `Shaders/Scene.metal`; `TextTexture.swift` only if needed
- Test: `TextTests.swift`

**Interfaces:**
- Consumes: `Credits`, `FrameState.creditsLevel`.

- [ ] **Step 1: Write the failing tests**
  - `creditsShowOnBlack`: at `creditsLevel: 1, fade: 0` with all four texts, there are four separate bands of light, centred across to within 0.01, together centred on the picture's middle to within 0.02, the first with the tallest letters. At level 0 the picture is black.
  - `creditsCloseUp`: with the album empty, three bands, with even gaps, still centred. With only an artist, one band in the middle.
  - `longCreditsFit`: 120 letters in every field: nothing within 0.02 of an edge, and four separate bands.
  - `creditsTakeUpNewText`: `updateLook` with another album changes the next picture and leaves the ink as it was.
- [ ] **Step 2: Run them.** Expected: they fail.
- [ ] **Step 3: Draw them.**
  - The song title and artist reuse their textures; the album and link get `TextLine`s of their own.
  - Widths of the boxes: title 0.5, the others 0.36, link 0.42. The room each line takes from top to bottom: title 0.11, the others 0.08. Work out each line's centre in Swift from the lines there are, and send centre, width and level.
  - Colour `(0.74, 0.86, 1)` for the title and `(0.62, 0.74, 1)` for the rest; brightness 0.95, 0.8, 0.65 and 0.65. The title has its glow, as in `title`.
  - Added after `fade`, so that the fade does not touch them, and before the curve that ends `drawPicture`.
- [ ] **Step 4: Whole suite, `make build`, and look at it:** export a song of a few seconds with all four, and stills at 1, 2, 4 and 7.5 s after the music, plus one with a long title and no album.
- [ ] **Step 5: Commit.** `feat: close with credits`

### Task 4: The settings in the app, and the documents

**Files:**
- Modify: `WavePlayers/SessionState.swift`, `Wording.swift` if needed, `App/SettingsPanel.swift`, `App/PictureView.swift` if needed; `README.md`, `CLAUDE.md`, `docs/measurements.md`
- Test: `SessionStateTests.swift`

**Interfaces:**
- Consumes: `waveCount`, `waveCounts`, `album`, `link`, `SongFile.album`, `LivePlayer.follow`, `SceneDirector.tail(for:)`.

- [ ] **Step 1: Write the failing tests**
  - `remembersTheRightThings` also covers `album`, `link` and `waveCount`. A stored wave count outside 1...10 is brought within it.
  - `anAlbumTagIsNotKept`: with "Typed" remembered, a song tagged "Tagged" shows "Tagged"; the next song, without a tag, shows "Typed", and so does a new launch. Editing a filled-in album counts as typing it, and so does clearing it.
  - A song read again because its file changed keeps a typed album and takes up a changed tag, as the title does.
  - `creditsChangeTheLength`: clearing all four, once settled, gives a director and player 5 s shorter; typing one again gives them back. Changing the text from one name to another makes no new director. Changing `waveCount` makes none either.
- [ ] **Step 2: Run them.** Expected: they fail.
- [ ] **Step 3: Write it.** Work the picture out again when whether there are credits changes, and have the player `follow` the new director.
- [ ] **Step 4: The panel.** After "Artist": "Album" (placeholder "Album name") and "SoundCloud" (placeholder "soundcloud.com/your-name"). A "Waves" slider after "Ink lingers", whole numbers from 1 to 10, spoken as "10 waves" and "1 wave". Labels and accessibility as for the others.
- [ ] **Step 5: The documents.** `README.md`: the new settings, the waves, the ending, and that links in a video cannot be clicked, so the address should go in the YouTube description too. `CLAUDE.md`: link the new spec. `docs/measurements.md`: new drawing and export times, with the load.
- [ ] **Step 6: Whole suite, `make build`.** Expected: PASS, no warnings.
- [ ] **Step 7: Commit.** `feat: add waves, album and SoundCloud to the settings`
