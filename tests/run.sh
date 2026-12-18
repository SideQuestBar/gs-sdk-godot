#!/bin/sh
# Runs the tests in a headless Godot against a mock of the SideQuest game API.
# Needs python3 and Godot 4: GODOT=/path/to/godot tests/run.sh
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-godot}"

fifo="$(mktemp -u)"
mkfifo "$fifo"
python3 tests/mock_server.py >"$fifo" &
server=$!
trap 'kill $server 2>/dev/null; rm -f "$fifo"' EXIT
read -r MOCK_API_URL <"$fifo"
export MOCK_API_URL

"$GODOT" --headless --path . --import >/dev/null 2>&1 || true
"$GODOT" --headless --path . res://tests/tests.tscn
