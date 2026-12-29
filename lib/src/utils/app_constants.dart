/// 应用级常量（2026-09-03：版本号单点维护，发版时与 pubspec 同步改）。
///
/// kAppVersion 与 pubspec 的漂移由 test/app_version_test.dart 钉住：
/// 这个值关系到"要不要给用户提示有新版"，写错了会**永远提示**或**永远不提示**，
/// 而这两种都不会报错。README 的版本行就漂过 55 个提交才被顺手修掉。
library;

const String kAppVersion = '1.18.0';
const String kAppName = 'RLPlayer';
const String kAppTagline = 'ASMR/同人音声在线与本地播放器';
const String kAppCredits = '致敬 kikoeru / kikoflu 的开源设计';
