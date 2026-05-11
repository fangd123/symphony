defmodule SymphonyElixir.Mirror.WorkpadRendererTest do
  use ExUnit.Case, async: true

  alias SymphonyElixir.Mirror.{Event, SessionStore, WorkpadRenderer}

  defp session_after(events) do
    store =
      Enum.reduce(events, SessionStore.new(), fn attrs, acc ->
        SessionStore.apply_event(
          acc,
          struct!(
            Event,
            Map.merge(
              %{
                ts: DateTime.utc_now(),
                source: :codex,
                session_id: "sess-123",
                kind: :session_start,
                cwd: "/work",
                issue_hint: nil,
                payload: %{}
              },
              Map.new(attrs)
            )
          )
        )
      end)

    {:ok, session} = SessionStore.fetch(store, "sess-123")
    session
  end

  test "renders header and summary with running status by default" do
    session = session_after([[kind: :session_start]])

    output = WorkpadRenderer.render(session, now: DateTime.utc_now())

    assert String.starts_with?(output, "## Codex Workpad\n")
    assert output =~ "### Live Session (mirrored)"
    assert output =~ "Source: `codex`"
    assert output =~ "Session: `sess-123`"
    assert output =~ "Status: running"
    assert output =~ "CWD: `/work`"
  end

  test "renders ended status once session has an ended_at" do
    session =
      session_after([
        [kind: :session_start],
        [kind: :session_end]
      ])

    output = WorkpadRenderer.render(session)
    assert output =~ "Status: ended"
  end

  test "renders prompt section when present" do
    session =
      session_after([
        [kind: :user_prompt, payload: %{"text" => "fix the bug"}]
      ])

    output = WorkpadRenderer.render(session)
    assert output =~ "### Last user prompt"
    assert output =~ "> fix the bug"
  end

  test "renders blockquote with multiple lines intact" do
    session =
      session_after([
        [kind: :user_prompt, payload: %{"text" => "line one\nline two"}]
      ])

    output = WorkpadRenderer.render(session)
    assert output =~ "> line one"
    assert output =~ "> line two"
  end

  test "truncates very long prompts with ellipsis" do
    session =
      session_after([
        [kind: :user_prompt, payload: %{"text" => String.duplicate("a", 600)}]
      ])

    output = WorkpadRenderer.render(session)
    assert output =~ "…"
  end

  test "renders current tool then recent tools" do
    session =
      session_after([
        [kind: :tool_result, payload: %{"name" => "Bash", "status" => "ok", "args" => %{"cmd" => "ls"}}],
        [kind: :tool_call, payload: %{"name" => "Edit", "args" => %{"path" => "a.ex"}}]
      ])

    output = WorkpadRenderer.render(session)
    assert output =~ "### Tool activity"
    assert output =~ "in_progress `Edit`"
    assert output =~ "ok `Bash`"
    assert output =~ "cmd="
  end

  test "renders error section when errors exist" do
    session =
      session_after([
        [kind: :error, payload: %{"message" => "boom"}]
      ])

    output = WorkpadRenderer.render(session)
    assert output =~ "### Recent errors"
    assert output =~ "boom"
  end

  test "cwd of nil renders as not reported" do
    session = session_after([[cwd: nil]])
    output = WorkpadRenderer.render(session)
    assert output =~ "_not reported_"
  end

  test "renders ago label in seconds/minutes/hours" do
    now = ~U[2026-05-11 12:00:00Z]

    s_sec = session_after([[kind: :session_start, ts: DateTime.add(now, -10, :second)]])
    s_min = session_after([[kind: :session_start, ts: DateTime.add(now, -120, :second)]])
    s_hour = session_after([[kind: :session_start, ts: DateTime.add(now, -4000, :second)]])
    s_future = session_after([[kind: :session_start, ts: DateTime.add(now, 5, :second)]])

    assert WorkpadRenderer.render(s_sec, now: now) =~ "10s ago"
    assert WorkpadRenderer.render(s_min, now: now) =~ "2m ago"
    assert WorkpadRenderer.render(s_hour, now: now) =~ "1h ago"
    assert WorkpadRenderer.render(s_future, now: now) =~ "just now"
  end

  test "tool with empty args renders no args hint" do
    session =
      session_after([
        [kind: :tool_result, payload: %{"name" => "NoArgs", "status" => "ok"}]
      ])

    output = WorkpadRenderer.render(session)
    assert output =~ "ok `NoArgs`"
    refute output =~ "NoArgs ("
  end

  test "ago handles missing timestamps without crashing" do
    # Hand-craft a session with a non-DateTime last_event_at to cover the fallback clause
    session = %{
      session_id: "x",
      source: :codex,
      started_at: DateTime.utc_now(),
      ended_at: nil,
      cwd: "/tmp",
      issue_hint: nil,
      last_prompt: nil,
      current_tool: nil,
      recent_tools: [],
      recent_errors: [],
      event_count: 0,
      last_event_at: :not_a_datetime,
      dirty: true
    }

    output = WorkpadRenderer.render(session, now: DateTime.utc_now())
    assert output =~ "_unknown_"
    assert output =~ "unknown"
  end
end
