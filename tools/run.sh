#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Test run: the port for SECONDS (default 90) without the settings window and without taking focus, its log in
# logs/run.log. Extra settings as arguments: tools/run.sh 120 RT_SHOT_DIR=shots
cd "$(dirname "$0")/.." || exit 1
secs=${1:-90}; [ $# -gt 0 ] && shift
mkdir -p logs
env FO3_LAUNCHER=0 RT_BACKGROUND=1 RT_LOG_STDERR=1 "$@" build/Fallout3 > logs/run.log 2>&1 &
pid=$!
i=0; while [ $i -lt "$secs" ] && kill -0 $pid 2>/dev/null; do sleep 1; i=$((i + 1)); done
if kill -0 $pid 2>/dev/null; then kill $pid; sleep 2; kill -9 $pid 2>/dev/null; echo "stopped after ${secs}s"; else wait $pid; echo "exited ($?) after ${i}s"; fi
