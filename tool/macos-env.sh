#!/usr/bin/env bash
# Source from any directory. Uses only project-local CocoaPods when available.
rlplayer_project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="${RLPLAYER_FLUTTER_ROOT:-$HOME/development/flutter}/bin:$PATH"
if [[ -x "$rlplayer_project_dir/.build-tools/bin/pod" ]]; then
  export GEM_HOME="$rlplayer_project_dir/.build-tools/gems"
  export GEM_PATH="$GEM_HOME"
  export RUBYOPT="-rlogger${RUBYOPT:+ $RUBYOPT}"
  export PATH="$rlplayer_project_dir/.build-tools/bin:$PATH"
fi
unset rlplayer_project_dir
