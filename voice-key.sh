#!/bin/bash

# Change only Felan Voice's optional managed shortcut on an existing desktop.
set -euo pipefail

source_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
source "$source_dir/lib/common.sh"

if [[ $# != 1 ]]; then
  echo "Usage: bash voice-key.sh right-option|off|F1–F12|Ctrl+Alt+V|Ctrl+Shift+Space|Super+Shift+V" >&2
  exit 1
fi

set_voice_key "$1"
