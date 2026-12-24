# Recurring Names Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The artist name with its SoundCloud address returns in the sky every 19 s, and the song name under the water every 29 s, so that a copied video still says whose it is.

**Architecture:** `SceneDirector` works out when, where and how strongly each name shows, and puts it in `FrameState`. `SceneRenderer` sizes the lettering and prepares the light shafts once as a texture, whenever the text or font changes. `Scene.metal` draws the artist name as part of the sky, so that the water reflects it, and the song name on the plane of the water, beneath the ink.

**Tech Stack:** Swift 6, Metal (shaders compiled from text at launch), CoreText, Swift Testing, SwiftUI.

**Spec:** `docs/superpowers/specs/2026-12-24-recurring-names-design.md`. Read it first, and open the two mockups it names.

## Global Constraints

- Run the whole suite with `swift test --package-path WaveKit`; one test with `--filter <name>`. No warnings.
- Everything is deterministic from the frame number. Randomness only from `SeededRandom`. No clock or system random.
- A song's drops and lightning stay exactly as they were: seeds `seed`, `&+ 1` and `&+ 2` are taken; use `&+ 3` and `&+ 4`.
- WaveCore imports Foundation only; WaveScene never imports AVFoundation. Structures shared with shaders change on both sides.
- Drawing limits with 10 waves and both names in full: 6 ms at 1080p, 20 ms at 4K. Never weaken a threshold; report it.
- Tests are silent and write only to temporary folders. British English in all text the user sees.
- No new settings. The title's crossings and the closing credits do not change.
- Each agent runs on Sonnet 5.6 or Opus 5.6, chosen by how hard its task is; never Fable.
- Commit messages end with a `Co-Authored-By` line for the model that wrote the commit.

## Review Focus

1. **A very long title or address:** it shrinks, stays between 0.1 and 0.9 of the width, and can still be read (tasks 3, 4).
2. **No song title:** there is no crossing to avoid, so the artist name keeps its turns near the end (task 1).
3. **A name in Japanese, Arabic or emoji:** it makes a silhouette and shafts like any other (task 3).
4. **Editing the name while it shows:** the lettering and shafts change together, and no earlier shafts are left (task 3).
5. **Scrubbing into the middle of a turn:** the same picture as playing there (task 4).

## Files

| File | Change |
|---|---|
| `WaveCore/NameSchedule.swift` | New: turns, strength, light and places |
| `WaveCore/TitleSchedule.swift`, `SceneDirector.swift`, `SceneSettings.swift` | Give the crossings; carry the names; lose the old name |
| `WaveScene/TextTexture.swift` | Say how wide the ink is |
| `WaveScene/NameLayout.swift` | New: sizes and places of the lettering |
| `WaveScene/LightShafts.swift` | New: the prepared texture |
| `WaveScene/SceneRenderer.swift`, `Shaders/Scene.metal` | Draw them |
| `WavePlayers/SessionState.swift`, `Wording.swift`, `App/SettingsPanel.swift`, `App/ExportSheet.swift` | Slider out, note in |

Paths below leave out `WaveKit/Sources/` and `WaveKit/Tests/`.

---

### Task 1: When and where the names show

**Files:**
- Create: `WaveCore/NameSchedule.swift`; Test: `WaveCoreTests/NameScheduleTests.swift`
- Modify: `WaveCore/TitleSchedule.swift`, `WaveCore/SceneDirector.swift`; Test: `WaveCoreTests/SceneDirectorTests.swift`

**Interfaces:**
- Produces:

```swift
/// How a returning name shows on one frame.
public struct NameShowing: Equatable, Sendable {
    public var level: Float         // 0...1; 0 between turns
    public var light: Float         // of the light behind it; about 1 while held
    public var place: SIMD2<Float>  // centre; x from the left, y from the bottom
    public init(level: Float = 0, light: Float = 0, place: SIMD2<Float> = SIMD2(0.5, 0.5))
}

struct NameSchedule: Sendable {
    static let showing = 7.5
    init(first: Double, every: Double, duration: Double,
         x: ClosedRange<Double>, y: ClosedRange<Double>, seed: UInt64)
    /// Turns that overlap any of `crossings` are missed.
    func showing(at time: Double, avoiding crossings: [ClosedRange<Double>]) -> NameShowing
}
```

- `TitleSchedule.crossings: [ClosedRange<Double>]`; `FrameState.artistName` and `FrameState.songName`, both `NameShowing`, defaulting to `NameShowing()` in its initialiser, after `artistLevel`.

- [ ] **Step 1: Write the failing tests.** Turn starts are found by looking at every frame.
  - `turnsComeWhenTheyShould`, for (duration, title) → artist starts; song starts:
    - 600 s, titled → `29 + 19n` for n in 0...28 (last 561); `39 + 29n` for n in 0...18 (last 561)
    - 600 s, no title → artist n in 0...29 (last 580); song n in 0...19 (last 590)
    - 60 s, titled → [29]; []
    - 40 s, titled → [29]; []
    - 36.5 s → [29]; [] and 36.4 s → []; [] and 10 s → []; []
  - `eachTurnIsHeld`: at 29 s after its start by `a`: `level` is 0 at a = 0, 0.5 at 0.5, 1 from 1 to 6, 0.5 at 6.75, 0 at 7.5. It changes by under 0.03 a frame.
  - `lightSwellsAndSettles`: `light` is 0 wherever `level` is; at most 1.25 anywhere; between 0.92 and 1.08 for a in 2.5...6; above 1.05 somewhere in a 0.9...1.2; changes by under 0.05 a frame.
  - `placesVaryWithinTheirRanges`: over the 600 s song, artist x in 0.40...0.60 and y in 0.84...0.87; song x in 0.40...0.60 and y in 0.24...0.34. The place is constant through a turn, all turns differ, a second director gives the same, and a score with one more note gives others.
  - `titleComingAndGoingMovesNothing`: `updateLook` with a blank title gives back the late turns; the places of the rest are unchanged.
  - `dropsAndLightningAreAsBefore`: before changing anything, print an FNV-1a hash of `drops`, `lightning` and `lightningPlace` over every frame of the test file's busiest score, and write that number into the test.
- [ ] **Step 2: Run them.** `--filter WaveCoreTests`. Expected: they fail to build.
- [ ] **Step 3: Write it.**
  - Turn `n` starts at `first + every * n`, and exists when `start + 7.5 <= duration`. It is missed when `start < crossing.upperBound && start + 7.5 > crossing.lowerBound`. Places are drawn from `SeededRandom` for every turn that exists, x then y, missed or not.
  - For `a` seconds into turn `n`:

```swift
level = smoothstep(0, 1, a) * (1 - smoothstep(6, 7.5, a))
light = level * (1 + 0.3 * exp(-2.2 * max(a - 0.7, 0))) * (1 + 0.07 * sin(5.3 * a + n) * sin(8.9 * a + 2 * n))
```

  - Artist: first 29, every 19, seed `&+ 3`. Song: first 39, every 29, seed `&+ 4`. The director passes `hasTitle ? title.crossings : []`.
- [ ] **Step 4: Whole suite.** Expected: PASS.
- [ ] **Step 5: Commit.** `feat: work out when the artist and song names return`

### Task 2: Take away the faint artist name

**Files:**
- Modify: `WaveCore/SceneSettings.swift`, `SceneDirector.swift`, `TitleSchedule.swift`; `WaveScene/SceneRenderer.swift`, `Shaders/Scene.metal`; `WavePlayers/SessionState.swift`; `App/SettingsPanel.swift`
- Test: `SceneDirectorTests.swift`, `TextTests.swift`, `SessionStateTests.swift`

**Interfaces:**
- Produces: `SceneSettings` without `artistStrength`; `FrameState` without `artistLevel`; `AppModel` without `artistStrengthRange`.

- [ ] **Step 1: Change the tests.** Delete those about the faint name only (its strength, its making way for the title or credits, the reflection dimmed behind it). In those that use it along with other things, drop it and keep the rest. Add `anOldNameStrengthIsIgnored`: with 0.8 stored under `"artistStrength"`, a new `AppModel` has `settings == SceneSettings()`.
- [ ] **Step 2: Remove it.** `artistStrength`, `artistLevel`, `artistVisibility`, `artistStrengthRange`, the saved key, the "Name strength" slider; in the shader `artistPlace`, `artistName`, `behindArtist` and `Scene.artistLevel`. The credits keep the artist's texture.
- [ ] **Step 3: Check nothing is left.** `grep -rnE 'artistStrength|artistLevel|artistVisibility|behindArtist|Name strength' WaveKit App` finds only the new test.
- [ ] **Step 4: Whole suite and `make build`.** Expected: PASS, no warnings.
- [ ] **Step 5: Commit.** `feat: remove the faint artist name from the water`

### Task 3: The artist name in the sky

**Files:**
- Create: `WaveScene/NameLayout.swift`, `WaveScene/LightShafts.swift`; Test: `WaveSceneTests/NameTests.swift`
- Modify: `WaveScene/TextTexture.swift`, `SceneRenderer.swift`, `Shaders/Scene.metal`

**Interfaces:**
- Consumes: `FrameState.artistName`, `Credits.link`.
- Produces: `TextLine.inkWidth: Float`, the ink's width as a share of its box, 0 for no text; and

```swift
/// Where lettering goes. Widths are of the text's 8:1 box, as shares of the picture's.
enum NameLayout {
    static let mostWidth: Float = 0.7
    /// `size`: the font size as a share of the picture's width.
    static func boxWidth(size: Float, of line: TextLine) -> Float
    /// `centre`, moved so that ink `width` wide stays within 0.1...0.9.
    static func kept(_ centre: Float, width: Float) -> Float
}

struct LightShafts {
    private(set) var texture: MTLTexture?
    /// Draws them again only when something has changed. Nothing to light gives no texture.
    mutating func set(name: TextLine, address: TextLine, key: [String], using draw: (…) throws -> MTLTexture) throws
}
```

  The `using` closure's parameters are the implementer's choice: whatever the pass below needs.

- [ ] **Step 1: Write the failing tests.** `FrameState(artistName: NameShowing(level: 1, light: 1, place: SIMD2(0.5, 0.855)))`, no waves, unless said. "Letters" are pixels darker, and "light" pixels brighter, than in the same picture with `level: 0, light: 0`.
  - `artistIsASilhouette`: with artist and address there are two bands of letters, centred across to within 0.01. The upper is centred at 0.883 ± 0.015 up the picture and the lower at 0.795 ± 0.015. The sky just outside the letters is at least 0.15 brighter than the letters.
  - `lightStaysNearTheName`: columns beyond 0.45 of the width from the name's centre, and the whole picture on average, are under 0.05 brighter.
  - `theWaterReflectsIt`: there is light between heights 0.25 and 0.45. With a title and `songName.level = 1`, that light, measured against the same state with the artist name at level 0, is at most 0.15 of what it was; with no title it is not dimmed.
  - `oneOfTheTwoAlone`: only an artist, or only an address, gives one band, centred at 0.855 ± 0.015. With neither, the picture is the same as at level 0.
  - `longNamesStayInside`: 80 letters in both, at x 0.40 and 0.60: all letters between 0.1 and 0.9 across, and none wider than 0.7.
  - `everyScriptIsLit`, for "夜の海", "شب" and "🌊 Sea 🌙": there are letters and light.
  - `wavesDimBehindTheAddress`: a wave drawn through the address with `sineWaves` adds at most 0.4 of the light there that it adds at level 0, and at least 0.95 of it at x 0.05.
  - `editingTheNameChangesItsLight`: after `updateLook` with another artist, the picture is the same as a fresh stage's with that artist. With a blank one and no address, it is as at level 0.
  - `reportsNamesThatCannotBeDrawn` in `TextTests` also covers the shafts: with `makeTextBuffer` failing, `failure` is set and no light shows; at the next `updateLook` that works, it does.
- [ ] **Step 2: Run them.** `--filter NameTests`. Expected: they fail.
- [ ] **Step 3: Lay it out.** The letters of a box are 340/4096 of its width, so:

```swift
boxWidth = min(size / (340 / 4096) / line.shrink, mostWidth / line.inkWidth)
```

  Sizes 0.060 and 0.023. Centres above `place.y`: name +0.028 and address −0.060; one on its own, 0. Both share one x, kept for the wider.
- [ ] **Step 4: Prepare the shafts.** One render pass into an `r16Float` texture, 1024 × 512, covering 2.25 times the lettering's width and height about `source`, which is `place + (0, 0.01)`. It takes its command buffer from `makeTextBuffer`, as the lettering does. For each point `p`, with `cover` the lettering's at mip level 2:

```
sum over k = (i + 0.5) / 64, i in 0..<64, of (1 - k) * cover(mix(p, source + (p - source) * 0.45, k)), over the sum of (1 - k)
```

- [ ] **Step 5: Draw it in the sky,** in a function that both the sky and its reflection call, after `clouds` and before the haze, waves and title. `cover` and `edge` are those of `clouds`; `half` is half the wider line's ink.

```metal
float2 away = (p - place) * float2(2.3 * min(1.0, 0.19 / half), 5.5);
float glow = exp(-dot(away, away) * 1.5) * (0.42 + 0.38 * edge + 0.3 * (1 - cover));
colour += float3(0.36, 0.46, 1) * glow * light * 0.47;
colour += float3(0.5, 0.66, 1) * shafts * light * 1.28 * (0.75 + 0.5 * layeredNoise(p * float2(9, 5) + scene.time * 0.15));
colour = mix(colour, float3(0.008, 0.016, 0.06), letters * level * 0.96);
```

  In the reflection, `light` and `level` are both multiplied by `1 - 0.9 * songName.level`; that level counts as 0 with no title. In the sky, `waveLines` is multiplied by `1 - 0.67 * level * m`, where `m` is 1 over the address's ink and eases to 0 within 0.03 around it. Skip all of it when `level` and `light` are 0.
- [ ] **Step 6: Whole suite.** Expected: PASS. If a number above misses a test's limit, change the drawing, not the limit, and say so.
- [ ] **Step 7: Look at it.** Stills at full strength beside `artist-name-mockup.html`, with a quiet sky, loud waves and lightning. Correct differences in size, softness and brightness.
- [ ] **Step 8: Commit.** `feat: light the artist name from behind the clouds`

### Task 4: The song name under the water

**Files:**
- Modify: `WaveScene/SceneRenderer.swift`, `Shaders/Scene.metal`
- Test: `NameTests.swift`, `SceneRendererTests.swift`

**Interfaces:**
- Consumes: `FrameState.songName`, `NameLayout`, `TextLine.inkWidth`.

- [ ] **Step 1: Write the failing tests.** `songName: NameShowing(level: 1, light: 1, place: SIMD2(0.5, 0.29))`.
  - `songLiesInTheWater`: one band of light, all of it below the horizon, centred at 0.5 ± 0.01 across and 0.29 ± 0.02 up. The picture above the horizon is the same as at level 0.
  - `songLiesFlat`: for the title "HHHHHHHH", the lit width near the bottom of the letters is at least 1.04 times that near the top.
  - `longTitlesStayInside`: 80 letters at x 0.40 and 0.60 and y 0.24: all light between 0.1 and 0.9 across.
  - `smallLettersBendLess`: for an 80-letter title, over 60 frames, the top and bottom of the band move by no more than a quarter of the letters' height.
  - `inkDoesNotHideTheSong`: with the strongest drops of ink landing on it, half a second later the letters are still at least 0.08 brighter than the ink beside them, on average.
  - `blankSongShowsNothing`: the same picture as at level 0.
  - `namesAreTheSameAfterAScrub`: a 120 s score with title, artist and address: at 31 s (artist name) and at 41 s (song name), a stage that went on to 50 s and back equals one prepared there, and one that played from 25 s has the same picture above the horizon.
  - `drawingIsFastEnough` also measures 10 waves with both names in full, against the same 6 ms and 20 ms.
- [ ] **Step 2: Run them.** Expected: they fail.
- [ ] **Step 3: Draw it** in `waterPicture`, after the title's reflection and before the ripples and ink. `place` is the point on the water, as there.
  - Size 0.066. At its centre the box is as wide as `boxWidth` and 1.04 times as high as it would be upright. With `s` the `scale` at the centre, its width on the water is `boxWidth * s / 2.222`, and its height `1.04 * boxWidth * textHeight * s * s / (horizon * 1.5326)`.
  - `NameLayout.kept` is given 1.08 times the ink's width, as the near side is wider.
  - The point looked up is `p + swell * float2(0.016, 0.030) * min(1, size shown / 0.066)`.

```metal
float dapple = 0.72 + 0.6 * layeredNoise(place * float2(16, 22) - scene.time * float2(0.3, 0.2));
colour += float3(0.60, 0.76, 1) * (letters * 0.62 * dapple + softLetters * 0.16) * level;
```

  `softLetters` is the text at the mip level with about 256 texels to the picture's width, by `softCover`'s method. Ink over the letters is multiplied by `1 - 0.35 * letters * level`.
- [ ] **Step 4: Whole suite, then the speed test** alone: `WAVELIGHT_SPEED_TESTS=1 swift test --package-path WaveKit -c release -Xswiftc -enable-testing --filter drawingIsFastEnough`. Expected: PASS. If 4K misses its limit, report the figures before changing the look.
- [ ] **Step 5: Look at it.** Stills beside `song-name-mockup.html`: calm water, busy ink, an 80-letter title, and both names together.
- [ ] **Step 6: Commit.** `feat: lay the song name under the water`

### Task 5: The export note and the documents

**Files:**
- Modify: `WavePlayers/Wording.swift`, `App/ExportSheet.swift`; `README.md`, `CLAUDE.md`, `docs/measurements.md`
- Test: `SessionStateTests.swift`

**Interfaces:**
- Produces: `AppModel.missingNames(in settings: SceneSettings) -> String?`, public and static.

- [ ] **Step 1: Write the failing test** `saysWhichNamesAreMissing`. Blank, or only spaces, counts as empty; the album does not matter.

| Empty | Text |
|---|---|
| none | nil |
| artist | `The artist name is empty, so the video will not show it.` |
| artist, address | `The artist name and SoundCloud address are empty, so the video will not show them.` |
| all three | `The song title, artist name and SoundCloud address are empty, so the video will not show them.` |

- [ ] **Step 2: Run it.** Expected: it fails to build.
- [ ] **Step 3: Write it,** and show it in `ExportSheet.choice` under the size's description, styled as `notice` is. The Export button stays enabled.
- [ ] **Step 4: The documents.**
  - `README.md`: "Song" and "Artist" say how the names return; "SoundCloud" says the address shows with the artist name; "Name strength" goes; "The ending" loses the faint name; saving a video mentions the note. Say that songs under 36.5 s are too short for the returning names.
  - `CLAUDE.md`: this spec is the latest and wins; `NameSchedule` in the WaveCore row.
  - `docs/measurements.md`: the new drawing times, with load. Live playback and the long export have not been measured with this.
  - Replace `docs/reference-stills/7-artist-name.png` with a new still, and add `8-song-name.png`.
- [ ] **Step 5: Whole suite and `make build`.** Expected: PASS, no warnings.
- [ ] **Step 6: Export a generated 60 s song** with all the fields filled in, to a temporary folder, and look at 31, 41, 50 and 65 s: artist name, no song name, title crossing, credits.
- [ ] **Step 7: Commit.** `feat: say when a video will not carry a name`

Then the owner watches one of their own songs, exported.
