# GMusic

An iOS music player built around word-by-word and syllable-by-syllable lyrics. iOS 18 or later, with Liquid Glass on iOS 26.

## Status

This code was written without access to Apple's compiler. It has passed a syntax check only: it has not been compiled, run, or tested on a device. Expect to fix some build errors first.

| Works in code | Not built yet |
| --- | --- |
| Local songs, lock screen controls, AirPlay | Community server, comments, profiles |
| Silent music video behind the lyrics, following the song | Playlist transfer |
| Animated art in the header or at the side | Equalizer, visualizers |
| TTML, LRC, enhanced LRC, SRT, VTT and text import | AI timing (Lyricarr server) |
| Unison and LRCLIB, source order, switching versions | Widgets, Live Activities, CarPlay |
| Lyrics Studio: tap to time, preview, checks, export | Waveform, drag editing |
| Apple Music search and playback | Themes and plugins |

## Build and install from Windows

1. Every push to this repository builds the app on GitHub's Macs.
2. To build by hand, open the Actions tab, choose Build GMusic and press Run workflow.
3. Open the Actions tab. A green tick means it built; download `GMusic-ipa` at the bottom of the run and unzip it to get `GMusic.ipa`. A red cross means errors: open the run and copy the list on its summary page.
4. Install `GMusic.ipa` on your iPhone with a sideloading tool for Windows and your own Apple account.

With a free Apple account the app stops opening after 7 days until you install or refresh it again. Your songs and lyrics stay if you install over the old copy. Apple Music search needs a paid developer account; everything else works without one.

With a Mac and Xcode 26: `brew install xcodegen && xcodegen generate && open GMusic.xcodeproj`.

## Layout

- `LyricsKit`: parsing, writing, matching, sources, tap-to-time logic, and which video may play behind which music. It has no UI and has its own tests.
- `App/Playback`: the player. The song is the clock and the video follows it.
- `App/Lyrics`: the lyrics screen and source switching.
- `App/Studio`, `App/Library`, `App/AppleMusic`, `App/Settings`: one folder per area.

To add a lyric source, conform to `LyricsProvider` and add it to `LyricsController.available`.
