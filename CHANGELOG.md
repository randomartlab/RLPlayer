# Changelog

All notable changes to RLPlayer. Versions follow `MAJOR.MINOR.PATCH+BUILD` (`pubspec.yaml` and `lib/src/utils/app_constants.dart` are kept in sync by `test/app_version_test.dart`).

## [1.15.0] — 2026-12-27 · build 4053

### Added
- **Artwork stage pinch-zoom** (`widgets/player/artwork_zoom.dart`, `artwork_stage.dart`): 1.0–4.0× two-finger zoom around the slot centre, one-finger pan while zoomed, outer cover↔lyrics swipe blocked while zoomed; resets when tapping the current page dot, changing page or changing work. Motion, tint and glow keep multiplying on top.
- 10 controller unit tests + 4 widget tests for zoom; on-device pinch/pinch-drag smoke test (`integration_test/artwork_pinch_device_test.dart`, synthetic pointers only).

### Changed
- Full test suite: 699 passed / 6 skipped.

## [1.14.4] — 2026-12-27 · build 4052

### Fixed
- Switching to an illustration bounced back to the cover whenever a beat triggered. The motion wrapper now always renders `Transform(key: artwork_stage_pulse)` + `ColorFiltered(key: artwork_stage_color)`; at rest both matrices are identity, so the inner `PageView` / `PageController` is never rebuilt.

## [1.14.3] — 2026-12-27 · build 4051

### Added
- **PCM-driven artwork motion** on Android: read-only PCM tee (`TeeAudioSink` / `PcmTap`) in the just_audio fork's ExoPlayer pipeline (`ForwardingAudioSink.duplicate()`, downstream buffer untouched). Covers local, network and cached streams without a second decode.
- Feature contract `AudioFeatures` + pure `BeatAnalyzer`: baseline level + new onset required; band-specific triggers (kick / snare / hat); silence and steady tones do not fire; FFT window fills before the first frame.
- `MotionDirector` with 9 primitives (heartbeat, breathing, speaker, sway, neon, ripple, spectrum resonance, 3D card, panorama) and 9 presets (weight tables); settings section to pick a preset, sensitivity and strength.
- Graceful fallback to lyric tremble when the engine reports `unsupported / offload`.

### Removed
- `SpectrumBridge.kt`, the `RECORD_AUDIO` manifest permission, and all microphone-authorisation UI. No analysis logs in release builds; PCM stays in memory only.

## [1.14.2] — 2026-12-27

### Added
- First motion prototype wired to the system Visualizer (any frame triggered a fixed tremble — not beat-driven). Superseded by the PCM approach in 1.14.3.

## [1.14.0] — 2026-12-26 · build 4048

### Added
- **Artwork stage**: cover first, then illustrations from the work folder / online pages; swipeable 4:3 slot with page dots (tappable); current lyric line overlaid on a bottom gradient (blank when there is no current line); long-press immersive.
- Larger portrait artwork (`maxWidth = screen − 24dp`, `maxHeight = 48%` screen height, ≈93% screen width in the 1440×2560 test device).
- Lyric-change damped tremble (timeline-driven; static without a current line or while paused).
- Local library file-change guard: new / removed images and audio trigger a rescan; `loadKnownImagePaths()`; gallery hot-updates in the player without interrupting playback.

### Removed
- `widgets/player/cover_lyric_line.dart` (replaced by the overlay in `ArtworkStage`).

## [1.13.1] — 2026-12-26 · build 4047

### Added
- Local directory watcher (`services/library_directory_watcher.dart`) with 300 ms debounce and stable-stat checks; periodic hash verification (`services/file_change_guard.dart`).
- Playlist create / rename / add / remove with availability flags; database migration.
- Telegram-style accent theming (`buildAccentScheme`, `widgets/theme_accent_section.dart`).
- Subtitle matching normalisation across folders and editions (`normalizeVersionTag`, content identity, numbering-shift suggestions); SFX-only guard; works without an RJ code can link subtitles manually.
- Per-track × subtitle offset persistence (`subtitle_offsets`), restore in player, save from offset sheet.

## [1.13.0] — 2026-12-20 · build 4046

### Added
- Unified theme with classic / glass navigation; full-screen and mini-player control fixes.
- Wide-screen split layout keeping selected detail and list position.
- Player falls back to loaded tracks when online metadata fails; lyric follow restored after track change; long lyrics measured against the visible area.
- 001–018 UI/UX follow-up plans (plans/001…018).

## [1.12.0] — 2026-12-19

### Added
- Unified filters and nine sort orders across library views.
- Scan compatibility: root disc no longer scanned as a root; unreadable subfolders and single bad files skipped; overlapping roots de-duplicated by `rootPath`; queued rescans.
- Local Chinese album titles take precedence over online titles.

## [1.11.9] — 2026-11-26

### Added
- Backup sources and the "network works follow selected source" toggle; account and work source decoupled; per-origin token isolation.

## [1.11.5 – 1.11.6] — 2026-11-24

### Fixed
- Unlisted / permission / parse errors no longer counted as mirror failures; real timeouts, connection errors and 5xx still fail over.
- Mirror switching keeps open online page and list; merged speed tests; stale results ignored.
- Detail refresh keeps content, scroll position and expanded folders; stale responses cannot overwrite new results.
- Local and online file trees kept alive with stable keys; nested expansion preserved.

## [1.11.4] — 2026-11-23

### Fixed
- Long Japanese filenames and characters rejected by shared storage use short storage names while the original name stays in the index.
- A failed batch no longer drags down later items; re-selecting the original ZIP repairs old tasks and retries only failed items; successful items are skipped on retry.
- Batched index commits, ZIP read prefetch, bounded memory for small nested archives.

## [1.11.3] — 2026-11-23

### Added
- Background subtitle import (foreground notification, battery-optimisation prompt, checkpoint resume from the original ZIP).
- CV from one / DLsite work page fallback; shown on cards, list and detail; filterable.

## [1.11.2] — 2026-11-23

### Added
- Shared lightweight file rows; lyric / subtitle / image / video previews; scan, subtitle library and playback share matching rules (double extensions, full-width symbols, language suffixes).
- Manual re-match in player; bounded error toasts, copyable diagnostics and last-error retention.

## [1.11.0 – 1.11.1] — 2026-11-23

### Added
- Privacy: synchronised cover blur, hideable playing title.
- Local library shows site simplified/traditional subtitle tags, local imports and matched tags.
- Search: two-column large covers and list, conditions scroll with content, rotation keeps state.
- Covers and tags: cover source collapsed into a translucent bar; stable detail header with loaded state.

## [1.10.0] — 2026-11-23

### Added
- Android all-files access guidance; large-font and landscape support for login and subtitle sheets.
- Online / local toolbars scroll with content; collapsible quick entries and single-line mini player.
- File tree depth-first ordering; subtitle tags on cards; language-edition navigation.
- Android native OkHttp connection pool, 256 MiB ranged streaming cache, system proxy; verified Range resume downloads; whole-work commit into library.

## [1.9.0] — 2026-11-22

### Added
- Account playlists with full pagination, create / edit / visibility / remove / play all.
- Five-state progress + rating + comment editing, per-account isolation, local pending retry.
- Whole-work download keeps file tree, same-name tracks, subtitles and covers; persistent queue; directed commit.
- Online and local share work code, server ID and relative path; downloaded audio preferred for playback.

## [1.8.0 – 1.8.1] — 2026-11-22

### Added
- Default online works; four-tab bottom navigation (online / local library / search / me), settings moved into Me.
- Local library scanning, RJ/BJ/VJ recognition, pending-fix, source filter and offline playback; rescans keep work and track IDs.
- Subtitle import: multi-select ZIP, multi-work ZIP, nested work ZIPs; LRC/VTT/SRT/ASS/SSA/SBV/TTML and timed TXT.
- Chunked background extraction, CRC/length/hash verification, append-only index, generation-based rebuild, resumable checkpoints.
- Unified light/dark surfaces, typography, radii and hit areas; simplified toolbars and clear work info hierarchy.

## Earlier versions (≤ 1.7.5)

See the git history before commit `098b797` (v1.7.5+62) and the GitHub Releases archive for builds up to v1.6.12.
