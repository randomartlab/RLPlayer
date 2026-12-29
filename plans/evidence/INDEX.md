# 证据索引（plans/evidence/）

| 文件/目录 | 内容 | 来源 |
|---|---|---|
| `device-smoke.md` | 014/011 组件级模拟器烟测：身份核对、动作结果、溢出观察归因（夹具 `_transportDemo`）、限制与复现命令 | 私有烟测（emulator-5554 / RLPlayer_QA_API36，2026-12-20） |
| `assets/device-smoke-03-home-dark-200.png` | 200% 大字分组页 | 同上 |
| `assets/device-smoke-07-ime-typed-200.png` | IME 键盘 + 输入 `qa` | 同上 |
| `assets/device-smoke-12-bar-collapsed-200-dark.png` | 折叠播放条 + 夹具演示行 1px 溢出（非生产组件） | 同上 |
| [final-verification.md](final-verification.md) | 017 历史记录：准备清单 29 文件、留存命令 23 文件；保留当时 +140 / +3 和 181 info，不认证历史实际文件集合 | 017 日志与留存命令 |
| [018-verification.md](018-verification.md) · [018-regression.json](018-regression.json) · [018-analyzer-diff.json](018-analyzer-diff.json) | 018 的回归与性能报告；冻结后串行 33 文件 240 项通过，另 3 项定向字幕通过；0 error、0 warning、179 info，逐项比对无新增 | 仓库清单 `tool/review_followup.json`、执行器 `tool/review_followup.sh` |
| [018-lyric-profile.jsonl](018-lyric-profile.jsonl) | 完整应用 profile：同一 Android AVD，改前/后 × 100/1000/5000 行 × 三轮；分阶段耗时、RSS、定位误差 | 非真机发布验收 |
| [018-device.md](018-device.md) | 完整应用的 Android AVD 与 macOS 原生窗口验收证据、截图及仍待验证的范围 | 隔离应用数据与同一组合成媒体 |
| `release-review.md` | 只读发布预检：仓库 1.12.0+4045 / kAppVersion / applicationId；最新正式包 aapt/unzip/apksigner 实测（4045、arm64-only .so、证书摘要 f106d8c6… 连续）；未发现更新版本 | plans/RELEASE.md 口径 |
| `lyric-016-baseline.json` / `lyric-016-candidate.json` | 016 测量汇总（runtime/viewport/refresh/frameBudget/seeks/seed/rounds） | core 016 私有 runner results |
| `lyric-016-runs.jsonl` + `lyric-016-runs-index.json` | 36 条原始事件 verbatim（baseline/candidate × 100/1000/5000 × r1-r3），包装层仅添加 run 标识 | 同上 |
| `lyric-profile/` | 016 profile runner **归档快照**（`.dart.txt` 形式，不参与项目 analyze）：stage/run-profile/verify-pins 脚本、fixture、冻结 baseline 源 5 个 `.dart.txt`（含 whole-layout lyric_view 基线本体）、实测 ARM64 xcconfig；README 记录前置条件（macOS/Xcode/私有工作目录/唯一 org）与相对命令；**归档 ≠ 开箱可跑** | `/tmp/rlplayer-qa.P9qVSP4n` |
| [release-1.13.0/](release-1.13.0/) | 正式包构建、签名、覆盖安装与机器回归报告；`test2-visual/` 为上一测试包的界面验收截图 | 1.13.0 本地交付及 test.2 模拟器验收 |

当前状态见 [开发总表](../README.md) 与 [018 任务卡](../018-review-followup.md)。早期 001–017 的记录保留各自验证时点。
