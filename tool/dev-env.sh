#!/usr/bin/env bash
# 用法：source tool/dev-env.sh
# 为当前终端恢复本项目工具链；不改用户的全局 shell 配置。

export FLUTTER_ROOT="${RLPLAYER_FLUTTER_ROOT:-$HOME/development/flutter}"
export ANDROID_HOME="${RLPLAYER_ANDROID_HOME:-$HOME/Library/Android/sdk}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"

if [[ -z "${JAVA_HOME:-}" ]]; then
  JAVA_HOME="$(/usr/libexec/java_home -v 21 2>/dev/null)" || {
    printf '%s\n' '找不到 JDK 21；请先设置 JAVA_HOME。' >&2
    return 1 2>/dev/null || exit 1
  }
  export JAVA_HOME
fi

for rlplayer_dev_path in \
  "$FLUTTER_ROOT/bin" \
  "$JAVA_HOME/bin" \
  "$ANDROID_HOME/platform-tools" \
  "$ANDROID_HOME/emulator" \
  "$ANDROID_HOME/cmdline-tools/latest/bin"; do
  case ":$PATH:" in
    *":$rlplayer_dev_path:"*) ;;
    *) PATH="$rlplayer_dev_path:$PATH" ;;
  esac
done
export PATH
unset rlplayer_dev_path
