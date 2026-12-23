# Wind-blown waves and closing credits: design

Date: 2026-12-23. Status: approved. Builds on `2026-12-23-live-waveform-and-note-columns-design.md`; where they
disagree, this wins.

Points marked **[call]** were proposed by the designer and approved as part of the whole, or are details left to them.

## Intent

The owner likes the live waveform, and wants its movement smoother and lingering: earlier waves should look as if the
wind takes them away into the horizon. The video ends by fading to black, and should close with who made the music and
where to find it.

## Goals: waves

- A "Waves" setting from 1 to 10, starting at 10: the wave of the current sound, and up to 9 earlier ones.
- The front wave follows the sound on every frame, as now.
- Each earlier wave keeps the shape it had when it was let go. It drifts left with the clouds, sinks towards the horizon,
  shrinks and narrows with distance, is ruffled and softened by the wind, and fades to nothing as it gets there.
- Its movement is smooth: it never jumps, and its shape never changes.
- With 10 waves, one is let go every 0.1 s and lasts 0.9 s. With fewer, each lasts as long, and they are let go further
  apart. **[call]**
- The reflections do the same, meeting them at the horizon.
- Waves let go in silence do not show, so silence is still one calm line. **[call]**

## Goals: credits

- New settings: album name and SoundCloud address. The album is filled in from the file's tag if it has one. Otherwise
  both keep what was last typed; another song's tag is never kept.
- Song name, artist, album and address, in that order, centred, in the chosen font. The song name is largest, unless it is
  so long (about 55 letters) that it must be made smaller to fit. **[call]**
- The address shows without `https://`, `www.`, a closing slash, or what follows a `?`. **[call]**
- An empty field leaves out its line, and the rest close up.
- The video runs 8 s past the music. 0-3 s: the picture fades to black while the credits fade in. 3-7 s: the credits
  stay. 7-8 s: they fade out.
- With all four empty, it ends as it did: 3 s, and no credits.
- Live playback and the exported video both show them.
- The faint artist name on the water goes over the song's last second, so that it is gone before the credits come: the
  two would overlap. **[call]**

## Non-goals

- A clickable link: a video cannot hold one. Credits in other layouts. Choosing how long the credits last.

## Anti-goals

- Earlier waves that flicker, jump, or pile up into a tangle. Credits that overlap the picture's own lettering.

## Constraints

- Deterministic from the frame number, and right after a scrub. Live and export give the same pictures.
- Drawing stays within its limits: 6 ms at 1080p and 20 ms at 4K.
- Everything set by the user but the song title is remembered. British English.

## Approaches

| Approach | Trade-off |
|---|---|
| **A wave let go every 0.1 s (chosen)** | Seen to drift for about a second; not literally the last 9 frames |
| The last 9 frames | Gone in 0.15 s, too fast to see any drift |
| Waves always 3 frames apart, as now | Each line's shape changes on every frame, so nothing seems to move away |
| **8 s ending with credits, 3 s without (chosen)** | Time to read four lines; the video is a little longer |
| Credits within the present 3 s | They would be gone before they could be read |

## Checking it

- The same earlier wave has the same shape from frame to frame, and an age that only grows.
- There are as many waves as the setting says once the song is under way, and each is gone when it reaches the horizon.
- The credits' level at 0, 3, 5, 7 and 8 s; the length of the video with and without credits; lines that close up.
- Stills and a clip looked at by eye. The owner watches one of their own songs.
