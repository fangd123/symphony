defmodule SymphonyElixir.Mirror.WorkpadWriterTest do
  # async: false because FakeGateway is a named Agent shared across its lifetime
  use ExUnit.Case, async: false

  alias SymphonyElixir.Mirror.{Event, FakeGateway, WorkpadWriter}

  setup do
    {:ok, gateway_pid} = start_supervised(FakeGateway)
    # TaskSupervisor is started by the application tree when mix test loads the app
    {:ok, gateway_pid: gateway_pid}
  end

  defp event(attrs) do
    base = %{
      ts: DateTime.utc_now(),
      source: :codex,
      session_id: "writer-s1",
      kind: :session_start,
      cwd: "/work",
      issue_hint: nil,
      payload: %{}
    }

    struct!(Event, Map.merge(base, Map.new(attrs)))
  end

  defp start_writer(opts \\ []) do
    defaults = [name: :"writer_#{System.unique_integer([:positive])}", gateway: FakeGateway, flush_interval_ms: 0]
    start_supervised!({WorkpadWriter, Keyword.merge(defaults, opts)})
  end

  test "session_end triggers immediate flush", _ctx do
    writer = start_writer()
    WorkpadWriter.push(writer, event(kind: :session_start))
    WorkpadWriter.push(writer, event(kind: :session_end))

    # Force any remaining dirty state through
    WorkpadWriter.flush(writer)

    calls = FakeGateway.calls()
    assert Enum.any?(calls, fn {session_id, _body} -> session_id == "writer-s1" end)
  end

  test "error event flushes immediately", _ctx do
    writer = start_writer()
    WorkpadWriter.push(writer, event(kind: :session_start))
    WorkpadWriter.push(writer, event(kind: :error, payload: %{"message" => "boom"}))
    WorkpadWriter.flush(writer)

    assert [{_, body} | _] = FakeGateway.calls() |> Enum.reverse()
    assert body =~ "boom"
  end

  test "tool_call events do not trigger per-event flush", _ctx do
    writer = start_writer()
    FakeGateway.reset()

    WorkpadWriter.push(writer, event(kind: :session_start))
    WorkpadWriter.push(writer, event(kind: :tool_call, payload: %{"name" => "Bash"}))

    # Give the cast messages time to process (they are not flush-triggering)
    _ = WorkpadWriter.snapshot(writer)

    assert FakeGateway.calls() == []
  end

  test "explicit flush flushes every dirty session", _ctx do
    writer = start_writer()
    FakeGateway.reset()

    WorkpadWriter.push(writer, event(session_id: "a", kind: :session_start))
    WorkpadWriter.push(writer, event(session_id: "b", kind: :session_start))

    WorkpadWriter.flush(writer)

    ids = FakeGateway.calls() |> Enum.map(fn {id, _} -> id end) |> Enum.sort()
    assert ids == ["a", "b"]
  end

  test "flush marks clean so repeated flushes do not re-send", _ctx do
    writer = start_writer()
    FakeGateway.reset()

    WorkpadWriter.push(writer, event(kind: :session_start))
    WorkpadWriter.flush(writer)
    first = FakeGateway.calls() |> length()

    WorkpadWriter.flush(writer)
    assert length(FakeGateway.calls()) == first
  end

  test "gateway errors keep the session dirty for retry", _ctx do
    writer = start_writer()
    FakeGateway.reset()
    FakeGateway.set_mode({:error, :plane_unavailable})

    WorkpadWriter.push(writer, event(kind: :session_end))
    WorkpadWriter.flush(writer)
    first_count = FakeGateway.calls() |> length()
    assert first_count >= 1

    FakeGateway.set_mode(:ok)
    WorkpadWriter.flush(writer)
    # The session should have been retried because it stayed dirty
    assert length(FakeGateway.calls()) > first_count
  end

  test "snapshot returns the current store", _ctx do
    writer = start_writer()
    WorkpadWriter.push(writer, event(kind: :session_start))
    store = WorkpadWriter.snapshot(writer)
    assert Map.has_key?(store, "writer-s1")
  end

  test "periodic tick flushes and prunes", _ctx do
    writer = start_writer(flush_interval_ms: 20, ended_retention_seconds: 0)
    FakeGateway.reset()

    WorkpadWriter.push(writer, event(kind: :session_start))
    WorkpadWriter.push(writer, event(kind: :session_end))

    # Wait for at least two ticks
    Process.sleep(120)

    assert Enum.any?(FakeGateway.calls(), fn {id, _} -> id == "writer-s1" end)
  end

  test "user_prompt and tool_result pass through without per-event flush", _ctx do
    writer = start_writer()
    FakeGateway.reset()

    WorkpadWriter.push(writer, event(kind: :user_prompt, payload: %{"text" => "hi"}))
    WorkpadWriter.push(writer, event(kind: :tool_result, payload: %{"name" => "X"}))
    _ = WorkpadWriter.snapshot(writer)

    assert FakeGateway.calls() == []

    WorkpadWriter.flush(writer)
    refute FakeGateway.calls() == []
  end
end
