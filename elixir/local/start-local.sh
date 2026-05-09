#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd "$script_dir/.." && pwd)"

pid_file="$project_root/log/local-symphony.pid"
log_file="$project_root/log/local-symphony.out"
env_file="$project_root/log/mise-env.sh"
source_repo_default="$(git -C "$project_root" rev-parse --show-toplevel 2>/dev/null || printf '%s' "$project_root")"

export PATH="$HOME/.local/bin:$PATH"
export SYMPHONY_PORT="${SYMPHONY_PORT:-4100}"
export SYMPHONY_PUBLIC_URL="${SYMPHONY_PUBLIC_URL:-http://aimanager.dev.ai.smm.cn}"
export SYMPHONY_WORKFLOW="${SYMPHONY_WORKFLOW:-$project_root/WORKFLOW.local.md}"
export SYMPHONY_WORKSPACE_ROOT="${SYMPHONY_WORKSPACE_ROOT:-$project_root/tmp/symphony-workspaces}"
export SYMPHONY_SOURCE_REPO="${SYMPHONY_SOURCE_REPO:-$source_repo_default}"
export CODEX_BIN="${CODEX_BIN:-$(command -v codex || true)}"
export CODEX_HOME="${CODEX_HOME:-$HOME/.codex}"
export CODEX_CONFIG_FILE="${CODEX_CONFIG_FILE:-$CODEX_HOME/config.toml}"

if [ -f "$project_root/.env.local" ]; then
  set -a
  # shellcheck source=/dev/null
  source "$project_root/.env.local"
  set +a
fi

if ! command -v mise >/dev/null 2>&1; then
  echo "mise is not installed. Install it first or add ~/.local/bin to PATH." >&2
  exit 1
fi

if [ -z "$CODEX_BIN" ] || [ ! -x "$CODEX_BIN" ]; then
  echo "codex is not installed or not in PATH." >&2
  exit 1
fi

if [ ! -s "$CODEX_HOME/auth.json" ] && [ -z "${OPENAI_API_KEY:-}" ]; then
  echo "Codex auth is missing. Expected $CODEX_HOME/auth.json or OPENAI_API_KEY." >&2
  exit 1
fi

mkdir -p "$project_root/log" "$SYMPHONY_WORKSPACE_ROOT"

if [ -f "$pid_file" ]; then
  existing_pid="$(cat "$pid_file" 2>/dev/null || true)"
  if [ -n "$existing_pid" ] && kill -0 "$existing_pid" 2>/dev/null; then
    echo "Symphony is already running with pid $existing_pid"
    echo "Dashboard: $SYMPHONY_PUBLIC_URL"
    echo "Log: $log_file"
    exit 0
  fi
  rm -f "$pid_file"
fi

cd "$project_root"
mise trust "$project_root/mise.toml" >/dev/null

if [ ! -d "$project_root/deps" ]; then
  mise exec -- mix setup
fi

mise exec -- mix build >/dev/null
mise env --shell bash > "$env_file"

setsid bash -lc "
  set -euo pipefail
  source '$env_file'
  cd '$project_root'
  export SYMPHONY_PORT='$SYMPHONY_PORT'
  export SYMPHONY_WORKFLOW='$SYMPHONY_WORKFLOW'
  export SYMPHONY_WORKSPACE_ROOT='$SYMPHONY_WORKSPACE_ROOT'
  export SYMPHONY_SOURCE_REPO='$SYMPHONY_SOURCE_REPO'
  export CODEX_BIN='$CODEX_BIN'
  export CODEX_HOME='$CODEX_HOME'
  export CODEX_CONFIG_FILE='$CODEX_CONFIG_FILE'
  exec ./bin/symphony \
    --i-understand-that-this-will-be-running-without-the-usual-guardrails \
    --logs-root '$project_root/log' \
    --port '$SYMPHONY_PORT' \
    '$SYMPHONY_WORKFLOW'
" >"$log_file" 2>&1 < /dev/null &

pid=$!
echo "$pid" > "$pid_file"

for _ in $(seq 1 20); do
  if curl -fsS "http://127.0.0.1:$SYMPHONY_PORT/api/v1/state" >/dev/null 2>&1; then
    echo "Symphony started with pid $pid"
    echo "Dashboard: $SYMPHONY_PUBLIC_URL"
    echo "Workflow: $SYMPHONY_WORKFLOW"
    echo "Codex: $CODEX_BIN ($($CODEX_BIN --version))"
    echo "Log: $log_file"
    exit 0
  fi

  if ! kill -0 "$pid" 2>/dev/null; then
    echo "Symphony failed to start. Check $log_file" >&2
    exit 1
  fi

  sleep 1
done

if curl -fsS "http://127.0.0.1:$SYMPHONY_PORT/api/v1/state" >/dev/null 2>&1; then
  echo "Symphony started with pid $pid"
  echo "Dashboard: $SYMPHONY_PUBLIC_URL"
  echo "Workflow: $SYMPHONY_WORKFLOW"
  echo "Codex: $CODEX_BIN ($($CODEX_BIN --version))"
  echo "Log: $log_file"
else
  echo "Symphony started but API did not become reachable. Check $log_file" >&2
  exit 1
fi
