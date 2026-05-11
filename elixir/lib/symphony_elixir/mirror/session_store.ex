defmodule SymphonyElixir.Mirror.SessionStore do
  @moduledoc """
  Pure aggregation of mirror events by session.

  The store is a plain data structure (a map keyed by `session_id`). Operations
  are pure functions; callers own the state. This keeps the aggregation layer
  trivially testable and lets the hosting GenServer stay thin.

  Ring buffers for `recent_tools` and `recent_errors` are bounded so long-running
  sessions do not grow unboundedly in memory.
  """

  alias SymphonyElixir.Mirror.Event

  @recent_tools_limit 10
  @recent_errors_limit 5

  @type session :: %{
          session_id: String.t(),
          source: Event.source(),
          started_at: DateTime.t(),
          ended_at: DateTime.t() | nil,
          cwd: String.t() | nil,
          issue_hint: Event.issue_hint() | nil,
          last_prompt: String.t() | nil,
          current_tool: map() | nil,
          recent_tools: [map()],
          recent_errors: [map()],
          event_count: non_neg_integer(),
          last_event_at: DateTime.t(),
          dirty: boolean()
        }

  @type t :: %{optional(String.t()) => session()}

  @spec new() :: t()
  def new, do: %{}

  @doc """
  Apply an event to the store. Returns the updated store.

  Unknown kinds are still counted and stamp `last_event_at`, so the workpad
  `Events observed` counter remains accurate across probe/ingest version skew.
  """
  @spec apply_event(t(), Event.t()) :: t()
  def apply_event(store, %Event{} = event) do
    current = Map.get(store, event.session_id) || new_session(event)

    updated =
      current
      |> update_common(event)
      |> apply_kind(event)
      |> Map.put(:dirty, true)

    Map.put(store, event.session_id, updated)
  end

  @spec fetch(t(), String.t()) :: {:ok, session()} | :error
  def fetch(store, session_id) when is_binary(session_id), do: Map.fetch(store, session_id)

  @spec dirty_sessions(t()) :: [session()]
  def dirty_sessions(store) do
    store
    |> Map.values()
    |> Enum.filter(& &1.dirty)
  end

  @spec mark_clean(t(), String.t()) :: t()
  def mark_clean(store, session_id) when is_binary(session_id) do
    case Map.get(store, session_id) do
      nil -> store
      session -> Map.put(store, session_id, Map.put(session, :dirty, false))
    end
  end

  @spec drop_ended(t(), DateTime.t(), non_neg_integer()) :: t()
  def drop_ended(store, now, grace_seconds) when is_integer(grace_seconds) do
    threshold = DateTime.add(now, -grace_seconds, :second)

    store
    |> Enum.reject(fn {_id, session} ->
      case session.ended_at do
        nil -> false
        ended -> DateTime.compare(ended, threshold) == :lt and not session.dirty
      end
    end)
    |> Map.new()
  end

  defp new_session(event) do
    %{
      session_id: event.session_id,
      source: event.source,
      started_at: event.ts,
      ended_at: nil,
      cwd: event.cwd,
      issue_hint: event.issue_hint,
      last_prompt: nil,
      current_tool: nil,
      recent_tools: [],
      recent_errors: [],
      event_count: 0,
      last_event_at: event.ts,
      dirty: false
    }
  end

  defp update_common(session, event) do
    session
    |> Map.put(:last_event_at, event.ts)
    |> Map.update!(:event_count, &(&1 + 1))
    |> maybe_update_cwd(event.cwd)
    |> maybe_update_hint(event.issue_hint)
  end

  defp maybe_update_cwd(session, nil), do: session
  defp maybe_update_cwd(session, cwd) when is_binary(cwd), do: Map.put(session, :cwd, cwd)

  defp maybe_update_hint(session, nil), do: session
  defp maybe_update_hint(session, hint) when is_map(hint), do: Map.put(session, :issue_hint, hint)

  defp apply_kind(session, %Event{kind: :session_start}), do: session

  defp apply_kind(session, %Event{kind: :user_prompt, payload: payload}) do
    prompt = stringify(Map.get(payload, "text") || Map.get(payload, "prompt"))
    Map.put(session, :last_prompt, prompt)
  end

  defp apply_kind(session, %Event{kind: :tool_call, payload: payload, ts: ts}) do
    Map.put(session, :current_tool, %{
      name: stringify(Map.get(payload, "name")),
      args: Map.get(payload, "args"),
      started_at: ts
    })
  end

  defp apply_kind(session, %Event{kind: :tool_result, payload: payload, ts: ts}) do
    entry = %{
      name: stringify(Map.get(payload, "name")),
      status: stringify(Map.get(payload, "status") || "ok"),
      finished_at: ts,
      args: Map.get(payload, "args"),
      summary: stringify(Map.get(payload, "summary"))
    }

    session
    |> Map.put(:current_tool, nil)
    |> Map.update!(:recent_tools, &push_ring(&1, entry, @recent_tools_limit))
  end

  defp apply_kind(session, %Event{kind: :session_end, ts: ts}) do
    session
    |> Map.put(:ended_at, ts)
    |> Map.put(:current_tool, nil)
  end

  defp apply_kind(session, %Event{kind: :error, payload: payload, ts: ts}) do
    entry = %{
      message: stringify(Map.get(payload, "message")) || "unknown error",
      at: ts
    }

    Map.update!(session, :recent_errors, &push_ring(&1, entry, @recent_errors_limit))
  end

  defp apply_kind(session, %Event{}), do: session

  defp push_ring(list, item, limit) do
    [item | list] |> Enum.take(limit)
  end

  defp stringify(nil), do: nil
  defp stringify(value) when is_binary(value), do: value
  defp stringify(value), do: to_string(value)
end
