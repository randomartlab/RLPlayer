# RLPlayer

> An Android-first player & library manager for doujin voice works / ASMR. Design and protocol align with [kikoeru](https://github.com/kikoeru-project) / [kikoflu](https://github.com/kikoeru-project/kikoflu), while this project is an independent, fully-featured product built on a "local-first + account-sync" philosophy.
> Current version **v1.13.0** (versionCode 4046).
> 中文版: [README.md](README.md)

## Native macOS edition (v1.11.7)

The macOS desktop target shares the current Android business logic. It includes Finder import, Keychain storage, floating lyrics, desktop shortcuts, background playback after closing the window, and bundled audio/video decoding. See [MACOS.md](MACOS.md) for the build, installation and verification instructions.

```bash
bash tool/build-macos.sh
open dist/RLPlayer.app
```

## Playback, navigation, and file browsing improvements (v1.13.0)

- Consistent theming across classic and glass navigation, the full player, and the mini player. Fixed off-center transport icons and glass navigation labels.
- Local and online details prioritize audio tracks. The wide layout preserves the selected detail and the list position.
- Lyrics resume following when the track changes. Long lyrics lay out only the rows currently needed. Online tracks remain playable when metadata fails to load.

## Local library filters, scan resilience and preserved local titles (v1.12.0)

- Unified local-library filters and sorting across the work library, My local view, and identification screen: identification status, source folder, circle, CV, tags, liked, lyrics, subtitles, rating, age rating and sales filters; nine sort modes.
- Scanner resilience: whole-storage roots are rejected; unreadable subdirectories and individual audio/cover files are skipped without failing the whole scan; overlapping roots dedupe by rootPath and preserve existing works in skipped folders; rescans queue and failures are visible.
- Local Chinese album titles take precedence; networked titles are only used as fallback for empty or bare RJ/BJ/VJ titles, while remaining available as reference metadata.

## Stable online browsing and file trees (v1.11.5)

- Catalogue misses and auth, parsing or local-storage errors no longer count as mirror outages. Real connection failures, timeouts and 5xx responses still trigger failover.
- Official mirror failover preserves the current loaded page; speed tests share an in-flight request, and late responses cannot affect the new host's health.
- Detail refresh keeps the current tree mounted, retains scrolling and folder expansion, rejects stale results, and preserves readable content on errors.
- Local and online trees retain state across scrolling and asynchronous metadata changes. 461 tests passed; the final APK also retained both trees during repeated Android emulator scroll cycles.
- See the [diagnosis and delivery report](../docs/2026-11-24-浏览刷新与文件树稳定性/交付与验收.md).

## Subtitle import failures and fast retries (v1.11.4)

- Short physical filenames handle long Japanese names and shared-storage restrictions. Full original names remain available for display, matching and rebuilding.
- A failed file commit interrupts once, preserving prepared data; selecting the original ZIP repairs older interrupted jobs and retries failed entries.
- Durable archive receipts skip decompression and parsing of successful entries during partial retries. Database inserts are batched, ZIP reads use bounded prefetch, and small nested archives use bounded memory.
- The final APK imported 202 long-name entries and 5,000 ordinary captions on Android with zero failures. Replaying the 5,000-entry archive took about 3 seconds. Initial-import speed improvement is not established.
- 455 tests passed with 6 conditional skips; a separate production importer/reindexer test retained all 100,000 entries. See the [delivery report and measurement limits](../docs/2026-11-23-导入失败与性能热修复/交付与验收.md).

## Faster subtitle imports, background execution and local cast (v1.11.3)

- Bounded direct ZIP caption decoding, cached directories and larger durable batches. The same desktop100k fixture improved from114s to53s; completed archive replay took1.66s without caption decompression.
- User-started imports own a foreground data-sync service and notification. Switching apps continues; selecting the original ZIP resumes durable checkpoints after process termination.
- Local work cards and details show voice actors fromone or the role-labelled official DLsite product page whenone is incomplete. Existing cast survives network failures.
- Android emulator verified100k completion across app switching, explicit pause and process kill/resume; OPPO ColorOS-specific restrictions still need physical verification.

## File browsing, caption matching and diagnostics (v1.11.2)

- Local and online trees share neutral file rows; only the current audio is accented. Captions and images keep their full extensions and correct file types.
- Scanning, the subtitle index and playback share filename matching, including double extensions, full-width characters and known language suffixes. Duplicate disc names stay isolated.
- Existing indexes update only derived match keys. Playback also discovers newly added same-directory captions and offers an explicit retry.
- The complete local header remains alive across scrolling. Full error diagnostics include device details and stacks, with credential redaction and bounded error history.
- The reported OPPO Find X9 Pro / ColorOS 17 gray rectangle remains pending physical-device verification; emulator results do not establish its root cause.

## Privacy, catalogue details and search (v1.11.0)

- Privacy masking now covers browsing and notification fallback paths, with preferences restored before player startup.
- Local cards display separate station/imported/matched subtitle badges; work codes move to the top left of artwork.
- Expandable titles, two-column search covers, scroll-away controls and search state preservation across rotation.
- Edition actions are shown only after the current station returns a verified matching work.
- Expiring catalogue metadata, DLsite fallback and immediate browser updates retain local file identities and cached data during outages.

## Phone layout, file trees and proxy streaming (v1.10.0)

- Explicit Android all-files-access guidance and scan guards preserve the existing library on permission failures.
- Scrollable large-text dialogs, compact browsing controls, collapsible shortcuts and playback bar.
- Account playlist cover/list views with a persisted preference; ranked pools support filtering and sorting.
- Distinct site/local subtitle badges, verified cross-edition navigation and correctly nested file trees.
- Native Android OkHttp pooling, system proxy routing and a 256 MiB streaming span cache. Downloads validate Range responses and resource versions before appending partial files.
- Validation: 417 tests passed, 6 conditional skips, no analysis errors/warnings. A profile upgrade retained 100,005 subtitle records and both local works.
- Controlled HTTP-proxy WAV playback, seeks and full download verified; these results do not predict every VPN or remote server.

## Account and download integration (v1.9.0)

- Account playlists load all server-capped pages; newly created IDs are used directly, and additions are read back before success. Playlist editing, visibility, removal and full playback are available.
- Listening progress, stars and review text can be changed independently. Account-specific pending changes survive restart and support retry.
- Whole-work downloads preserve original folders, captions and artwork, persist the queue, validate files, and incrementally register the completed work in the local library.
- Online playback prefers matching downloaded audio. Stable work IDs and original relative paths preserve imported subtitle associations across online and local playback.

## Feature overview

### Local library
- Scans configured root folders and auto-detects **RJ/BJ/VJ codes**; reads `metadata.json` (title / circle / CV / tags)
- **Source-folder tags**: each work is attributed to its scan root (files from `folder-1` → tag `folder-1`); library filters combine view (all/identified/unidentified) × source folder × ♥ likes
- Manual RJ backfill (plain digits get `RJ` prefix), bulk backfill for unidentified works, incremental scanning
- **Automatic background metadata fetch after scan** (asmr.one, DLsite fallback) so tag/CV/circle filters work without opening every detail page; manual "refresh all metadata" also available

### Search
- Local & **all-site** modes; AND/OR toggled persistently; long-press a condition to make it an exclusion
- Conditions: keyword / RJ / tag / circle / VA, with realtime local + cloud suggestions
- **CV collaboration search**: type `VA-A×VA-B`, auto-split into AND conditions with an explicit "CV collaboration" indicator
- True pagination across sources (per-source cursor + in-memory filtering), advanced filters (rating≥/age/sales), realtime suggestions

### Playback
- just_audio engine (background playback, resume & history)
- Global **mini player**: artwork, track/work titles, play/pause, next track and a progress bar
- Full-screen player: lyrics/subtitles view (GBK/Shift-JIS subtitle decode), floating lyrics, cover art
- Stream online works or **download-and-import** (auto gains its source-folder tag)

### File tree
- Tap audio rows to play; **词/字/图/🎬 previews**: lyrics & subtitle preview (translatable), image full-screen viewer, video preview (local file or online URL via video_player)
- Subtitles auto-matched to audio by filename (online playback prefers local subtitles/lyrics when present)
- Batch filename translation (translated/original toggle)

### Accounts & cloud (kikoeru-family servers / asmr.one etc.)
- Multi-mirror host & login management (Bearer tokens; authenticated requests automatically route through a logged-in mirror)
- **Five-state work marking synced with account**: marked / listening / listened / replay / postponed + personal rating + comment via `PUT /api/review`; full protocol support incl. self-hosted kikoeru-express
- **Account playlists**: browse / create / add works (supports both `/api/playlist/get-playlists` and official `/api/playlists`)
- Favorites tab = account marks waterfall (status/rating badges, removal, five-state filter)
- Per-work comment section (asmr.one, DLsite review API fallback; per-line translation)
- Related works (local same-circle + asmr.one same-circle, 5-minute session cache)

### "Mine" (我的)
- Status (local five-state groups) / Favorites (account marks waterfall) / Likes (♥ local-only) / Library (view × source-folder filters) / History / Playlists (local + account) / Subtitle library / Downloads (active/done/all segments)
- Configurable tab visibility; settings shortcut

### Settings / Appearance
- Theme mode & palette, UI & lyric font scaling (0.7–1.4 / 0.7–2.0)
- Network metadata toggle, Wi-Fi-only, DLsite proxy & self-test, audio gain
- Data & history: refresh all metadata / clear play history
- Multiple scan roots & storage stats

## Technical notes
- Flutter (3.44.x) with just_audio, video_player, sqflite (single local DB v16: works/net_meta/work_status/local_likes/source_root…), shared_preferences, flutter_secure_storage, etc.
- Metadata/comments/marks/playlists follow the open kikoeru-express protocol; authenticated endpoints run on the logged-in mirror and restore afterwards

## Build
```bash
# Requirements: Flutter SDK + JDK17 + Android SDK
# Use mirrors if pub.dev is slow/unreachable
export PUB_HOSTED_URL=https://pub.flutter-io.cn
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
cd kiko_local && flutter pub get
# If the flutter build wrapper hangs on network pub, drive gradle directly:
cd android
./gradlew :app:assembleRelease -Ptarget-platform=android-arm64
# Output: build/app/outputs/flutter-apk/app-release.apk
```
Validation on 2026-11-24, v1.11.5: Dart analysis has 0 errors, 0 warnings and 173 info messages; 461 tests passed, 6 conditional tests skipped. See the current delivery report. The previous release's separate 100,000-subtitle import/reindex measurements remain documented in the v1.11.4 report.

## Planning docs (Chinese)
- [搜索模块迭代方案](docs/搜索模块迭代方案.md) (Search module iteration plan)
- [我的模块迭代方案](docs/我的模块迭代方案.md) ("Mine" module iteration plan)

## Credits
- [kikoeru](https://github.com/kikoeru-project) family (protocol & design inspiration)
- [kikoflu](https://github.com/kikoeru-project/kikoflu) (client interaction reference)
