<div align="center">

<img src="docs/assets/logo.svg" width="112" height="112" alt="RLPlayer logo">

# RLPlayer

**An open-source, native Android + macOS ASMR / doujin voice-work library and player — local-first, optionally connected to your own Kikoeru-compatible server**

**English** · [简体中文](README.md)

[![Latest release](https://img.shields.io/github/v/release/randomartlab/RLPlayer?style=flat-square&label=release&color=2f81f7)](https://github.com/randomartlab/RLPlayer/releases)
[![Android](https://img.shields.io/badge/Android-8.0%2B%20arm64-3ddc84?style=flat-square&logo=android&logoColor=white)](#platform-matrix)
[![macOS](https://img.shields.io/badge/macOS-Apple%20Silicon-000000?style=flat-square&logo=apple&logoColor=white)](#platform-matrix)
[![Flutter](https://img.shields.io/badge/Flutter-3.44.x-02569b?style=flat-square&logo=flutter&logoColor=white)](#build-from-source)

[Download](#download--install) · [Features](#feature-overview) · [Release highlights](#release-highlights) · [Build & test](#build-from-source) · [Layout](#repository-layout) · [Roadmap](#roadmap)

<img src="docs/assets/screenshots/desktop-wide.png" width="900" alt="RLPlayer on macOS: split wide-screen view with local library on the left and work details, artwork stage and transport controls on the right">

</div>

RLPlayer is a Flutter-based manager and player for ASMR / doujin voice works. On Android it organises your local audio library, lyrics and subtitles, your Kikoeru-compatible servers and downloads; on macOS the same business code runs as a native desktop client. The core idea is **local-first, account-optional**: without logging in you can index audio on your disk or SD card into a library with covers, CVs, tags, filters and search; once you log in, favourites, five-state progress, ratings, playlists and Kikoeru-compatible servers are connected.

> [!IMPORTANT]
> **Content & protocol boundaries**
> - This repository **does not contain, host or distribute any audio works, subtitles or cover art**. Online content comes from Kikoeru-compatible servers you configure and are allowed to access.
> - Screenshots in this repository use QA fixture data (placeholder covers / titles); they contain no real work content.
> - RLPlayer is not affiliated with the kikoeru projects, asmr.one, DLsite or any other third party. Protocol and site names are mentioned only to describe compatibility.

---

## Platform matrix

| Target | Architecture & OS | Playback & UI | Notes |
| --- | --- | --- | --- |
| **Android (primary)** | Android 8.0+ (API 26+), `arm64-v8a` only | just_audio (ExoPlayer / Media3 1.6.1) + audio_service background playback; classic / glass bottom navigation; artwork motion driven by decoded PCM | Current recorded release v1.15.0+4053; signed APK + SHA-256 in Releases |
| **macOS desktop** | Apple Silicon (`arm64`), bundled libmpv | Shares all business code; side navigation, wide split view, native floating lyrics, Apple Keychain, media shortcuts, playback continues after closing the window | Last packaged build v1.11.9+2044 (`tool/build-macos.sh`); features after that (artwork stage, PCM motion) were only verified on Android |

---

## Download & install

### Android

Head to the **[latest GitHub Release](https://github.com/randomartlab/RLPlayer/releases/latest)**:

- `RLPlayer-v1.15.0-arm64-release.apk` (~46.9 MB, package `dev.rlplayer.app`, signature scheme V2)
- `RLPlayer-v1.15.0-arm64-release.apk.sha256`

```bash
shasum -a 256 RLPlayer-v1.15.0-arm64-release.apk   # compare with the .sha256 file
adb install -r RLPlayer-v1.15.0-arm64-release.apk
```

- In-place upgrade from the previous version works (same signing key). On first launch Android asks for "all files access" so the app can scan the audio roots you pick.
- **Since v1.14.3 the app does not request microphone / `RECORD_AUDIO`**: artwork motion now taps decoded PCM inside the player pipeline and no longer uses the system Visualizer.
- Older builds (APKs v1.12.0 – v1.14.4, macOS zips v1.11.7 / v1.11.9) live in the archive release on [Releases](https://github.com/randomartlab/RLPlayer/releases).

### macOS

The recorded package is `dist/RLPlayer-v1.11.9-macos-arm64.zip` (not uploaded to Releases); or build from source:

```bash
bash tool/build-macos.sh
open dist/RLPlayer.app
```

macOS is an independent installation: choose local audio folders again, import subtitles and log in separately; the Android database is not read automatically. Defaults: downloads `~/Downloads/RLPlayer/`, subtitle library `~/Music/RLPlayer/Subtitles/`, app data `~/Library/Application Support/dev.rlplayer.macos/`, credentials in Keychain. See [MACOS.md](MACOS.md).

---

## Release highlights

| Version | Build | Theme | Highlights |
| --- | --- | --- | --- |
| **v1.15.0** | 4053 | Playback gestures | Two-finger pinch-zoom (1–4×) on the artwork stage (cover / illustrations) with one-finger pan while zoomed; outer cover↔lyric swipe is blocked while zoomed; page change / work change / tapping the current dot resets zoom; motion, tint and glow effects keep stacking |
| **v1.14.4** | 4052 | Motion fix | Switching to an illustration no longer bounces back to the cover when a beat hits (constant Transform + ColorFiltered wrapper so the PageView is not rebuilt) |
| **v1.14.3** | 4051 | Artwork motion (PCM) | Real PCM tee inside the decoder pipeline; Visualizer and microphone permission fully removed; 9 motion primitives, 9 built-in presets, adjustable sensitivity and strength; silence / pure tones / pads do not trigger |
| **v1.14.2** | — | First motion prototype | Connected the system Visualizer; any frame caused a tremble (not beat-driven). Replaced by the PCM approach in v1.14.3 |
| **v1.14.0** | 4048 | Artwork stage | Cover / lyrics tabs in the player; cover first + paginated illustrations + dot navigation; current lyric overlaid at the bottom; larger portrait artwork (≈93% of screen width); local file-change guard |
| **v1.13.1** | 4047 | Library & theme | File-change detection (directory watch + periodic hash check); playlist create / add / remove; Telegram-style accent theming; cross-folder / cross-version lyric normalisation; per-track subtitle offset; manual subtitle link for works without an RJ code |
| **v1.13.0** | 4046 | Visual & navigation | Unified theme, classic / glass navigation, full-screen and mini-player controls; wide split keeps selected details and scroll position; loaded tracks remain playable if online metadata fails |
| **v1.12.0** | 4045 | Local library | Unified filters and 9 sort orders; scanning compatibility fixes; local Chinese titles take precedence |
| **v1.11.x** | 4035–4043 | Stability | Subtitle import fixes & faster retry (v1.11.4), faster import + background resume (v1.11.3), file tree / lyric matching (v1.11.2), covers & tags (v1.11.1), privacy & search (v1.11.0), multi-source switching (v1.11.9) |
| **v1.8.0 – v1.10.0** | 4025–4034 | Foundations | Four-tab navigation, multi-ZIP subtitle import, account playlists & whole-work download into library, phone adaptation & proxy streaming |

Full history: [CHANGELOG.md](CHANGELOG.md).

---

## Feature overview

### Online servers & accounts (Kikoeru-compatible protocol)

- Log in to **Kikoeru-family servers / asmr.one**: Me → Settings → Servers & accounts; add backup sources, tap a row to switch, run speed tests.
- **Account and work-source are decoupled**: login uses the selected account server while work requests use the current work source; Bearer tokens are isolated per origin. Turn off "follow selected source" to pin the work source.
- Backup sources must speak the **Kikoeru API** (e.g. self-hosted kikoeru-express); asmr.one public front-end hosts are converted to their API addresses automatically.
- **Five-state review sync**: want-to-listen / listening / listened / replay / postponed + rating + comment (`PUT /api/review`).
- **Account playlists**: browse / create / add works / edit / visibility / remove / play all, compatible with both `/api/playlist/get-playlists` and `/api/playlists`.
- **Collection = account review waterfall** filterable by state; likes (♥) are a separate local track.
- Work comments (asmr.one → DLsite fallback, single-comment translation) and related works (same circle, 5-minute session cache).

### Local library

- Root-based indexing with **RJ / BJ / VJ codes** and `metadata.json` (title / circle / CV / tags).
- **Source-folder tags**: works inherit their scan root, filterable as all / recognised / unrecognised × source folder × liked.
- **Nine sort orders**: title, date added, work code, release date, duration, track count, rating, sales, review count.
- Automatic background metadata completion (asmr.one → DLsite fallback), manual RJ entry (bare numbers get the prefix), batch fix-up for unrecognised works, incremental rescans; unreadable subfolders or single bad files do not break a scan; overlapping roots are de-duplicated by `rootPath`.
- **File-change guard**: directory events + periodic hash verification; one recursive watcher per root (300 ms debounce + write stabilisation); newly dropped illustrations are picked up within seconds while playing without interrupting playback.
- Local Chinese titles win; online titles are only a fallback when the local title is empty or just a code.

### Subtitles & lyrics

- Import: **multi-select ZIPs, several works per ZIP, nested work ZIPs**; LRC / VTT / SRT / ASS / SSA / SBV / TTML and timed TXT; GBK / Shift-JIS auto-transcoding.
- Safe by construction: chunked extraction in a background isolate, CRC / length / content-hash verification, never loads a whole archive into memory; budgets 2 GiB input / 250k entries / nesting depth 8 / 8 MiB per subtitle / 4 GiB total extraction / pause below 512 MiB free space.
- Import tasks are persisted and resumable from a checkpoint; rebuilds swap candidate generations in a short transaction and keep the old index on failure.
- Shared matching rules across local / online / subtitle library: double extensions, full-width symbols, language suffixes; since v1.13.1 cross-folder and cross-edition (通常版 / 本編 / Disc / language folders) normalisation; SFX-only tracks never get subtitles; numbering-shift suggestions are shown but never auto-applied.
- Work detail shows subtitle coverage per edition (e.g. `01_WAV 6/6`) and reasons for unmatched files; works without an RJ code can link subtitles manually.
- **Subtitle offset** is stored per track × subtitle (embedded and external); manual re-match in the player without rebuilding the library.
- Player: full scrolling lyrics (current line highlighted, follow restored after track changes, long lyrics measured against the visible area), current line overlaid in artwork mode, bilingual / translation toggle.

### Player

- just_audio (Android ExoPlayer / Media3, macOS media_kit + libmpv); audio_service background playback, media buttons, resume from position, history.
- Global **mini player** (cover, track and work info, independent play / pause / next, progress); collapsible on phones.
- Full player: cover / lyrics tabs; **artwork stage** 4:3 rounded slot, cover first + swipeable illustrations + dot navigation; the current lyric is overlaid at the bottom of the stage (empty when there is no current line); long-press for immersive full screen.
- **Lyric-driven tremble**: a damped pulse on each lyric-line change (static during instrumentals, gaps and pauses).
- **PCM-driven artwork motion (Android, v1.14.3+)**: a read-only PCM tee inside the just_audio Android fork's ExoPlayer pipeline (`ForwardingAudioSink.duplicate()`; downstream buffers untouched) — covers local files, network streams and cached streams without decoding twice.
  - Detection: baseline level + new onset; silence, quiet accompaniment and sustained pads do not trigger; frequency bands (kick / snare / hat) drive different motion.
  - **Nine primitives**: heartbeat, breathing, speaker, sway, neon, ripple, spectrum resonance, 3D card, panorama; **nine presets** are weight tables; sensitivity and strength adjustable in settings.
  - Privacy: PCM lives only in an in-memory ring buffer for feature extraction; never written to disk, never uploaded, never logged; no microphone permission; analysis only runs when enabled, playing and the stage is visible.
  - Degradation: if offload yields no PCM, the app tells the user and falls back to lyric tremble.
- **Pinch-zoom the artwork stage (v1.15.0)**: 1.0–4.0×, focal-point pinch around the stage centre; one-finger pan while zoomed with outer swipe blocked; resets on current-dot tap, page change or work change; motion, tint and glow multiply on top.

### Search

- Local and **whole-site** modes; conditions stay visible, AND / OR toggle, long-press a condition to exclude it.
- Keywords / RJ code / tag / circle / voice-actor conditions with live completion for local and remote.
- **CV collaboration search**: typing `CV A × CV B` splits conditions and switches to AND, shown at the top.
- True pagination for combined whole-site queries (per-source cursors + in-memory filtering), advanced filters (rating ≥, all-ages, R18, sales), live recommendations.
- Two-column large-cover and list layouts; conditions scroll with content; rotation keeps search state.

### File tree & previews

- Tap an audio row to play; lyric / subtitle / image / video rows keep their extensions; subtitle previews (translatable), full-screen image viewer, video preview (local / online URLs).
- Subtitles auto-match audio by filename; online prefers subtitles already imported locally; batch filename translation (translated / original toggle).
- Depth-first tree expansion, main-directory shortcut, translated names, long-press menus; kept alive with stable keys against async metadata changes, nested expansion state preserved.

### Downloads & storage

- Android native OkHttp connection pool, 256 MiB ranged streaming cache, system proxy; **verified Range resume**, bounded retries, whole-work commit after completion.
- Whole-work downloads keep the file tree, same-name tracks, subtitles and covers; persistent queue; directed commit after all files verify, never overwriting other local works.
- Online playback reads downloaded audio first; imported subtitles still auto-match; online and local share work code, server ID and relative path.
- Storage statistics and cache cleanup under Me → Settings.

### Me, appearance & privacy

- Entries: states, collection, likes, local library, history, playlists (local + account), subtitle library, download manager — grouped into Listen / Works / Manage plus "all entries", with configurable tab visibility.
- **Appearance**: light / dark / system, dynamic colour (Material You), Telegram-style accent theming (pick an accent and derive the palette), UI font 0.7–1.4 and lyric font 0.7–2.0, bottom navigation classic or glass.
- **Privacy**: synchronised cover blur across browse / local / online / detail / player; hideable playing title; fixed notification cover leaking; preferences survive restarts.
- **Settings**: metadata toggle, Wi-Fi only, DLsite proxy self-check, audio gain (−12…+12 dB, Android LoudnessEnhancer chain), refresh all metadata, clear history, scan roots, storage stats.

---

## Build from source

Verified environment: Flutter 3.44.x, JDK 21, Android SDK (API 36); macOS builds need Xcode + CocoaPods.

```bash
source tool/dev-env.sh          # restore local toolchain paths without touching your shell profile
flutter pub get

# Android (arm64 release)
cd android
./gradlew :app:assembleRelease -Ptarget-platform=android-arm64
# output: build/app/outputs/flutter-apk/app-release.apk

# macOS (Apple Silicon)
bash tool/build-macos.sh        # output: dist/RLPlayer.app
```

Mirrors when pub.dev is slow: `PUB_HOSTED_URL=https://pub.flutter-io.cn`, `FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn`.

`third_party/just_audio` is a local dependency with an **RLPlayer fork** (`RLPLAYER_CHANGES.md`: Android PCM tee, macOS media_kit adaptation), referenced via `path:` in `pubspec.yaml`; do not replace it with the pub version.

```bash
flutter test --no-pub
```

Last full run recorded (v1.15.0, 2026-12-27): **699 passed / 6 skipped / 0 failed**; `dart analyze lib test` 0 errors, 0 warnings.

---

## Repository layout

```
kiko_local/
├─ lib/main.dart + lib/src/{models,providers,screens,services,widgets,utils}
├─ android/                 Android project (MainActivity.kt, SubtitleImportService.kt)
├─ macos/                   macOS Runner, Podfile, build configs
├─ third_party/just_audio   Playback plugin fork with the RLPlayer PCM tee
├─ assets/demo/             demo track and lyrics
├─ test/                    unit / widget tests
├─ integration_test/        device integration tests (real engine, gestures, migration)
├─ plans/                   iteration plans 001–018 and acceptance evidence
├─ tool/                    build / env / signing / emulator scripts
├─ docs/                    design docs, screenshots, logo assets
└─ README.md / README.en.md / CHANGELOG.md / DEVELOPMENT.md / MACOS.md
```

> Outside the repository, in the same workspace: `docs/` (external design docs and reports), `kikoflu-analysis/` (competitor reference clone), `test-evidence/` (raw device/emulator evidence), `releases/` (archived APKs). None of these are committed.

---

## Roadmap

| Priority | Direction | Status |
| --- | --- | --- |
| P0 | TTS voice-over v1: local HTTP backend (VoiceBag), original-audio ducking, player voice toggle + text source | Researched, planning |
| P1 | Competitor feature parity (Neiro-style items: PCM spectrum visualisation, sleep timer, EQ, … — see research doc) | Under research |
| P2 | On-device Pokka Mini voice spike | To evaluate |
| P3 | PCM motion on macOS (AVFoundation / libmpv callbacks); iOS port | Unscheduled |

---

## Contributing

- Bugs / ideas: open an [issue](https://github.com/randomartlab/RLPlayer/issues) with version, device, Android version and steps to reproduce.
- Code: branch `feature/*` from `main`; read the existing decisions in `plans/` and `docs/` for the module before changing it; keep `flutter test --no-pub` green.
- Use Conventional Commits. When bumping the version, update both `pubspec.yaml` and `lib/src/utils/app_constants.dart` (a test pins them together).

## Credits

- [kikoeru](https://github.com/kikoeru-project): protocol and data model inspiration.
- [kikoflu](https://github.com/kikoeru-project/kikoflu): interaction and visual reference.
- [just_audio](https://github.com/ryanheise/just_audio) / [media_kit](https://github.com/media-kit/media-kit): playback core.
- [Neiro](https://github.com/NeiroProjectX/Neiro): ASMR player competitor reference.
