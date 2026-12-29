# GMusic

An iOS music player built around word-by-word and syllable-by-syllable lyrics. iOS 18 or later, with Liquid Glass on iOS 26.

## Status

It builds with Xcode 26. Tests cover the lyrics engine, the audio engine (rendered to memory on a Mac) and overlap timing. The app itself has not been tested on a device yet.

| Works in code | Not built, and why |
| --- | --- |
| Songs, lock screen controls, AirPlay, section looping, AutoMix | Community server, comments, profiles |
| Central equalizer with boost and saved presets, for songs and music video sound | Equalizer for YouTube: YouTube's developer rules forbid changing a video's sound |
| Dolby Atmos files, rendered by iOS; virtual surround for the rest | Turning stereo into real Atmos: needs Dolby's paid encoder |
| Vocal separation on the phone with Demucs, feeding the AI lyrics | Moving playlists out of GMusic |
| Remastering to match a reference song, with the original kept | A CarPlay app (see below) |
| Lyrics with letter wave, glow, lift, bold and glass styles, saved for offline | Waveform, drag editing, themes, plugins |
| Paxsenix, Unison, LRC.RED, Better Lyrics, LRCLIB, lrcmux, Musixmatch (own key), NetEase (off by default), your own Lyrica server | |
| Lyrics Studio; AI lyrics, from your own words if you have them, one song or a playlist | |
| Home and Lock Screen widgets, synced lyrics widget, Live Activity, Control Center button | |
| Genius meanings and credits (own token), transfers in, albums, packages, animated artwork, video upscaling | |

### CarPlay

A GMusic app in CarPlay is **not possible with a free Apple certificate**. Apple must approve every CarPlay app, and only paid developer accounts can ask. With iOS 26 or later you can still use GMusic's widgets there: Settings > General > CarPlay > your car > Widgets. The Live Activity shows up in CarPlay by itself.

### Installing with widgets

In Sideloadly, keep the app's extensions (do not tick any option that removes them). The app and its widgets use two App IDs. Settings in GMusic shows whether the widgets are connected.

### Lyrica

[Lyrica](https://github.com/Wilooper/Lyrica) runs on your PC: install Python 3.12, download the project, run `pip install -r requirements.txt` and `python run.py`, and let it through the Windows firewall on private networks. Then enter your PC's address and `:9999` in GMusic's settings.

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
- `Shared`, `Widgets`: the widget extension and what it shares with the app.
- `Models`: converts Demucs to Core ML during the build.
- `App/Studio`, `App/Library`, `App/AppleMusic`, `App/Settings`: one folder per area.

To add a lyric source, conform to `LyricsProvider` and add it to `LyricsController.available`.

## Third-party code

AI lyrics use [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) (MIT) and OpenAI Whisper models, which the app downloads when you first use the feature.

Vocal separation uses [Demucs v4](https://github.com/adefossez/demucs) (MIT), converted to Core ML. Remastering follows the idea of [Matchering](https://github.com/sergree/matchering) but is separate code, because Matchering is under the GPL. AutoMix follows the approach of [automix-engine](https://github.com/VertexSelection/automix-engine).
