# 最终跨页验证记录（017 冻结后串行执行 · 2026-12-20 · QA 分线唯一 Flutter 所有者）

## 一、定向跨页测试（计划 29 文件，记录命令 23 文件）
- 原准备清单（`/tmp/rlplayer-final-crosspage-prepared.md` 第一节）列了 29 个文件；第五节保留的历史命令只有 23 个。两者相差六项（均在 `test/`）：`browse_polish_test.dart`、`browse_refresh_regression_test.dart`、`lyric_test.dart`、`playback_session_test.dart`、`download_library_test.dart`、`search_query_test.dart`。
- **历史记载：`00:24 +140: All tests passed!`，TEST_EXIT=0**；原记录写明上限 3600s、实际 31.7s。现存日志尾与 `+140` 一致，但日志没有完整列出各用例所属文件，不能据此认定历史执行的是哪组文件，也不能认证 29 个文件均已执行。
- 018 冻结后的[独立复验](018-verification.md)使用 `bash tool/review_followup.sh` 从项目根运行：清单区分历史命令的 23 项、按准备清单补回的六项，以及 `visual_design_test.dart` 等新增范围。不用新结果补证或改写这份历史记录。

## 二、字幕对齐三个定向用例（016 卡第 54 行口径）
历史命令将三个完整名称放在同一个正则中（逐字见第五节）。
- **历史记载：`00:00 +3: All tests passed!`，SUBTITLE_EXIT=0**（追加至同一日志）。018 重跑将三个用例分别执行、分别计数。

## 三、静态门
命令：`bash tool/analyze.sh --no-fatal-infos --no-pub`（timeout 600s 上限，实际 3.1s）。
- **结果：ANALYZE_EXIT=0；`181 issues found` = 0 error / 0 warning / 181 info**。
- 与早前 ~194-info 基线相比 info 数量下降（各卡落地后部分 info 随代码修正消失），**不宣称"清零 lint"**——181 条 info 仍存在，逐条清单见 /tmp/rlplayer-final-analyze.log。

## 四、日志
- `/tmp/rlplayer-final-crosspage.log`（当时的 expanded 输出；末尾保留 `+140` 与字幕 `+3`，不能用作完整文件清单）
- `/tmp/rlplayer-final-analyze.log`（当时的 analyzer 输出）

## 五、历史记录中的命令（逐字，不作复现凭据）
```
cd kiko_local && source tool/dev-env.sh && set -o pipefail
timeout 3600 flutter test --no-pub test/adaptive_browse_test.dart test/app_version_test.dart test/artwork_first_frame_test.dart test/audio_immersive_test.dart test/cover_fallback_test.dart test/cover_scroll_regression_test.dart test/compact_playback_transition_test.dart test/file_browser_diagnostics_test.dart test/hotfix_layout_test.dart test/local_file_tree_deep_browse_test.dart test/lyric_follow_test.dart test/lyric_style_test.dart test/main_folder_identify_test.dart test/motion_behavior_test.dart test/my_groups_test.dart test/main_bottom_navigation_bar_test.dart test/online_tree_browse_test.dart test/playback_action_icon_test.dart test/playback_helpers_test.dart test/privacy_mode_test.dart test/search_actions_test.dart test/tree_and_editions_test.dart test/work_detail_lifecycle_test.dart --reporter expanded &> /tmp/rlplayer-final-crosspage.log
timeout 600 flutter test --no-pub test/subtitle_overlay_alignment_test.dart --name '^(complete work sequence aligns translated titles and codec copies automatically|partial, shifted, duplicate, different-disc and different-edit sequences cannot guess|exact title beats numbered fallback; differing track numbers never fuzzy-match)$' --reporter expanded &>> /tmp/rlplayer-final-crosspage.log
timeout 600 bash tool/analyze.sh --no-fatal-infos --no-pub &> /tmp/rlplayer-final-analyze.log
```

## 六、关联证据
- 设备烟测：device-smoke.md + assets/（模拟器组件级，非真实应用）
- 发布预检：release-review.md（1.12.0+4045 清单/既有包证书相符；本地交付目录未发现 1.13.0+4046 占用，远端/其他分支未核对；未构建）
- 016 profile：lyric-016-*.json/jsonl + lyric-profile/（归档快照）

## 七、边界
- 源码冻结未动；无 APK/签名/安装/版本/远端动作。
- 模拟器烟测仍为组件级合成证据；TalkBack/真机系统设置未覆盖（见 device-smoke.md 限制）。
