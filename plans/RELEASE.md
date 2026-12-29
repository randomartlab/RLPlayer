# RLPlayer Android 版本与出包核对单

## 当前决策

|字段|本地最新正式包（已交付）|下一版预定|
|---|---|---|
|Flutter 版本|`1.13.0+4046`|未分配|
|versionName / kAppVersion|`1.13.0`|未分配|
|versionCode|`4046`|未分配|
|交付文件（项目上层目录）|`RLPlayer-v1.13.0-arm64-release.apk`|未分配|

包名 `dev.rlplayer.app`。本次对 `1.12.0+4045` 取 MINOR 加一、PATCH 归零，覆盖整批视觉改造。已完成本地交付，未上传远端。独立包名 `dev.rlplayer.app.test` 的构建号不计入正式版序列。

正式 APK SHA-256：`b05ac101060be73591f1df43af3f900f5577d9c96b1f330c7de57386d10a01a4`。签名证书 SHA-256：`f106d8c6d6708df6af4fdbd5126fc848a4f1923bc509251d5d6d79def6a1c606`，与 `1.12.0+4045` 一致。该旧包的 APK SHA-256：`e451b5e4c0b09370903f05c76381c1a150355a08ace589ea22799eaee7b31bc0`。文件摘要用于识别 APK，证书摘要用于判断签名连续性。

## 1.13.0 本地交付验收

- `bash tool/review_followup.sh`：33 个文件 243 项通过，另有 3 项定向字幕用例通过；静态分析退出码 0，0 错误、0 警告、179 条提示，按诊断身份与 018 归档相比无新增。见[机器报告](evidence/release-1.13.0/regression.json)和[诊断比对](evidence/release-1.13.0/analyzer-diff.json)。
- `flutter build apk --release --target-platform android-arm64`：签名验证通过；成品的 `libapp.so` 和 `libflutter.so` 均仅位于 `lib/arm64-v8a/`；交付副本摘要与构建产物一致。
- 在专用 Android API 36 ARM64 模拟器上，用 `adb install -r` 从旧正式版 `1.12.0+4045` 升级，未卸载、未清数据。升级后首次安装时间不变；扫描根及已入库作品、播放历史、默认字幕、暗色、玻璃导航和防社死设置仍在。同目录歌词可用，媒体会话继续以「音频」隐藏真实标题；在线列表和音频详情可打开，「关于」显示 `v1.13.0`。
- 此次是正式签名包的模拟器覆盖升级验证，不代表 Android 真机 TalkBack、预测返回、耳机或帧预算专项通过。仍待专项见 [018 设备记录](evidence/018-device.md)。

## 发版前，只由一人执行

1. 开发期间不预改版本。收到出包指令后先核对 [开发总表](README.md) 的验收记录。检查项目上层所有正式包的实际清单、项目版本、可访问的发布记录、其他分支已分配的构建号；覆盖安装设备可用时也核对其已装版本。按整数三段比较版本名，构建号独立比较。不要根据 APK 文件名、修改时间、Git HEAD 或旧构建目录判定最新版本。
2. 若仍为本页基线且目标未占用，则采用表中计划号。若有新正式版，用最新正式版重新计算 MINOR +1，构建号取所有已分配正式构建号和已装正式包最大值 +1；先同步本表和 README 摘要再改源码。目标已被其他工作占用、来源矛盾或签名不一致时停止发版，厘清归属，不覆盖旧包。恢复同一未交付批次时复用已登记的候选号，不能把工作区候选号当新正式版再次递增。
3. 一次性更新 `pubspec.yaml` 的 version 和 `lib/src/utils/app_constants.dart` 的 kAppVersion（不带 +构建号）。`android/app/build.gradle.kts` 继续读取 Flutter 版本，不另写版本常量，不用命令行覆盖版本。`test/app_version_test.dart` 只校验版本名和比较规则，不能代替成品 versionCode 检查。

## 构建和核验

从 `kiko_local/` 执行。保留现有正式签名配置，不打印密钥配置。构建允许刷新插件注册信息，不使用 `--no-pub`。任一步失败即停止，不取上次遗留的 APK。

```bash
source tool/dev-env.sh && (
  set -euo pipefail
  flutter test test/app_version_test.dart
  bash tool/analyze.sh --no-fatal-infos
  flutter build apk --release --target-platform android-arm64
  apk=build/app/outputs/flutter-apk/app-release.apk
  bt="$ANDROID_HOME/build-tools/$(ls "$ANDROID_HOME/build-tools" | sort -V | tail -1)"
  "$bt/aapt" dump badging "$apk" | grep -E '^package:|^native-code:'
  "$bt/apksigner" verify --verbose --print-certs "$apk"
  unzip -Z1 "$apk" | grep -E '^lib/.*/(libflutter|libapp)\.so$'
  shasum -a 256 "$apk"
)
```

交付前逐项比对，命令成功不代表验收完成：

- 包名、版本名、构建号必须逐字匹配本次目标；实际 code 必须大于旧包，不能把 ABI 分包偏移误当下一个构建号。签名验证通过且证书摘要与上方一致。
- ARM64 包的 `libapp.so` 与 `libflutter.so` 必须都存在于 `lib/arm64-v8a/`，并核对是否有其他架构的实际库；不能凭 aapt 的 native-code 列表宣称支持其他架构。
- 在专用测试设备用旧版准备本地库、播放历史、主题及字幕设置，再用 `adb install -r` 覆盖升级。禁止卸载或清数据绕过失败。检查数据保留、播放入口、在线与本地浏览、隐私模式及版本展示。无测试设备则标明覆盖升级未验证，不能宣称验收通过。
- 仅在通过验收且目标路径不存在时复制到表中交付位置，核对副本 SHA-256。交付后将实际版本、文件名、摘要、证书与验收结果记为新基线，同步总表，清空预定号。构建成功不等于对外发布。
