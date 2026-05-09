#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd "$script_dir/.." && pwd)"
pid_file="$project_root/log/local-symphony.pid"

if [ ! -f "$pid_file" ]; then
  echo "Symphony is not running"
  exit 0
fi

pid="$(cat "$pid_file" 2>/dev/null || true)"

if [ -z "$pid" ]; then
  rm -f "$pid_file"
  echo "Removed stale pid file"
  exit 0
fi

if ! kill -0 "$pid" 2>/dev/null; then
  rm -f "$pid_file"
  echo "Removed stale pid file for pid $pid"
  exit 0
fi

kill -- "-$pid" 2>/dev/null || kill "$pid" 2>/dev/null || true

for _ in $(seq 1 10); do
  if ! kill -0 "$pid" 2>/dev/null; then
    rm -f "$pid_file"
    echo "Symphony stopped"
    exit 0
  fi
  sleep 1
done

kill -9 -- "-$pid" 2>/dev/null || kill -9 "$pid" 2>/dev/null || true
rm -f "$pid_file"
echo "Symphony was force-stopped"
