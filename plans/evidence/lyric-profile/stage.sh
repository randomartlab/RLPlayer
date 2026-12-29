#!/usr/bin/env bash
# 016 暂存脚本（证据归档版）。
# - 要求显式私有工作目录（本脚本所在目录）与唯一 org 文件（dev.rlplayerqa.<uuid>，
#   由操作者生成，不入库）。
# - candidate：从当前 checkout 复制 5 个 Dart 源 + fixture main。
# - baseline：从本归档 baseline-app/ 的 5 个 .dart.txt 冻结快照恢复（与
#   candidate 相同的 import 子集 + 冻结版 whole-layout lyric_view），不从
#   checkout 复制 baseline，不把 build/cache 写回 checkout。
# - pubspec 由两份 slot 共用（provider/shared_preferences pin 取自仓库
#   source-pins.lock；仓库 lock 仅作离线 seed，构建前必须 verify-pins）。
# 用法：bash stage.sh /absolute/path/to/kiko_local [baseline|candidate]
set -euo pipefail
umask 077
stage="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "${1:?Usage: bash stage.sh /absolute/path/to/kiko_local [baseline|candidate]}" && pwd)"
slot="${2:-candidate}"
case "$slot" in baseline|candidate) ;; *) printf 'Select baseline or candidate\n' >&2; exit 2;; esac
[[ -f "$stage/org" ]] || { echo "Missing $stage/org (unique generated org, e.g. dev.rlplayerqa.\$(uuidgen))" >&2; exit 2; }
app="$stage/$slot"
org="$(cat "$stage/org").$slot"
flutter_bin="${RLPLAYER_FLUTTER_ROOT:-$HOME/development/flutter}/bin/flutter"
export FLUTTER_SUPPRESS_ANALYTICS=true CI=true

copy_dart() { # src(.dart|.dart.txt) dst(.dart)
  local src="$1" dst="$2"
  mkdir -p "$(dirname "$dst")"
  case "$src" in
    *.txt) cp "$src" "$dst" ;;
    *)     cp "$src" "$dst" ;;
  esac
}

if [[ ! -d "$app" ]]; then
  (cd "$stage" && "$flutter_bin" create --no-pub --platforms=macos --org "$org" --project-name lyric_profile "$app")
fi

if [[ "$slot" == baseline ]]; then
  # 冻结快照：全部来自本归档（whole-layout lyric_view + import 子集）。
  base="$stage/baseline-app"
  for src in \
    lib/src/models/lyric.dart.txt \
    lib/src/providers/player_lyric_settings.dart.txt \
    lib/src/providers/ui_settings_provider.dart.txt \
    lib/src/utils/ui_tokens.dart.txt \
    lib/src/widgets/player/lyric_view.dart.txt; do
    [[ -f "$base/$src" ]] || { echo "Missing archived snapshot: $base/$src" >&2; exit 2; }
    copy_dart "$base/$src" "$app/${src%.txt}"  # 去掉 lib/ 前缀保留路径，.txt -> .dart
  done
else
  # candidate：从当前 checkout 复制活动 Dart。
  for src in \
    models/lyric.dart \
    providers/player_lyric_settings.dart \
    providers/ui_settings_provider.dart \
    utils/ui_tokens.dart \
    widgets/player/lyric_view.dart; do
    [[ -f "$repo/lib/src/$src" ]] || { echo "Missing checkout source: $repo/lib/src/$src" >&2; exit 2; }
    copy_dart "$repo/lib/src/$src" "$app/lib/src/$src"
  done
fi

copy_dart "$stage/fixture/lib/main.dart.txt" "$app/lib/main.dart"
cp "$repo/pubspec.lock" "$app/source-pins.lock"
lock_version() {
  awk -v package="$1" '
    $0 == "  " package ":" { found=1; next }
    found && /^  [^ ]/ { exit }
    found && $1 == "version:" { gsub(/"/, "", $2); print $2; exit }
  ' "$app/source-pins.lock"
}
provider_version="$(lock_version provider)"
prefs_version="$(lock_version shared_preferences)"
[[ -n "$provider_version" && -n "$prefs_version" ]] || { echo 'Required package pins missing from source lockfile' >&2; exit 1; }
cat > "$app/pubspec.yaml" <<YAML
name: lyric_profile
publish_to: none
environment:
  sdk: ^3.12.2
dependencies:
  flutter:
    sdk: flutter
  provider: '$provider_version'
  shared_preferences: '$prefs_version'
flutter:
  uses-material-design: true
YAML
# 仓库 lock 仅作离线 seed；构建前必须先跑 verify-pins.sh 比对求解结果。
cp "$app/source-pins.lock" "$app/pubspec.lock"
printf 'Staged sources: %s\n' "$app"
grep '^PRODUCT_BUNDLE_IDENTIFIER = ' "$app/macos/Runner/Configs/AppInfo.xcconfig"
printf 'Next, when authorized: (cd %q && %q pub get --offline && bash %q source-pins.lock pubspec.lock)\n' "$app" "$flutter_bin" "$stage/verify-pins.sh"
