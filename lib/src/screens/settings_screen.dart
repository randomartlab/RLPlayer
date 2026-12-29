import '../widgets/storage_access_prompt.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../providers/library_provider.dart';
import '../providers/audio_provider.dart';
import '../providers/preferences_provider.dart';
import '../providers/mirror_provider.dart';
import '../providers/theme_mode.dart';
import '../providers/theme_provider.dart';
import '../providers/ui_settings_provider.dart';
import '../providers/update_provider.dart';
import '../services/privacy_mode.dart';
import '../utils/app_constants.dart';
import '../utils/ui_tokens.dart';
import '../widgets/theme_accent_section.dart';
import '../widgets/audio_motion_section.dart';
import 'folder_picker_screen.dart';
import 'help_screen.dart';
import 'lyric_style_sheet.dart';
import 'privacy_mode_settings_screen.dart';
import '../services/backup_service.dart';
import '../services/cache_policy.dart';
import 'tts_settings_screen.dart';
import 'equalizer_screen.dart';
import 'listening_stats_screen.dart';
import 'blocklist_screen.dart';
import 'log_screen.dart';
import 'mirror_management_screen.dart';
import 'package:kiko_local/src/services/net_meta_service.dart';

/// Tab4 设置页（M1 实现外观主题 + 导航样式；M3/M4 里程碑补齐服务器账号、
/// 下载存储、偏好分组，PRD §5.10）。
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final themeSettings = context.watch<ThemeSettingsProvider>();
    final uiSettings = context.watch<UiSettingsProvider>();
    final library = context.watch<LibraryProvider>();
    final mirror = context.watch<MirrorProvider>();
    final audio = context.watch<AudioPlayerProvider>();
    final prefs = context.watch<PreferencesProvider>();

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.only(
          left: UiSpacing.large,
          right: UiSpacing.large,
          top: UiSpacing.small,
          bottom: 100,
        ),
        children: [
          ListTile(
            leading: _LeadingIcon(icon: Icons.help_outline, context: context),
            title: const Text('帮助与指南'),
            subtitle: const Text('本地识别 / 补 RJ / 翻译 / 评论 / 镜像 / 搜索'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (context) => const HelpScreen()),
            ),
          ),
          const SizedBox(height: UiSpacing.medium),
          _SettingsCard(
            title: '服务器与账号',
            children: [
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.dns_outlined,
                  context: context,
                ),
                title: const Text('切换源与账号登录'),
                subtitle: Text(
                  '作品源：${mirror.worksHost}\n'
                  '账号站点：${mirror.activeHost}'
                  '${mirror.loginHost == mirror.activeHost ? ' · 已登录' : ' · 游客'}',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (context) => const MirrorManagementScreen(),
                  ),
                ),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.bug_report_outlined,
                  context: context,
                ),
                title: const Text('应用内日志'),
                subtitle: const Text('排障现场：接口状态码、音源加载、登录态变化'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (context) => const LogScreen(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: UiSpacing.medium),
          _SettingsCard(
            title: '偏好',
            children: [
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.cloud_outlined,
                  context: context,
                ),
                title: const Text('网络元数据'),
                subtitle: const Text('详情页拉取 CV/标签/封面参考信息'),
                trailing: Switch(
                  value: prefs.metaEnabled,
                  onChanged: prefs.setMetaEnabled,
                ),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.wifi_outlined,
                  context: context,
                ),
                title: const Text('仅 Wi-Fi 拉取'),
                subtitle: const Text('移动网络下不请求元数据/封面'),
                trailing: Switch(
                  value: prefs.wifiOnly,
                  onChanged: prefs.setWifiOnly,
                ),
              ),
              // DLsite 专用代理（2026-09-02：规则 VPN 直连失败修正）。
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.vpn_lock_outlined,
                  context: context,
                ),
                title: const Text('DLsite 代理'),
                // 输入框放 subtitle 独立行整宽（实机反馈 2026-09-02：
                // trailing 150dp 大字体挤占；留空 = 直连）。
                subtitle: TextField(
                  controller: TextEditingController(text: prefs.dlsiteProxy),
                  decoration: const InputDecoration(
                    hintText: 'host:port（如 127.0.0.1:7890），留空直连',
                    isDense: true,
                  ),
                  onSubmitted: (v) => prefs.setDlsiteProxy(v),
                  onChanged: (v) => prefs.setDlsiteProxy(v),
                ),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.network_check_outlined,
                  context: context,
                ),
                title: const Text('测试 DLsite 连接'),
                subtitle: const Text('检查当前网络能否拉取 DLsite 元数据'),
                onTap: () async {
                  final meta = context.read<NetMetaService>();
                  final result = await meta.healthCheckDlsite();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(result),
                        duration: const Duration(seconds: 3),
                      ),
                    );
                  }
                },
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.subtitles_outlined,
                  context: context,
                ),
                title: const Text('默认显示字幕'),
                subtitle: const Text('播放器打开时直接进入歌词/字幕视图'),
                trailing: Switch(
                  value: prefs.subtitleDefault,
                  onChanged: prefs.setSubtitleDefault,
                ),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.brightness_high_outlined,
                  context: context,
                ),
                title: const Text('播放时屏幕常亮'),
                subtitle: const Text(
                  '有曲目在播就不熄屏（暂停也算）；'
                  '关则由系统超时熄屏，后台继续播放不受影响',
                ),
                trailing: Switch(
                  value: prefs.keepScreenAwake,
                  onChanged: prefs.setKeepScreenAwake,
                ),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.privacy_tip_outlined,
                  context: context,
                ),
                title: const Text('防社死模式'),
                subtitle: Text(
                  context.watch<PrivacyModeStore>().current.enabled
                      ? '已开启：通知栏与封面都会隐去作品信息'
                      : '隐去通知栏/锁屏的作品信息并模糊封面',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (context) => const PrivacyModeSettingsScreen(),
                  ),
                ),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.record_voice_over_outlined,
                  context: context,
                ),
                title: const Text('中文配音（TTS）'),
                subtitle: const Text(
                  '本机 VoiceBag HTTP 后端、原声压低程度与后端连通状态',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (context) => const TtsSettingsScreen(),
                  ),
                ),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.equalizer_rounded,
                  context: context,
                ),
                title: const Text('均衡器'),
                subtitle: const Text('十段均衡器、出厂预设与自定义预设（Android 生效）'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (context) => const EqualizerScreen(),
                  ),
                ),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.insights_outlined,
                  context: context,
                ),
                title: const Text('收听统计'),
                subtitle: const Text('本机累计时长、连续天数与一周 × 24 小时热力图'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (context) => const ListeningStatsScreen(),
                  ),
                ),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.block_outlined,
                  context: context,
                ),
                title: const Text('屏蔽名单'),
                subtitle: const Text('按作品（RJ 号/标题）或作者隐藏列表条目，不删除文件'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (context) => const BlocklistScreen(),
                  ),
                ),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.history_toggle_off_outlined,
                  context: context,
                ),
                title: const Text('启动时询问续播'),
                subtitle: const Text(
                  '冷启动恢复上次会话且进度在 5 秒之后时，先问「继续听 / 从头播放」；'
                  '关掉则直接停在续播位置',
                ),
                trailing: Switch(
                  value: prefs.resumePromptEnabled,
                  onChanged: prefs.setResumePromptEnabled,
                ),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.auto_awesome_outlined,
                  context: context,
                ),
                title: const Text('翻译后自动存入字幕库'),
                subtitle: const Text(
                  '整篇翻译完成后，把「原文+译文」双语字幕存进字幕库；'
                  '关就只在本次播放显示',
                ),
                trailing: Switch(
                  value: prefs.autoSaveTranslation,
                  onChanged: prefs.setAutoSaveTranslation,
                ),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.cleaning_services_outlined,
                  context: context,
                ),
                title: const Text('清理元数据缓存'),
                subtitle: const Text('清空 NetMeta 表与网络封面（本地数据不受影响）'),
                onTap: () async {
                  final meta = context.read<NetMetaService>();
                  await meta.clearCache();
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('元数据缓存已清理'),
                        duration: Duration(seconds: 2),
                      ),
                    );
                  }
                },
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.graphic_eq_outlined,
                  context: context,
                ),
                title: const Text('音频增益'),
                subtitle: Slider(
                  value: audio.gainDb,
                  min: -12,
                  max: 12,
                  divisions: 48,
                  label:
                      '${audio.gainDb > 0 ? '+' : ''}${audio.gainDb.toStringAsFixed(1)} dB',
                  onChanged: audio.setGainDb,
                ),
                trailing: Text(
                  '${audio.gainDb > 0 ? '+' : ''}${audio.gainDb.toStringAsFixed(1)} dB',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
          const SizedBox(height: UiSpacing.medium),
          _SettingsCard(
            title: '本地库',
            children: [
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.folder_outlined,
                  context: context,
                ),
                title: const Text('扫描根目录'),
                subtitle: Text(
                  library.roots.isEmpty
                      ? '未设置（支持多目录、穿透扫描）'
                      : '${library.roots.length} 个目录',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _openRootsManager(context),
              ),
              ListTile(
                leading: _LeadingIcon(icon: Icons.refresh, context: context),
                title: const Text('重新扫描'),
                subtitle: Text('已入库 ${library.works.length} 个作品'),
                onTap: () => _rescan(context),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.pie_chart_outline,
                  context: context,
                ),
                title: const Text('存储统计'),
                onTap: () => _showStats(context),
              ),
            ],
          ),
          const SizedBox(height: UiSpacing.medium),
          _SettingsCard(
            title: '外观',
            children: [
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.dark_mode_outlined,
                  context: context,
                ),
                title: const Text('主题模式'),
                // SegmentedButton 放 subtitle 位（下方独立行）：
                // 大字体下不再挤压 leading/标题区（实机反馈适配修复）。
                subtitle: SegmentedButton<AppThemeMode>(
                  segments: const [
                    ButtonSegment(
                      value: AppThemeMode.system,
                      label: Text('跟随'),
                    ),
                    ButtonSegment(value: AppThemeMode.light, label: Text('亮色')),
                    ButtonSegment(value: AppThemeMode.dark, label: Text('暗色')),
                  ],
                  selected: {themeSettings.settings.themeMode},
                  onSelectionChanged: (selection) =>
                      themeSettings.setThemeMode(selection.first),
                ),
              ),
              const ThemeAccentSection(),
              const AudioMotionSection(),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.format_size_outlined,
                  context: context,
                ),
                title: const Text('界面字体大小'),
                subtitle: Slider(
                  value: uiSettings.uiFontScale,
                  min: 0.7,
                  max: 1.4,
                  divisions: 12,
                  label: '${(uiSettings.uiFontScale * 100).toInt()}%',
                  onChanged: uiSettings.setUiFontScale,
                ),
                trailing: Text('${(uiSettings.uiFontScale * 100).toInt()}%'),
              ),
              // 玻璃导航开关接线（V-C03）：机制在 provider 里早就齐了
              // （setNavStyle/setGlassIntensity/setGlassBlurMode + 底栏已实现
              // 液态玻璃渲染），但设置页一直没有入口，用户永远停在经典样式。
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.navigation_outlined,
                  context: context,
                ),
                title: const Text('底部导航样式'),
                subtitle: const Text('简洁导航 / 半透明玻璃'),
                trailing: SegmentedButton<NavStyle>(
                  segments: const [
                    ButtonSegment(value: NavStyle.classic, label: Text('经典')),
                    ButtonSegment(
                      value: NavStyle.liquidGlass,
                      label: Text('玻璃'),
                    ),
                  ],
                  selected: {uiSettings.navStyle},
                  showSelectedIcon: false,
                  onSelectionChanged: (s) => uiSettings.setNavStyle(s.first),
                ),
              ),
              if (uiSettings.useLiquidGlass)
                ListTile(
                  leading: _LeadingIcon(
                    icon: Icons.blur_on_outlined,
                    context: context,
                  ),
                  title: const Text('玻璃强度'),
                  subtitle: Slider(
                    value: uiSettings.glassIntensity,
                    min: 0.0,
                    max: 1.0,
                    divisions: 10,
                    label: '${(uiSettings.glassIntensity * 100).toInt()}%',
                    onChanged: uiSettings.setGlassIntensity,
                  ),
                  trailing: Text(
                    '${(uiSettings.glassIntensity * 100).toInt()}%',
                  ),
                ),
              if (uiSettings.useLiquidGlass)
                ListTile(
                  leading: _LeadingIcon(
                    icon: Icons.water_outlined,
                    context: context,
                  ),
                  title: const Text('模糊模式'),
                  trailing: SegmentedButton<GlassBlurMode>(
                    segments: const [
                      ButtonSegment(
                        value: GlassBlurMode.clear,
                        label: Text('清晰'),
                      ),
                      ButtonSegment(
                        value: GlassBlurMode.hazy,
                        label: Text('朦胧'),
                      ),
                    ],
                    selected: {uiSettings.glassBlurMode},
                    showSelectedIcon: false,
                    onSelectionChanged: (s) =>
                        uiSettings.setGlassBlurMode(s.first),
                  ),
                ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.lyrics_outlined,
                  context: context,
                ),
                title: const Text('歌词字体大小'),
                subtitle: Slider(
                  value: uiSettings.lyricFontScale,
                  min: 0.7,
                  max: 2.0,
                  divisions: 12,
                  label: '${(uiSettings.lyricFontScale * 100).toInt()}%',
                  onChanged: uiSettings.setLyricFontScale,
                ),
                trailing: Text('${(uiSettings.lyricFontScale * 100).toInt()}%'),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.format_size_outlined,
                  context: context,
                ),
                title: const Text('字幕样式分档'),
                subtitle: const Text('迷你条 / 封面下方 / 全屏，三档各自调'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showLyricStyleSheet(context),
              ),
            ],
          ),
          const SizedBox(height: UiSpacing.medium),
          _SettingsCard(
            title: '数据与历史',
            children: [
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.cloud_sync_outlined,
                  context: context,
                ),
                title: const Text('刷新全部网络元数据'),
                subtitle: const Text('对本地全部 RJ 重新拉取 asmr.one/DLsite（慢，可后台）'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _refreshAllMeta(context),
              ),
              ListTile(
                leading: _LeadingIcon(icon: Icons.history, context: context),
                title: const Text('清空播放历史'),
                subtitle: const Text('删除全部断点与播放记录（本地音频不受影响）'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _confirmClearHistory(context),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.upload_file_outlined,
                  context: context,
                ),
                title: const Text('导出本地备份（.rlplayer）'),
                subtitle: const Text(
                  '偏好、进度、歌单、断点、译文偏移打包成一个文件；'
                  '登录令牌等凭据不导出',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _exportBackupFlow(context),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.download_for_offline_outlined,
                  context: context,
                ),
                title: const Text('导入本地备份（.rlplayer）'),
                subtitle: const Text('先校验魔数、版本与 SHA-256，通过才写回；导入后重启生效'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _importBackupFlow(context),
              ),
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.storage_outlined,
                  context: context,
                ),
                title: const Text('封面缓存上限与保留期'),
                subtitle: const Text('网络封面缓存：容量档位 / 保留天数 / 立即清理'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _cachePolicyFlow(context),
              ),
            ],
          ),
          const SizedBox(height: UiSpacing.medium),
          _SettingsCard(
            title: '关于',
            children: [
              ListTile(
                leading: _LeadingIcon(
                  icon: Icons.info_outline,
                  context: context,
                ),
                title: const Text('RLPlayer'),
                subtitle: const Text(
                  'v$kAppVersion · $kAppTagline\n$kAppCredits',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (context) => const HelpScreen(),
                  ),
                ),
              ),
              // 检查更新（T-D06）：主动点才发请求并给结果，
              // 与启动时的静默检查分开 —— 用户主动做的事不能静默失败。
              Builder(
                builder: (context) {
                  final update = context.watch<UpdateProvider>();
                  return ListTile(
                    leading: _LeadingIcon(
                      icon: Icons.system_update_alt,
                      context: context,
                    ),
                    title: const Text('检查更新'),
                    subtitle: Text(
                      update.hasUpdate
                          ? '发现新版本 ${update.latestVersion}'
                          : '当前 v$kAppVersion',
                    ),
                    trailing: update.hasUpdate
                        ? Badge(
                            backgroundColor: Theme.of(
                              context,
                            ).colorScheme.error,
                            smallSize: 7,
                            child: const Icon(Icons.chevron_right),
                          )
                        : const Icon(Icons.chevron_right),
                    onTap: () => _checkUpdate(context, update),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 确认清空播放历史（2026-09-03）。
  /// 全局元数据手动刷新（2026-09-04）：遍历本地 RJ 强制拉取一次。
  /// 主动检查更新（T-D06）：用户点出来的动作必须有回音，
  /// 不能像启动时那样静默 —— 这里三种结果都给提示。
  Future<void> _checkUpdate(BuildContext context, UpdateProvider update) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      const SnackBar(content: Text('正在检查…'), duration: Duration(seconds: 2)),
    );
    final latest = await update.checkManually();
    if (latest == null) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('没取到版本信息（网络不通或接口被限流）'),
          duration: Duration(seconds: 3),
        ),
      );
      return;
    }
    if (!update.hasUpdate) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('已是最新版（$latest）'),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }
    // 有新版：给"去下载"与"知道了"两个选择。点任一都算知晓，红点不再亮。
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('发现新版本'),
        content: Text(
          'v$kAppVersion → $latest\n\n'
          '复制下载地址到浏览器打开：\n${update.updateUrl}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('知道了'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('复制地址'),
          ),
        ],
      ),
    );
    if (go == true) {
      await Clipboard.setData(ClipboardData(text: update.updateUrl ?? ''));
      messenger.showSnackBar(
        const SnackBar(
          content: Text('已复制，浏览器粘贴打开'),
          duration: Duration(seconds: 2),
        ),
      );
    }
    await update.dismiss();
  }

  Future<void> _refreshAllMeta(BuildContext context) async {
    final library = context.read<LibraryProvider>();
    final metaService = context.read<NetMetaService>();
    final db = library.database;
    if (db == null) return;
    final rjSet = <String>{};
    for (final w in library.works) {
      final rj = w.rjCode;
      if (rj != null) rjSet.add(rj);
    }
    try {
      for (final row in await db.queryAllNetMeta()) {
        final rj = row.rjCode;
        if (rj.isNotEmpty) rjSet.add(rj);
      }
    } catch (_) {}
    if (rjSet.isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('本地库没有带 RJ 的作品')));
      }
      return;
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('开始刷新 ${rjSet.length} 个作品的元数据…'),
        duration: const Duration(seconds: 2),
      ),
    );
    var done = 0;
    for (final rj in rjSet) {
      try {
        await metaService.getMeta(rj, forceRefresh: true);
      } catch (_) {}
      done++;
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('元数据刷新完成（$done 个）')));
    await library.reloadWorks();
  }

  Future<void> _confirmClearHistory(BuildContext context) async {
    final library = context.read<LibraryProvider>();
    final db = library.database;
    if (db == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('清空播放历史？'),
        content: const Text('此操作会删除全部断点续播位置与播放记录，不可恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await db.clearHistory();
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('播放历史已清空')));
  }

  /// 扫描根目录管理（多目录增删，PRD §5.10）。
  Future<void> _openRootsManager(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => const _RootsManagerSheet(),
    );
  }

  Future<void> _rescan(BuildContext context) async {
    final library = context.read<LibraryProvider>();
    if (library.roots.isEmpty) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (context) => const FolderPickerScreen(),
        ),
      );
      return;
    }
    unawaited(requestLibraryScan(context));
  }

  Future<void> _showStats(BuildContext context) async {
    final library = context.read<LibraryProvider>();
    final stats = await library.stats();
    if (!context.mounted || stats == null) return;

    final gb = stats.totalBytes / (1024 * 1024 * 1024);
    final mb = stats.totalBytes / (1024 * 1024);
    final sizeText = gb >= 1
        ? '${gb.toStringAsFixed(2)} GB'
        : '${mb.toStringAsFixed(1)} MB';

    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('存储统计'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _StatRow(label: '作品数', value: '${stats.workCount}'),
            _StatRow(label: '音轨数', value: '${stats.trackCount}'),
            _StatRow(label: '已关联歌词', value: '${stats.lyricCount}'),
            _StatRow(label: '无封面作品', value: '${stats.noCoverCount}'),
            _StatRow(label: '音频总容量', value: sizeText),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

}

/// 设置分组卡片：圆角 16dp + 0.5dp 边框（UI 规范 §5.5）。
class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: UiSpacing.small),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: UiSpacing.large),
              child: Text(title, style: Theme.of(context).textTheme.bodySmall),
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// 列表项 leading 图标容器 52dp（UiControlSize.settingsLeading）。
class _LeadingIcon extends StatelessWidget {
  const _LeadingIcon({required this.icon, required this.context});

  final IconData icon;
  final BuildContext context;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(UiRadii.control),
      ),
      child: Icon(icon, size: 21, color: scheme.onPrimaryContainer),
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: UiSpacing.xSmall),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodySmall),
          Text(value, style: Theme.of(context).textTheme.titleSmall),
        ],
      ),
    );
  }
}

/// 扫描根目录管理 Sheet，沿用全局 BottomSheet 主题。
class _RootsManagerSheet extends StatelessWidget {
  const _RootsManagerSheet();

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryProvider>();

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.all(UiSpacing.medium),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '扫描根目录',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                FilledButton.tonalIcon(
                  onPressed: () {
                    Navigator.of(context).pop();
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (context) => const FolderPickerScreen(),
                      ),
                    );
                  },
                  icon: const Icon(Icons.add),
                  label: const Text('添加'),
                ),
              ],
            ),
          ),
          if (library.roots.isEmpty)
            Padding(
              padding: const EdgeInsets.all(UiSpacing.large),
              child: Text(
                '尚未添加扫描根目录。\n扫描引擎会穿透下钻所有层级子目录，\n发现以 RJ 号命名的作品文件夹。',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 300),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: library.roots.length,
                itemBuilder: (context, index) => ListTile(
                  leading: const Icon(Icons.folder),
                  title: Text(library.roots[index]),
                  dense: true,
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: '移除',
                    onPressed: () => library.removeRoot(library.roots[index]),
                  ),
                ),
              ),
            ),
          const SizedBox(height: UiSpacing.medium),
        ],
      ),
    );
  }
}

// ===================== v1.16：备份与缓存设置浮层 =====================

String _fmtBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}

Future<void> _exportBackupFlow(BuildContext context) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final result = await BackupService.exportBackup();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          '已导出 ${result.entryCount} 项到 ${result.path}',
        ),
        duration: const Duration(seconds: 5),
      ),
    );
  } catch (e) {
    messenger?.showSnackBar(
      SnackBar(content: Text('导出失败：$e'), duration: const Duration(seconds: 4)),
    );
  }
}

Future<void> _importBackupFlow(BuildContext context) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final files = await BackupService.listBackups();
  if (!context.mounted) return;
  if (files.isEmpty) {
    messenger?.showSnackBar(
      const SnackBar(
        content: Text('没有找到备份：先导出，或把 .rlplayer 放到 下载/RLPlayer/backups'),
        duration: Duration(seconds: 4),
      ),
    );
    return;
  }
  final picked = await showDialog<File>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('选择要导入的备份'),
      children: [
        for (final f in files.take(20))
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop(f),
            child: Text(f.path.split(Platform.pathSeparator).last),
          ),
      ],
    ),
  );
  if (picked == null || !context.mounted) return;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('确认导入这份备份？'),
      content: Text(
        '${picked.path}\n\n'
        '会用备份里的偏好覆盖本机设置（凭据不受影响），导入后请重启应用。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('导入'),
        ),
      ],
    ),
  );
  if (confirmed != true) return;
  try {
    final count = await BackupService.importBackup(picked);
    messenger?.showSnackBar(
      SnackBar(
        content: Text('已导入 $count 项，重启应用后生效'),
        duration: const Duration(seconds: 4),
      ),
    );
  } catch (e) {
    messenger?.showSnackBar(
      SnackBar(content: Text('导入失败：$e'), duration: const Duration(seconds: 4)),
    );
  }
}

Future<void> _cachePolicyFlow(BuildContext context) async {
  final store = CachePolicyStore.instance;
  await store.ready;
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final maxMb = store.maxMb;
        final days = store.retentionDays;
        String label(int v, String unit, String zero) =>
            v == 0 ? zero : '$v $unit';
        return AlertDialog(
          title: const Text('封面缓存上限与保留期'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('容量上限'),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final v in CachePolicyStore.maxMbChoices)
                      ChoiceChip(
                        label: Text(v == 0 ? '不限' : '$v MB'),
                        selected: maxMb == v,
                        onSelected: (_) async {
                          await store.setMaxMb(v);
                          setState(() {});
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text('保留期（超期文件先删）'),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final v in CachePolicyStore.retentionChoices)
                      ChoiceChip(
                        label: Text(label(v, '天', '永久')),
                        selected: days == v,
                        onSelected: (_) async {
                          await store.setRetentionDays(v);
                          setState(() {});
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  '当前：${maxMb == 0 ? '不限' : '$maxMb MB'} / '
                  '${label(days, '天', '永久')}。仅作用于网络封面缓存目录，'
                  '不动本地音频、字幕库与下载文件。',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final result = await store.pruneNow();
                if (!ctx.mounted) return;
                ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(
                  SnackBar(
                    content: Text(
                      '已清理 ${result.removedFiles} 个文件，释放 ${_fmtBytes(result.freedBytes)}，'
                      '剩余 ${_fmtBytes(result.remainingBytes)}',
                    ),
                    duration: const Duration(seconds: 4),
                  ),
                );
              },
              child: const Text('立即清理'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('完成'),
            ),
          ],
        );
      },
    ),
  );
}
