# CLAUDE.md

Wavelight: a native Mac app (Swift, Metal, AVFoundation; macOS 15+, arm64 only) that loads a finished song, shows the
"Night sea" picture moving with it, and exports it as video. It is for its owner alone: unsandboxed, ad-hoc signed.

- Spec: `docs/superpowers/specs/2026-12-22-wavelight-design.md`
- Later spec: `docs/superpowers/specs/2026-12-23-live-waveform-and-note-columns-design.md`. It changes sections 5, 7 and
  10; where they disagree, it wins, over the mockup too.
- Later spec: `docs/superpowers/specs/2026-12-23-blown-waves-and-credits-design.md` (earlier waves blown into the
  horizon, closing credits). It wins over both of those.
- Latest spec: `docs/superpowers/specs/2026-12-24-recurring-names-design.md` (the artist and song names returning
  through the song; its two mockups are in `reference/`). It wins over all of these, the night sea mockup included.
- Approved mockup: `docs/superpowers/specs/reference/night-sea-mockup.html` (very long base64 lines near the top; skip
  lines over 5000 characters when reading it)
- Measurements: `docs/measurements.md`

## Commands

```sh
swift test --package-path WaveKit      # all tests (also: make test); must pass with no warnings
make build                             # XcodeGen, then a release build of the app into build/
make run                               # build and open
make install                           # build and put in /Applications; APPLICATIONS=<folder> for elsewhere
make icon                              # redraw the icon (scripts/make-icon.swift); commit the images
swift run --package-path WaveKit -c release wave-preview <song> <out.mp4>   # see what the analysis hears

# Speed tests, release only
WAVELIGHT_SPEED_TESTS=1 swift test --package-path WaveKit -c release -Xswiftc -enable-testing
# 60-minute export: about 20 minutes, 10 GB free
WAVELIGHT_SPEED_TESTS=1 WAVELIGHT_LONG_EXPORT_MINUTES=60 swift test --package-path WaveKit -c release \
    -Xswiftc -enable-testing --filter exportsALongSong
scripts/measure-live.sh <temporary folder>   # late frames in the real app, 5 minutes, silent; leave its window in front
```

`Wavelight.xcodeproj` is generated from `project.yml` and is not committed. The app layer has no automated tests.

## Structure

| Where | What | Rule |
|---|---|---|
| `WaveKit/Sources/WaveCore` | score, settings, `SceneDirector` (what each frame shows), title timing, `NameSchedule` (when and where the names return), lightning limit | imports Foundation only |
| `WaveKit/Sources/WaveAnalysis` | `SongFile`/`SongReader` (decoding), `SongAnalyser`, hit, drum and note finding | never imports Metal |
| `WaveKit/Sources/WaveScene` | ink simulation, `SceneRenderer`, lettering, shaders, fonts | never imports AVFoundation |
| `WaveKit/Sources/WavePlayers` | `LivePlayer`, `EngineOutput`, `Exporter`, `VideoWriter`, `AppModel` (the app's rules) | no SwiftUI |
| `WaveKit/Sources/WaveTestSupport` | generated songs with known notes and hits | for tests |
| `WaveKit/Sources/wave-preview` | command-line preview | |
| `App/` | SwiftUI window, Metal view, menus, asset catalogue with the icon | keep thin: logic goes in `AppModel` |
| `scripts/` | icon drawing, installing (`make install`), live speed measurement | the icon images are drawn, not edited by hand |

## How the parts fit

`SongFile` → `SongAnalyser` → `Score` → `SceneDirector` (with `SceneSettings`) → `FrameState` per frame →
`SceneRenderer` (which steps `FluidSimulation`) → a texture. `LivePlayer` and `Exporter` both drive that same
renderer: live asks `player.frameToShow()` from a display link and calls `move(to:)`; export calls `advance(to:)`
for every frame and hands the pixels to `VideoWriter`. `AppModel` owns which song is open and what may be done.

Shaders are bundled as text and compiled at launch with `makeLibrary(source:)`, so that `swift test` can run them.
Structures shared with shaders are declared on both sides; change both.

## Rules that matter

- Where the first spec and the mockup disagree about **appearance, the mockup wins**. Later specs win over both.
- **Everything is deterministic from the frame number.** Frame *n* is song time *n*/60; the simulation steps at exactly
  1/60 s. All randomness comes from `SeededRandom`. No system random or wall-clock time in WaveCore or WaveScene.
  Live and export must give the same pixels.
- **One clock:** live, the audio output is the clock and the picture follows it. Never time the picture by itself.
- If playback falls behind, skip drawing, never simulation steps.
- **Never load a whole song's audio** into memory. Read it in blocks or chunks. The one exception is `Score.waveform`,
  a 6 kHz mono copy of about 43 MB an hour.
- **Lightning flashes at most 3 times in any second** (`LightningLimiter`).
- **Tests must stay silent:** an in-memory engine, or volume 0. Tests and tools write only to temporary folders.
- No network access, no accounts. No compiler warnings. British English in all text the user sees.
- Do not weaken a test's threshold to make it pass; report it.
- Analysis thresholds are tuned on generated sound only. No real finished mix has been tried.

## Models

Opus only for planning, Sonnet for all other work, never Fable. Pass the model explicitly to every subagent.
