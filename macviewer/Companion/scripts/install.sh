#!/bin/bash
# install.sh: Build MacViewerCompanion from source and run macviewer-helper setup.
#
#   Companion/scripts/install.sh                # uses port 8848
#   PORT=8848 Companion/scripts/install.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
COMPANION_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
exec "$COMPANION_DIR/bin/macviewer-helper" setup --no-prompt "$@"
