#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd "$script_dir/.." && pwd)"
pid_file="$project_root/log/local-symphony.pid"
log_file="$project_root/log/local-symphony.out"
port="${SYMPHONY_PORT:-4100}"
public_url="${SYMPHONY_PUBLIC_URL:-http://aimanager.dev.ai.smm.cn}"
codex_bin="${CODEX_BIN:-$(command -v codex || true)}"

if [ -f "$pid_file" ]; then
  pid="$(cat "$pid_file" 2>/dev/null || true)"
else
  pid=""
fi

if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
  echo "Process: running (pid $pid)"
else
  echo "Process: not running"
fi

echo "Dashboard: $public_url"
echo "API: $public_url/api/v1/state"
echo "Local API: http://127.0.0.1:$port/api/v1/state"
if [ -n "$codex_bin" ] && [ -x "$codex_bin" ]; then
  echo "Codex: $codex_bin ($($codex_bin --version))"
else
  echo "Codex: unavailable"
fi

if curl -fsS "http://127.0.0.1:$port/api/v1/state" >/dev/null 2>&1; then
  echo "HTTP: reachable"
  curl -fsS "http://127.0.0.1:$port/api/v1/state"
  echo
else
  echo "HTTP: unreachable"
fi

if [ -f "$log_file" ]; then
  echo
  echo "Recent log lines:"
  tail -n 20 "$log_file"
fi
