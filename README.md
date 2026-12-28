# GMusic

An iOS music player built around word-by-word and syllable-by-syllable lyrics. iOS 18 or later, with Liquid Glass on iOS 26.

## Status

It builds with Xcode 26. Tests cover the lyrics engine, the audio engine (rendered to memory on a Mac) and overlap timing. The app itself has not been tested on a device yet.

| Works in code | Not built yet |
| --- | --- |
| Local songs, lock screen controls, AirPlay, equalizer, section looping, AutoMix, surround | Community server, comments, profiles |
| Silent music video behind the lyrics, following the song | Moving playlists out of GMusic |
| Lyrics with letter wave, glow, lift, bold and glass styles | Vocal separation before AI listening |
| TTML, LRC, enhanced LRC, SRT, VTT and text import | Widgets, Live Activities, CarPlay |
| Paxsenix, Unison, LRC.RED, Better Lyrics, LRCLIB, Musixmatch (own key), NetEase (off by default) | Waveform, drag editing |
| Lyrics Studio; AI lyrics on the phone, from your own words if you have them, one song or a playlist | Themes and plugins |
| Genius meanings and credits (own token) | |
| Playlist transfer in from Spotify, Apple Music, YouTube, CSV, M3U and text | |
| Albums, EPs, playlists, song details, music packages | |
| Animated artwork, music video upscaling (iOS 26) | |

AutoMix is written for this app and follows the approach of [automix-engine](https://github.com/VertexSelection/automix-engine). Surround uses Apple's spatial audio, not Cavern or Resonance Audio.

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

## Third-party code

AI lyrics use [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) (MIT) and OpenAI Whisper models, which the app downloads when you first use the feature.
