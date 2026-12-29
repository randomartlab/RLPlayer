# 设备烟测证据（014/011 组件级 · 私有隔离夹具 · 非真实应用）

日期：2026-12-20。执行者：QA 分线。以下全部为**模拟器上的合成夹具证据**，不代表真实应用的完整数据链路、真实播放内核或系统无障碍行为。

## 环境与身份（每次交互前核对）
- 设备：`emulator-5554` = AVD `RLPlayer_QA_API36`，Android API 36，arm64；`sys.boot_completed=1`。
- 夹具身份：`dev.rlplayerqa.run1797737391p35492.qa_smoke`（debug APK，离线 `pub get --offline`，`flutter build apk --debug`，含 `--dart-define=QA_PAGE=transport` 变体）。
- 真实应用 `dev.rlplayer.app`：安装前与卸载后均确认不存在（未触碰既有设备状态）；仅安装/卸载本夹具自身（结束已 `adb uninstall`，Success）。

## 夹具内容
014 `PlaybackActionIcon` 形变（真实 `playing` 驱动，160ms UiMotion.feedback 从当前相位重定向）+ `CompactPlaybackBar`（真实组件）+ 分组 chips/列表样张 + IME 输入页 + 明暗/200%/减少动效开关（本地状态）。无网络、无存储 I/O、无账号。

## 已验证动作与结果
| 动作 | 结果 | 证据 |
|---|---|---|
| 安装 + 启动 | `adb install -r` → Success；导航演示页渲染 | assets/device-smoke-03-home-dark-200.png |
| 切暗色 / 200% 字体 / 玻璃导航（92% 透明胶囊） | 即时生效；200% 下 chips/正文无溢出（本页） | device-smoke-03-home-dark-200.png |
| 输入页：聚焦 EditText `[42,325][1038,501]` | 键盘弹出，viewInsets 让位后提示行仍可达 | device-smoke-07-ime-typed-200.png |
| `adb input text` | 键盘可见，输入框实际显示 `qa` | device-smoke-07-ime-typed-200.png |
| transport 页（dart-define 直入，避开底部手势区） | 72dp 按钮语义「播放」 | （8 号截图） |
| `tap_exact` 点按 | dump 断言语义翻转为「暂停」（图标/语义/状态一致） | （9 号截图） |
| 快速连点 暂停→播放→暂停 | retarget 无丢拍；最终 `状态: 已暂停` 与语义一致 | （11 号截图） |
| 减少动效 + 暗色 + 200% + 收起播放条 | 状态文本 `减少动效: true · 明暗: 暗 · 字体: 200%` | device-smoke-12-bar-collapsed-200-dark.png |

## 溢出观察（如实，不下产品结论）
`device-smoke-12-bar-collapsed-200-dark.png` 显示 Flutter 黄黑警告 `RIGHT OVERFLOWED BY 1.0 PIXELS`，位置为**夹具自写的 transport 演示行**（`_transportDemo`：`Row[全屏主按钮列, 紧凑条形变列, Text('状态: …')]`，200% 下水平溢出 1px，紧邻字面量「状态: 已暂停」）。该行已核对为夹具代码（harness `lib/main.dart`），**不是生产 `CompactPlaybackBar`**；不据此对生产布局下任何通过/失败结论。

## 限制（明确不作宣称）
- 合成内容 + 假件；未覆盖真实应用数据链路（LibraryProvider/AudioProvider 真实实现）、真实播放内核、真实 release 签名包。
- 模拟的 200% 与减少动效经 `MediaQuery` 注入（`textScaler 2` / `disableAnimations`），**非系统无障碍设置**；TalkBack 手势序列未执行。
- 仅模拟器；真机触达/性能不在本证据范围。
- 依赖 pin：夹具 `pubspec.yaml` 未声明 provider/shared_preferences（仅 Flutter SDK 传递包），离线解析得 `vm_service 15.4.0` vs 仓库 15.3.0、`sdks.flutter >=3.44.0` vs `>=3.18.0-18.0.pre.54`；**不认证 pin 一致**。

## 复现命令要点
1. 预备：`/tmp/rlplayer-qa-p1.slot7c3f/stage-smoke.sh <kiko_local 绝对路径> candidate`（唯一身份来源 `/tmp/rlplayer-qa-p1.slot7c3f` 内 org 文件；不复制 key.properties/JKS/用户数据）。
2. `flutter pub get --offline && flutter build apk --debug [--dart-define=QA_PAGE=transport]`
3. 前置核对：`adb devices`；`adb emu avd name`；`getprop sys.boot_completed`；`pm list packages | grep rlplayer`（确认仅夹具）。
4. `adb install -r build/app/outputs/flutter-apk/app-debug.apk` → `am start -n <身份>/.MainActivity`
5. 交互：`uiautomator dump` + `input tap`（按 dump 边界；底部页签改用 `--dart-define` 直入避免手势区），截图 `exec-out screencap -p`，远程临时文件 `/data/local/tmp/qa-dump*.xml` 用后即删。
6. 结束：`adb uninstall <身份>`（Success），确认 `dev.rlplayer.app` 仍不存在。
