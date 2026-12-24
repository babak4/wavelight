# Wavelight

Wavelight is a Mac app that makes a picture for a finished song. It listens to the whole song, then shows it as a
night sea: notes fall into the water as drops of coloured ink, the bass drum is lightning, other drums are pale
ripples, the waves of light on the horizon are the song's own waveform, and the song's title sails above them. It ends
with credits: what the song is, and where to hear it. You can watch it while the song plays, and save it as a video for
YouTube.

Everything happens on your Mac. Nothing is sent anywhere.

## What you need

- A Mac with Apple silicon (M1 or later), running macOS 15 or later.
- Xcode 16 or later, free from the App Store. It is a large download. It has been built and tried with Xcode 27.2.
- [Homebrew](https://brew.sh), and with it XcodeGen.

## Setting up, once

1. Install Xcode, then open it once: agree to the licence and let it finish installing what it asks for. You can quit
   it after that.
2. Check that Terminal uses that Xcode:

       xcode-select -p

   It should print a path inside `Xcode.app`. If it prints one ending in `CommandLineTools`, run
   `sudo xcode-select --switch /Applications/Xcode.app`.
3. Install Homebrew by following [brew.sh](https://brew.sh), including the last steps it prints. Then:

       brew install xcodegen

4. Get the code:

       git clone https://github.com/babak4/wavelight.git
       cd wavelight

The `make` commands below are all run in Terminal, in that `wavelight` folder.

## Running it

To build the app and open it:

    make run

## Installing it

To put Wavelight in your Applications folder:

    make install

Then open it like any other app: from Applications, from Spotlight (⌘Space, then type its name), or from Launchpad
(called Apps on macOS 26). The installed app does not need the `wavelight` folder to run.

If you cannot write to `/Applications`, install it for yourself only, or name any other folder:

    make install APPLICATIONS="$HOME/Applications"

It is signed only for the Mac that built it, so to use it on another Mac, build it there.

## Updating it

Quit Wavelight, then:

    git pull
    make install

(With `APPLICATIONS=…` again, if you used it.) Your settings are kept. `make install` replaces the older copy, and
will not do so while that copy is open.

## Removing it

Quit Wavelight and drag it from Applications to the Bin. To forget its settings and list of recent songs too, run
`defaults delete local.wavelight.app`. You can then delete the `wavelight` folder. Your songs and saved videos are
left where they are.

## Other commands

- `make build` builds the app into `build/` without opening it.
- `make test` runs the tests.
- `make icon` redraws the app icon, from `scripts/make-icon.swift`.

## Opening a song

Drag a song onto the window, or choose **File > Open…** (⌘O) or **File > Open recent**. You can also use **Open With**
in the Finder. Wavelight opens MP3, WAV, AIFF and M4A files.

It first listens to the whole song, which takes a few seconds (about half a minute for an hour of music). Then press
play.

| To | Do this |
|---|---|
| Play or pause | Space |
| Go back or forward 5 seconds | ← or → |
| Move anywhere in the song | Drag the position slider |
| Change the volume | The volume slider, or ⌘↑ and ⌘↓ |
| Fill the screen | ⌃⌘F. The controls hide until you move the mouse |

The volume only changes what you hear. A saved video always has the song at its own level.

The screen does not dim or sleep by itself while a song is playing.

If you bounce the mix again over the same file while it is open, Wavelight notices when you next press play or
Export. It listens to the song again first, keeping your settings and any title or album you typed; then press play or
Export once more.

## What you see

- **The horizon:** the brightest line is the sound you are hearing, the 40 milliseconds around that moment. Its height
  is measured against the loud parts of the whole song, so loud passages make tall waves, quiet ones small waves and
  silence a calm line. The waves are drawn at twice that measure, so that they stand clear, and the very tallest are
  flattened towards a limit. The water reflects them.
- **The earlier waves:** the wind takes them away. Each keeps the shape it had when it was let go, drifts left with the
  clouds, and sinks towards the horizon, getting smaller, softer and fainter until it is gone, 0.9 seconds later. With
  10 waves, one is let go every tenth of a second. One let go in silence does not show.
- **The notes:** each note has its own place across the water, low notes on the left and high on the right, each with
  its own colour. The places are equally wide and between them fill the water, so they are not spaced as the notes are
  on a keyboard. A note that the song hardly uses shares the place of the nearest one that it does.
- **The title:** it glides above the waves and rises slightly when the song is loud.
- **The returning names:** so that a copy of your video still says whose it is, your name and the song's keep coming
  back: yours dark in the sky, lit from behind by shafts of light, and the song's in pale letters lying flat under the
  water. Each comes near the middle, at a slightly different place each time, shows in full for 5 seconds and goes
  again. A name misses its turn, without moving the later ones, if the title is crossing then or if the song would end
  before it had gone. A song shorter than 36.5 seconds is too short for either to return; the song's name needs 46.5
  seconds, and in songs of 60 to 65.5 seconds the title's second crossing takes its only turn.

## The settings

They are beside the picture, and you see each change straight away.

- **Song:** the song's title. Wavelight takes it from the file's tags, or else its name (WAV files usually give the
  name). It crosses the picture about 3 seconds in and, in songs of a minute or more, again near the end. It also
  returns under the water, 39 seconds in and every 29 seconds after that. It is in the credits too. Leave it empty for
  no title.
- **Artist:** your name. It returns in the sky, 29 seconds in and every 19 seconds after that, and is in the credits.
  Leave it empty for no name.
- **Album:** for the credits. Wavelight takes it from the file's tags; if the file has none, it is what you last typed.
- **SoundCloud:** your address, such as `soundcloud.com/your-name`. It shows in smaller letters under your name each
  time that returns (on its own if there is no name), and in the credits. You can paste it whole: it is shown without
  `https://`, `www.`, a closing slash, or anything from a `?` on.
- **Font:** used for all the lettering. Four fonts come with the app, and any font on your Mac can be chosen.
- **Ink lingers:** how long a drop stays before it fades, from 0.3 to 4 seconds. Short suits busy songs; long suits
  slow ones.
- **Waves:** how many waves there can be on the horizon at once, from 1 to 10: the one you are hearing, and up to nine
  earlier ones. With 1, there are no earlier ones.
- **Note detail:** low shows only the clearest notes; high shows quieter ones too. Try this first if the picture
  seems too busy or too empty. The water is shared out among the notes shown, so moving it may also move the notes to
  other places.

Everything except the title is remembered for next time. For the album, that is what you last typed, never a file's own
tag.

## The ending

The song's title, your name, the album and your SoundCloud address come up in the middle of the picture, one under
another, in the chosen font. An empty one is left out, and the rest close up. A title too long to fit is made smaller.

The picture runs on for 8 seconds after the song. It fades to black over the first 3 as the credits come up, they stay
for 4, and they fade out over the last one. The returning names have gone by the time the song ends, so they never
overlap the credits. With all four empty, there are no credits, and the picture fades out over 3 seconds.

## Saving a video

1. Press **Export** (⌘E).
2. Choose **1080p** or **4K**, then **Export…**, and choose where to save. If the song title, your name or your
   SoundCloud address is empty, a note here says that the video will not show it. You can still export.
3. Wait. The Mac will not go to sleep by itself meanwhile, though the screen may. You can cancel with the **Cancel**
   button (Escape does nothing, so that one key cannot lose a long export), and nothing half-made is left behind.

The video is an MP4 at 60 frames a second. It is 8 seconds longer than the song, for the credits, or 3 seconds longer
if there are none.

| Size | Time to make, roughly | Disk space for each minute of song |
|---|---|---|
| 1080p | about a third of the song's length | about 150 MB |
| 4K | a little longer than the song | up to about 450 MB |

The times are from a MacBook with an M3 chip. 1080p suits most uploads.

## Uploading to YouTube

1. On youtube.com, choose **Create**, then **Upload video**, and pick the MP4. Nothing needs converting.
2. Fill in the title and the other details as usual. A link in a video cannot be clicked, so put your SoundCloud
   address in the description too.
3. Before you make it public, watch it once YouTube has finished processing, at the highest quality. Look at the
   dark blues and the thin shapes, which video compression treats worst. Neither Wavelight's colours on YouTube nor
   its videos in QuickTime Player have been checked yet.

Lightning never flashes more than three times in a second, a common guideline for people who are sensitive to
flashing light. If your audience may be, say in the description that the video has flashes.

## Known limits

- **The listening has only been tried on made-up test sounds, never on a real finished mix.** Expect some wrong or
  missing drops. In particular:
  - a fast, hard, distorted bass drum (140 beats a minute or more) can add drops that are not there;
  - heavy reverb over a full mix adds wrong notes;
  - a short bass drum under a loud, held bass can be missed;
  - wide vibrato or detuning can be heard as many notes.
- Dragging the position slider stutters when **Ink lingers** is set long.
- Changing headphones or speakers while playing, Bluetooth delay, and waking from sleep have not been tried on real
  equipment.
- Closing the lid while a video is being made, or while a song plays, has not been tried.
- Do not bounce over a song while its video is being made: Wavelight does not check for that.
- VoiceOver and keyboard-only use have not been fully checked.
- Copy-protected songs cannot be opened. Nor can silent files, or songs shorter than a second.
- A file with more than two channels is exported with the first two only.

Measurements of speed, memory and accuracy are in [docs/measurements.md](docs/measurements.md).

## Licence

Copyright 2026 Babak Tourani. Wavelight is free for noncommercial use, under the
[PolyForm Noncommercial License 1.0.0](LICENSE). In short (the licence itself is what counts):

- You may use it, change it and share it, changed or not, for hobby projects and any other noncommercial purpose. Pass
  on the licence and its `Required Notice` line with every copy.
- You may not sell it, or use it commercially. That includes making videos with it to earn money, such as from adverts
  or to promote music you sell.

To use it commercially, ask for permission first by
[opening an issue](https://github.com/babak4/wavelight/issues).

The code can be read by anyone, but this is not an open source licence, because it does not allow commercial use.

Contributions of code are not being accepted for now. Reports of problems are welcome.

The fonts are not covered by this licence. They have their own, below.

## Fonts

The four fonts that come with Wavelight are used under the
[SIL Open Font License 1.1](https://openfontlicense.org). Each licence is in `WaveKit/Sources/WaveScene/Fonts/`.

- **Jost:** Copyright 2020 The Jost Project Authors
- **Michroma:** Copyright 2011 The Michroma Project Authors
- **Cormorant Garamond:** Copyright 2015 the Cormorant Project Authors
- **Poiret One:** Copyright 2011 The Poiret One Project Authors
