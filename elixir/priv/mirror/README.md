# Mirror probe — `mirror_hook.py`

The probe forwards every Claude Code / Codex lifecycle event to the Symphony
mirror ingest so you can watch your local sessions from Plane.

## What it does

`mirror_hook.py` is invoked by the host agent for every hook event it fires
(SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, Stop, SessionEnd,
PermissionRequest). It reads the host agent's stdin JSON, normalizes it into
the mirror event schema, and writes one NDJSON line to
`~/.symphony/mirror.sock`.

The probe never blocks or fails the host agent. If Symphony is not running, the
socket is missing, or the payload is malformed, the probe exits 0 silently.

## Install

Copy the script somewhere both Claude Code and Codex can invoke it:

```bash
mkdir -p ~/.symphony/mirror
cp priv/mirror/hooks/mirror_hook.py ~/.symphony/mirror/mirror_hook.py
chmod +x ~/.symphony/mirror/mirror_hook.py
```

### Claude Code

Merge `priv/mirror/examples/claude_settings.json` into your
`~/.claude/settings.json` (or create it if the file does not exist).

### Codex CLI

Codex supports two layers:

- Global: `~/.codex/hooks.json` (copy from
  `priv/mirror/examples/codex_hooks.json`). You may also need to enable the
  feature flag in `~/.codex/config.toml`:

  ```toml
  [features]
  codex_hooks = true
  ```

- Repository: drop the same JSON into `<repo>/.codex/hooks.json` if you want
  the hooks to only apply when Codex is invoked inside a specific project.

## Configuration (environment variables, all optional)

| Variable | Purpose |
|---|---|
| `SYMPHONY_MIRROR_SOCKET` | Override the socket path. Default: `~/.symphony/mirror.sock`. |
| `SYMPHONY_MIRROR_SOURCE` | Force source label (`claude_code` or `codex`) when autodetection would be wrong. |
| `SYMPHONY_MIRROR_DEBUG` | When set to any truthy value, the probe writes diagnostic lines to stderr instead of silently dropping events. |
| `SYMPHONY_ISSUE` or `SYMPHONY_ISSUE_ID` | Optional explicit binding. When set, every event emitted from the session carries an `issue_hint` pointing at that issue identifier. Handy for `export SYMPHONY_ISSUE=FOO-12` before opening a session on a known ticket. |

## What goes into each event

The probe emits the mirror event schema documented in
`SymphonyElixir.Mirror.Event`. A `PostToolUse` call on Claude producing
`{"exit_code": 0, "output": "..."}` turns into something like:

```json
{"ts":"2026-05-11T14:22:31.123Z","source":"claude_code","session_id":"abc",
 "kind":"tool_result","cwd":"/path/to/project",
 "payload":{"name":"Bash","status":"ok","summary":"first line of output",
            "args":{"command":"..."}}}
```

Non-zero exit codes or `is_error: true` translate to `status: "error"`.

## Debugging

1. Ensure Symphony is running with the mirror subsystem enabled and the socket
   is present:

   ```bash
   ls -l ~/.symphony/mirror.sock
   ```

2. Run the probe by hand with a synthetic payload:

   ```bash
   SYMPHONY_MIRROR_DEBUG=1 python3 ~/.symphony/mirror/mirror_hook.py <<'JSON'
   {"session_id":"manual","hook_event_name":"SessionStart",
    "cwd":"/tmp","source":"startup","model":"claude"}
   JSON
   ```

   Watch the Symphony log; you should see the event land.

3. If `SYMPHONY_MIRROR_DEBUG` shows nothing useful, verify that your host
   agent's hook configuration actually points at the script. Claude Code's
   `claude --debug` and Codex's `RUST_LOG=debug codex` both surface hook
   execution errors.
