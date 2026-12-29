#!/usr/bin/env bash
# 用法：bash tool/run-emulator.sh [AVD 名]
# 使用已创建的 ARM64 AVD，保留终端中的模拟器日志。
set -euo pipefail

rlplayer_tool_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$rlplayer_tool_dir/dev-env.sh"

exec "$ANDROID_HOME/emulator/emulator" \
  -avd "${1:-RLPlayer_API36_ARM64}" \
  -no-snapshot \
  -no-boot-anim \
  -gpu auto \
  -memory 1536 \
  -cores 2 \
  -no-audio \
  -port 5554
