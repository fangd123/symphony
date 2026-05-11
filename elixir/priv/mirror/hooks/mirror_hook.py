#!/usr/bin/env python3
"""Mirror probe: forwards one Claude Code or Codex hook invocation to Symphony.

This script is invoked by Claude Code (via ~/.claude/settings.json hooks) and
Codex (via ~/.codex/hooks.json or ~/.codex/config.toml) for every lifecycle
event — SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, Stop, and so on.

Behaviour contract:

- Reads the host agent's JSON hook payload from stdin.
- Writes one NDJSON line to the Symphony mirror socket (default
  ``~/.symphony/mirror.sock``) that conforms to the schema in
  ``SymphonyElixir.Mirror.Event``.
- Never blocks or fails the host agent. If the socket is missing, unreachable,
  or the payload is malformed, the script exits 0 silently so Claude / Codex
  keep working even when Symphony is not running.

Configuration (all optional):

- ``SYMPHONY_MIRROR_SOCKET``  — override socket path.
- ``SYMPHONY_MIRROR_SOURCE``  — force source label (``claude_code`` or
  ``codex``) when autodetection is ambiguous.
- ``SYMPHONY_MIRROR_DEBUG``   — if set, write debug output to stderr.
- ``SYMPHONY_ISSUE`` / ``SYMPHONY_ISSUE_ID`` — optional explicit issue binding.
  Propagated as ``issue_hint`` on every event emitted from the session.
"""

from __future__ import annotations

import datetime
import json
import os
import socket
import sys
import traceback
from typing import Any


DEFAULT_SOCKET = "~/.symphony/mirror.sock"
SOCKET_TIMEOUT_S = 0.5


def main() -> int:
    try:
        _run()
    except BaseException:  # noqa: BLE001 — truly must-not-crash
        _debug(traceback.format_exc())
    return 0


def _run() -> None:
    raw = sys.stdin.read()
    if not raw.strip():
        return

    try:
        payload = json.loads(raw)
    except json.JSONDecodeError:
        _debug("failed to decode hook payload JSON")
        return

    if not isinstance(payload, dict):
        _debug("hook payload was not a JSON object")
        return

    event = _translate(payload)
    if event is None:
        return

    _send(event)


def _translate(payload: dict[str, Any]) -> dict[str, Any] | None:
    hook_event = payload.get("hook_event_name") or payload.get("hookEventName")
    if not hook_event:
        _debug("payload missing hook_event_name")
        return None

    kind = _kind_from_event(hook_event)
    if kind is None:
        _debug(f"ignoring unknown hook_event_name: {hook_event}")
        return None

    source = _detect_source(payload)
    session_id = payload.get("session_id") or payload.get("sessionId")
    if not isinstance(session_id, str) or not session_id:
        _debug("payload missing session_id")
        return None

    cwd = payload.get("cwd")
    issue_hint = _issue_hint()

    event: dict[str, Any] = {
        "ts": datetime.datetime.now(datetime.UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z"),
        "source": source,
        "session_id": session_id,
        "kind": kind,
        "cwd": cwd if isinstance(cwd, str) else None,
        "payload": _kind_payload(kind, payload),
    }

    if issue_hint is not None:
        event["issue_hint"] = issue_hint

    return event


def _kind_from_event(name: str) -> str | None:
    mapping = {
        "SessionStart": "session_start",
        "SessionEnd": "session_end",
        "Stop": "session_end",
        "UserPromptSubmit": "user_prompt",
        "PreToolUse": "tool_call",
        "PostToolUse": "tool_result",
        "PermissionRequest": "permission",
    }
    return mapping.get(name)


def _detect_source(payload: dict[str, Any]) -> str:
    override = os.environ.get("SYMPHONY_MIRROR_SOURCE")
    if override in {"claude_code", "codex"}:
        return override

    # Claude Code ships `permission_mode` on most events; Codex does not.
    # Codex always carries `model` and `turn_id` on turn events.
    if "permission_mode" in payload:
        return "claude_code"
    if payload.get("turn_id"):
        return "codex"

    # SessionEnd on Claude has no permission_mode or turn_id. Prefer Codex-only
    # fields, otherwise default to claude_code because its SessionEnd is the
    # common non-matcher path we want to surface.
    return "claude_code"


def _kind_payload(kind: str, payload: dict[str, Any]) -> dict[str, Any]:
    if kind == "user_prompt":
        return _compact({"text": payload.get("prompt")})

    if kind == "tool_call":
        return _compact(
            {
                "name": payload.get("tool_name"),
                "tool_use_id": payload.get("tool_use_id"),
                "args": payload.get("tool_input"),
            }
        )

    if kind == "tool_result":
        response = payload.get("tool_response") or {}
        status = _status_from_response(response)
        return _compact(
            {
                "name": payload.get("tool_name"),
                "tool_use_id": payload.get("tool_use_id"),
                "status": status,
                "summary": _summary_from_response(response),
                "args": payload.get("tool_input"),
            }
        )

    if kind == "permission":
        return _compact(
            {
                "name": payload.get("tool_name"),
                "args": payload.get("tool_input"),
            }
        )

    if kind == "session_start":
        return _compact(
            {
                "source_reason": payload.get("source"),
                "model": payload.get("model"),
            }
        )

    if kind == "session_end":
        return _compact(
            {
                "hook_event": payload.get("hook_event_name"),
                "last_assistant_message": payload.get("last_assistant_message"),
            }
        )

    return {}


def _status_from_response(response: Any) -> str:
    if not isinstance(response, dict):
        return "ok"
    exit_code = response.get("exit_code")
    if isinstance(exit_code, int) and exit_code != 0:
        return "error"
    if response.get("is_error") is True:
        return "error"
    return "ok"


def _summary_from_response(response: Any) -> str | None:
    if not isinstance(response, dict):
        return None
    output = response.get("output") or response.get("stdout") or response.get("content")
    if isinstance(output, str) and output.strip():
        first = output.strip().splitlines()[0]
        return first[:200]
    return None


def _issue_hint() -> dict[str, Any] | None:
    explicit = os.environ.get("SYMPHONY_ISSUE") or os.environ.get("SYMPHONY_ISSUE_ID")
    if not explicit:
        return None
    return {"identifier": explicit, "from": "env"}


def _compact(mapping: dict[str, Any]) -> dict[str, Any]:
    return {k: v for k, v in mapping.items() if v not in (None, "", {}, [])}


def _socket_path() -> str:
    return os.path.expanduser(os.environ.get("SYMPHONY_MIRROR_SOCKET") or DEFAULT_SOCKET)


def _send(event: dict[str, Any]) -> None:
    path = _socket_path()
    if not os.path.exists(path):
        _debug(f"mirror socket not present at {path}; dropping event")
        return

    line = (json.dumps(event, separators=(",", ":"), ensure_ascii=False) + "\n").encode("utf-8")

    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(SOCKET_TIMEOUT_S)
    try:
        sock.connect(path)
        sock.sendall(line)
    except OSError as exc:
        _debug(f"socket send failed: {exc}")
    finally:
        try:
            sock.close()
        except OSError:
            pass


def _debug(message: str) -> None:
    if os.environ.get("SYMPHONY_MIRROR_DEBUG"):
        print(f"[mirror_hook] {message}", file=sys.stderr)


if __name__ == "__main__":
    sys.exit(main())
