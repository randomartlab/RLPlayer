# Changelog

All notable changes to RLPlayer. Versions follow `MAJOR.MINOR.PATCH+BUILD` (`pubspec.yaml` and `lib/src/utils/app_constants.dart` are kept in sync by `test/app_version_test.dart`).

## [1.18.0] — 2026-12-29 · build 4056

### Added
- **ZipVoice 兜底后端（F06）**：`tts_backend.dart` 新增 `ZipVoiceBackend`（默认 `http://127.0.0.1:8766`，`GET /health`、`POST /tts`，JSON 携带 `text` / `ref_text` / `language` / `ref_audio_wav_base64`）。能力位新增 `referenceText`；缺参考文本或参考音直接报错，不静默回落。设置页可选 ZipVoice 并填写服务地址。
- **参考音高级处理（F12/F13）**：`services/ref_audio_processor.dart` 纯 Dart WAV(PCM16) 处理器：谱减降噪（低能量帧噪声估计 + 谱底 0.10）与首尾静音裁剪（20ms 帧、相对峰值 2% 阈值、两端各留 1 帧余量、中间停顿原样保留）；两项默认关闭。设置页在 ZipVoice 下可填参考音绝对路径与逐字参考文本、切换开关、点「处理并生成试听文件」输出时长变化与试听 WAV 路径。
- **配音语言（F14）**：ZipVoice 下提供下拉选择（自动（推荐）/ 中文 / 英文 / 日文），随请求发送并持久化；VoiceBag 下显示「当前后端不支持语种选择」。
- `TtsSynthesisOptions`：后端合成接口的可选参数（参考文本、预处理后参考音、语种）；`TtsService` 在参考音/语种变化时清空语音缓存。
- `test/v118_tts_test.dart`：18 例覆盖 WAV 解析拒绝、裁剪保中间停顿、全静音不裁空、降噪底噪下降且朗读段保留、立体声、ZipVoice 请求体/错误体/探测、设置持久化与回落、服务读取参考音文件与 VoiceBag 不读参考音。

### Still not done（需外部条件）
- Pokka Mini 端侧（F03/F04/F07–F09）：缺端侧推理引擎（NDK + Rust 链）与约 145MB 模型资产，未随包提供。
- VoiceBag 真实联调、Android 真机与 macOS 实际播放：本机 adb 无设备、未安装 VoiceBag，仅用假适配器单测验证协议与状态机。
- v1.18+ 候选（标签雷达、RAR/7z 字幕、夜间响度、系统级 DSP）本轮未开工。

### Verified
- `dart analyze lib test` 0 error / 0 warning；`flutter test --no-pub` 770 通过 / 6 跳过 / 0 失败。

## [1.17.0] — 2026-12-29 · build 4055

### Added
- **均衡器**（设置 → 均衡器，Android 生效）：`services/equalizer.dart` + `screens/equalizer_screen.dart`。十段 −12…+12 dB 推子、四套出厂预设（直通 / 贴耳温润 / 深度助眠 / 清晰人声）、最多 30 条自定义预设（名称裁到 24 字、增益夹紧后持久化到 SharedPreferences）；按设备真实频段做对数频率线性插值写入 `AndroidEqualizer`；桌面/其他平台显示「当前平台不支持」。
- **声音书签（拾遗胶囊）**：`services/bookmark_store.dart` + 播放页右上角书签按钮。在当前位置打点并写备注（≤80 字），最多 500 条，按位置排序；点书签跳转到该位置，可删除；数据存应用数据目录 `sound_bookmarks.json`。
- **本地收听统计**：`services/listening_stats.dart` + `screens/listening_stats_screen.dart`。播放中按小时累计听音时长（相邻位置事件正增量、单次钳 ≤2 s，seek/换曲不计）；统计页显示累计时长、今日、听过的作品数、连续天数（每日 ≥1 分钟）与周一..周日 × 24 小时热力图；可清空；只存本机 `listening_stats.json`，不上传。
- **屏蔽名单**：`services/blocklist.dart` + `screens/blocklist_screen.dart`。按作品（RJ 号或标题）或作者（社团 / CV）屏蔽，本地列表、筛选结果与相关推荐会隐藏命中条目（`LibraryProvider.visibleWorks/relatedWorks`），不删除文件、不阻止直接打开。
- `test/equalizer_v117_test.dart`：21 例覆盖均衡器预设/插值/夹紧/上限、书签增删排序持久化与损坏恢复、统计聚合/热力图/连续天数/落盘、屏蔽名单键与过滤。

### Changed
- 在线播放会话的归属键改为按主机区分（`online:<host>`），不同在线源之间不再共用断点/会话记录；本地仍共用 `local`。
- 版本升至 `1.17.0+4055`（`pubspec.yaml` 与 `app_constants.dart` 同步）。

### Verified / 未验证
- `dart analyze lib test` 0 error / 0 warning；`flutter test --no-pub` 752 通过 / 6 跳过 / 0 失败。
- macOS release 包随本版一起发布（`flutter build macos --release` + `tool/sign-macos.sh`）。
- 未真机验证：Android 真机上的均衡器听感、macOS 端实际启动/播放/均衡器（macOS 不应用均衡器）、书签与统计在真机上的长期累计。

## [1.16.0] — 2026-12-29 · build 4054

### Added
- **中文配音（TTS）v1**：新设置子页「中文配音（TTS）」（`screens/tts_settings_screen.dart`）+ `services/tts_backend.dart` / `tts_settings.dart` / `tts_service.dart`。唯一启用后端 VoiceBag 本机 HTTP（`GET /health` 探测、`POST /tts` 取 WAV）；Pokka Mini 与 ZipVoice 仅作未启用占位。原声压低滑杆 0–100%（默认 90%），经播放内核第四个乘子 `duckFactor` 生效，只在配音出声时压低，关闭/失败立即还原。
- 播放页控制行新增配音开关（`ttsEnabled` / `ttsSpeaking`）与 A–B 循环按钮：点按依次设 A → 设 B（间隔 ≥0.5 s 才生效）→ 清除，长按清除；播到 B 点回到 A 点。
- 续播询问：恢复上次会话后弹「继续上次播放？」（从头播放 / 继续听），仅在位置 ≥5 s 且距结尾 ≥5 s 时出现；设置「启动时询问续播」可关。
- 锁屏伪装扩展：自定义伪装艺术家 / 专辑（留空时隐去艺术家），隐私设置页新增「一键恢复默认伪装」。
- 封面网络缓存容量上限与保留期（默认 200 MB / 30 天，0 = 不限），设置页可立即清理（先删过期再按最旧删到不超上限）。
- 单机备份 `.rlplayer`：`RLPB1` 魔数 + SHA-256 + gzip(JSON)，导出/导入 SharedPreferences；token/secret/password/cookie/credential/auth 类键一律不导出不导入。设置页「数据与历史」提供导出/导入入口。
- `test/tts_v116_test.dart`：TTS 设置/后端（正常、非 2xx、JSON 错体、空音频、连接异常）、备份编解码（魔数/摘要/版本/凭据过滤）、缓存清理、隐私伪装覆盖逻辑共 32 例。

### Changed
- 版本升至 `1.16.0+4054`（`pubspec.yaml` 与 `app_constants.dart` 同步）。
- 更新现有 widget 测试假件补齐 v1.16 新增的音频接口默认值。

### Notes / 未验证
- VoiceBag 的 HTTP 契约按 `plans/019` 设计实现，**尚未**与真实 VoiceBag App 真机联调；A–B 循环、ducking、续播询问只经单测/静态检查，未做真机听感验证。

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
