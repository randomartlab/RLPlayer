# 发布审查记录（只读预检 · 2026-12-20 · 未执行版本/构建/签名/安装/远端动作）

依据 `plans/RELEASE.md`。本页仅记录**已实际执行的原始核对结果**；出包指令到达前的决策仍以 RELEASE.md 为唯一维护点。

## 1. 仓库当前值（工作区读数）
| 项 | 观察值 | 来源 |
|---|---|---|
| pubspec name/version | `kiko_local` / `1.12.0+4045` | `grep -E "version\|name" kiko_local/pubspec.yaml` |
| kAppVersion | `1.12.0`（无 +构建号 ✓） | `lib/src/utils/app_constants.dart` |
| applicationId | `dev.rlplayer.app` | `android/app/build.gradle.kts`（Gradle 读 Flutter 版本，无独立版本常量 ✓） |
| 本轮预定号 | `1.13.0+4046`（**未写入源码**，仍为预定） | plans/README.md 摘要 |

## 2. 现有最新正式包（本地交付目录实测）
文件：`RLPlayer-v1.12.0-arm64-release.apk`（父目录；其余为 v1.11.x/更早 → **未发现更新版本**，本轮预定号未被占用）。

命令（build-tools 37.0.0）与原始观察：
```
aapt dump badging → package: name='dev.rlplayer.app' versionCode='4045' versionName='1.12.0'
                    native-code: 'arm64-v8a' 'armeabi-v7a' 'x86_64'
unzip -Z1 | grep lib/(libapp|libflutter).so → 仅 lib/arm64-v8a/ 两项
apksigner verify --print-certs → V2 cert SHA-256 f106d8c6d6708df6af4fdbd5126fc848a4f1923bc509251d5d6d79def6a1c606
                                  (DN CN=RLPlayer, OU=RandomArtLab, O=randomartlab)
```
- 基线对照：源 1.12.0+4045 / kAppVersion 1.12.0 ↔ 现有正式包 4045 / 1.12.0 **逐字一致**；包证书摘要与 RELEASE.md 记录一致 → 该既有基线包的证书与记录相符。不存在候选包，因此不对任何候选作连续性声明。
- ABI 提示：badging 声明 3 ABI，实际 `.so` 仅 arm64-v8a → 出包后继续按「实际 .so 目录」判定，不以 native-code 行宣称多 ABI。
- APK 文件摘要（sha256）：先前原始核对未读取 shasum，本页**不提供**该值；正式出包时按 RELEASE.md 第 4/5 步读取并比对。

## 3. 未做/未宣称
- 未 bump 版本、未构建/签名/安装/运行、无远端或凭证检查（`key.properties` 未读取）。
- 未宣称：pin 一致性（设备烟测夹具 lock 与仓库 lock 存在 `vm_service 15.4.0 vs 15.3.0`、`sdks.flutter` 约束差异，见 device-smoke.md）、候选包验证、数据保留升级演练——均待正式出包流程。
- 016（core）与 017 未纳入本页；最终状态以各卡与 README 总表同步为准。
