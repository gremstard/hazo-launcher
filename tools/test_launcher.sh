#!/usr/bin/env bash
# The launcher's game path end to end, headless, no sign-in: GitHub source ->
# official engine -> import -> start the game (--quit-after) -> exit code.
# Uses the real user dir, so a second run tests the "already installed /
# incremental" path.
set -euo pipefail
cd "$(dirname "$0")/.."
HAZO_LAUNCHER_TEST=1 "${GODOT:-$HOME/apps/GD2.app/Contents/MacOS/Godot}" --headless --path .
