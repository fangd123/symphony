defmodule SymphonyElixir.Mirror.SessionStoreTest do
  use ExUnit.Case, async: true

  alias SymphonyElixir.Mirror.{Event, SessionStore}

  defp event(attrs) do
    base = %{
      ts: DateTime.utc_now(),
      source: :claude_code,
      session_id: "s1",
      kind: :session_start,
      cwd: "/work",
      issue_hint: nil,
      payload: %{}
    }

    struct!(Event, Map.merge(base, Map.new(attrs)))
  end

  test "new returns an empty map" do
    assert SessionStore.new() == %{}
  end

  test "session_start seeds a session and marks it dirty" do
    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(kind: :session_start))

    {:ok, session} = SessionStore.fetch(store, "s1")
    assert session.source == :claude_code
    assert session.cwd == "/work"
    assert session.event_count == 1
    assert session.dirty == true
    assert session.ended_at == nil
  end

  test "user_prompt captures text from payload.text or payload.prompt" do
    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(kind: :session_start))
      |> SessionStore.apply_event(
        event(kind: :user_prompt, payload: %{"text" => "hello"})
      )

    {:ok, session} = SessionStore.fetch(store, "s1")
    assert session.last_prompt == "hello"

    store2 =
      SessionStore.apply_event(
        store,
        event(kind: :user_prompt, payload: %{"prompt" => "second"})
      )

    {:ok, session2} = SessionStore.fetch(store2, "s1")
    assert session2.last_prompt == "second"
  end

  test "tool_call sets current_tool, tool_result clears it and pushes to recent_tools" do
    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(kind: :tool_call, payload: %{"name" => "Bash", "args" => %{"cmd" => "ls"}}))

    {:ok, session} = SessionStore.fetch(store, "s1")
    assert session.current_tool.name == "Bash"

    store =
      SessionStore.apply_event(
        store,
        event(kind: :tool_result, payload: %{"name" => "Bash", "status" => "ok"})
      )

    {:ok, session} = SessionStore.fetch(store, "s1")
    assert session.current_tool == nil
    assert [tool | _] = session.recent_tools
    assert tool.name == "Bash"
    assert tool.status == "ok"
  end

  test "tool_result defaults status to ok when absent" do
    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(kind: :tool_result, payload: %{"name" => "Bash"}))

    {:ok, session} = SessionStore.fetch(store, "s1")
    assert [tool] = session.recent_tools
    assert tool.status == "ok"
  end

  test "recent_tools is bounded to 10 entries (most recent first)" do
    store =
      Enum.reduce(1..15, SessionStore.new(), fn i, acc ->
        SessionStore.apply_event(
          acc,
          event(kind: :tool_result, payload: %{"name" => "Tool#{i}"})
        )
      end)

    {:ok, session} = SessionStore.fetch(store, "s1")
    assert length(session.recent_tools) == 10
    assert hd(session.recent_tools).name == "Tool15"
  end

  test "error pushes onto recent_errors bounded to 5" do
    store =
      Enum.reduce(1..8, SessionStore.new(), fn i, acc ->
        SessionStore.apply_event(
          acc,
          event(kind: :error, payload: %{"message" => "err #{i}"})
        )
      end)

    {:ok, session} = SessionStore.fetch(store, "s1")
    assert length(session.recent_errors) == 5
    assert hd(session.recent_errors).message == "err 8"
  end

  test "error with no message falls back to 'unknown error'" do
    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(kind: :error, payload: %{}))

    {:ok, session} = SessionStore.fetch(store, "s1")
    assert [err] = session.recent_errors
    assert err.message == "unknown error"
  end

  test "session_end sets ended_at and clears current_tool" do
    now = DateTime.utc_now()

    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(kind: :tool_call, payload: %{"name" => "Bash"}))
      |> SessionStore.apply_event(event(kind: :session_end, ts: now))

    {:ok, session} = SessionStore.fetch(store, "s1")
    assert session.ended_at == now
    assert session.current_tool == nil
  end

  test "unknown kinds still update last_event_at and event_count" do
    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(kind: :unknown))

    {:ok, session} = SessionStore.fetch(store, "s1")
    assert session.event_count == 1
  end

  test "permission kind updates common fields but does not populate tools/prompt" do
    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(kind: :permission))

    {:ok, session} = SessionStore.fetch(store, "s1")
    assert session.event_count == 1
    assert session.last_prompt == nil
    assert session.current_tool == nil
  end

  test "cwd and issue_hint updates propagate" do
    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(cwd: nil))

    {:ok, s1} = SessionStore.fetch(store, "s1")
    assert s1.cwd == nil

    store =
      SessionStore.apply_event(
        store,
        event(kind: :tool_call, cwd: "/new", issue_hint: %{id: nil, identifier: "X-1", from: "env"})
      )

    {:ok, s2} = SessionStore.fetch(store, "s1")
    assert s2.cwd == "/new"
    assert s2.issue_hint.identifier == "X-1"
  end

  test "fetch returns :error for unknown session" do
    assert SessionStore.fetch(SessionStore.new(), "nope") == :error
  end

  test "dirty_sessions lists only dirty, mark_clean flips the flag" do
    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(kind: :session_start))

    assert [session] = SessionStore.dirty_sessions(store)
    assert session.session_id == "s1"

    store = SessionStore.mark_clean(store, "s1")
    assert SessionStore.dirty_sessions(store) == []
  end

  test "mark_clean on unknown session is a no-op" do
    store = SessionStore.mark_clean(%{}, "missing")
    assert store == %{}
  end

  test "drop_ended removes sessions ended beyond the retention grace" do
    old_ts = DateTime.add(DateTime.utc_now(), -3600, :second)

    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(kind: :session_start, ts: old_ts))
      |> SessionStore.apply_event(event(kind: :session_end, ts: old_ts))
      |> SessionStore.mark_clean("s1")

    pruned = SessionStore.drop_ended(store, DateTime.utc_now(), 60)
    assert pruned == %{}
  end

  test "drop_ended keeps dirty ended sessions (they still need a flush)" do
    old_ts = DateTime.add(DateTime.utc_now(), -3600, :second)

    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(kind: :session_end, ts: old_ts))

    # still dirty
    pruned = SessionStore.drop_ended(store, DateTime.utc_now(), 60)
    assert Map.has_key?(pruned, "s1")
  end

  test "drop_ended leaves non-ended sessions alone" do
    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(kind: :session_start))
      |> SessionStore.mark_clean("s1")

    pruned = SessionStore.drop_ended(store, DateTime.utc_now(), 0)
    assert Map.has_key?(pruned, "s1")
  end

  test "apply_event tracks multiple sessions independently" do
    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(session_id: "a", kind: :session_start))
      |> SessionStore.apply_event(event(session_id: "b", kind: :session_start))

    assert map_size(store) == 2
    assert {:ok, _} = SessionStore.fetch(store, "a")
    assert {:ok, _} = SessionStore.fetch(store, "b")
  end

  test "stringify handles non-binary payload values" do
    store =
      SessionStore.new()
      |> SessionStore.apply_event(
        event(kind: :tool_call, payload: %{"name" => :atom_name})
      )

    {:ok, session} = SessionStore.fetch(store, "s1")
    assert session.current_tool.name == "atom_name"
  end

  test "user_prompt with nil text yields nil last_prompt" do
    store =
      SessionStore.new()
      |> SessionStore.apply_event(event(kind: :user_prompt, payload: %{}))

    {:ok, session} = SessionStore.fetch(store, "s1")
    assert session.last_prompt == nil
  end
end
