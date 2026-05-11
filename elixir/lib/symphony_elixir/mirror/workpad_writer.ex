defmodule SymphonyElixir.Mirror.WorkpadWriter do
  @moduledoc """
  Owns the in-memory session store and flushes rendered workpads to a Gateway.

  Flush policy:
  - Periodic tick every `flush_interval_ms` (default 15_000) flushes all dirty
    sessions.
  - A `session_end` event flushes the affected session immediately so the final
    state lands in Plane without waiting for the next tick.
  - An `error` event also flushes immediately so operators see failures quickly.

  The Gateway implementation is injected so we can wire a fake in tests without
  touching Plane. Gateway errors are logged but never crash the writer; the
  session stays dirty and retries on the next flush cycle.
  """

  use GenServer

  require Logger

  alias SymphonyElixir.Mirror.{Event, SessionStore, WorkpadRenderer}

  @default_flush_interval_ms 15_000
  @default_ended_retention_seconds 300

  # Public API

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Push an event onto the writer asynchronously.

  Safe to call from any process; never blocks the caller on Plane I/O.
  """
  @spec push(GenServer.server(), Event.t()) :: :ok
  def push(server \\ __MODULE__, %Event{} = event) do
    GenServer.cast(server, {:event, event})
  end

  @doc """
  Force a flush of all dirty sessions. Mostly useful in tests.
  """
  @spec flush(GenServer.server()) :: :ok
  def flush(server \\ __MODULE__), do: GenServer.call(server, :flush)

  @doc """
  Inspect the current session state. Test-only helper.
  """
  @spec snapshot(GenServer.server()) :: SessionStore.t()
  def snapshot(server \\ __MODULE__), do: GenServer.call(server, :snapshot)

  # GenServer callbacks

  @impl true
  def init(opts) do
    gateway = Keyword.fetch!(opts, :gateway)
    interval = Keyword.get(opts, :flush_interval_ms, @default_flush_interval_ms)
    retention = Keyword.get(opts, :ended_retention_seconds, @default_ended_retention_seconds)

    state = %{
      store: SessionStore.new(),
      gateway: gateway,
      flush_interval_ms: interval,
      ended_retention_seconds: retention,
      timer_ref: nil
    }

    {:ok, schedule_tick(state)}
  end

  @impl true
  def handle_cast({:event, %Event{} = event}, state) do
    store = SessionStore.apply_event(state.store, event)
    state = %{state | store: store}

    state =
      case event.kind do
        :session_end -> flush_one(state, event.session_id)
        :error -> flush_one(state, event.session_id)
        _ -> state
      end

    {:noreply, state}
  end

  @impl true
  def handle_call(:flush, _from, state) do
    {:reply, :ok, flush_all(state)}
  end

  def handle_call(:snapshot, _from, state) do
    {:reply, state.store, state}
  end

  @impl true
  def handle_info(:tick, state) do
    state = flush_all(state)
    state = %{state | store: SessionStore.drop_ended(state.store, DateTime.utc_now(), state.ended_retention_seconds)}
    {:noreply, schedule_tick(state)}
  end

  # Internals

  defp flush_all(state) do
    Enum.reduce(SessionStore.dirty_sessions(state.store), state, fn session, acc ->
      flush_session(acc, session)
    end)
  end

  defp flush_one(state, session_id) do
    case SessionStore.fetch(state.store, session_id) do
      {:ok, session} -> flush_session(state, session)
      :error -> state
    end
  end

  defp flush_session(state, session) do
    body = WorkpadRenderer.render(session)

    case state.gateway.write(session, body) do
      :ok ->
        %{state | store: SessionStore.mark_clean(state.store, session.session_id)}

      {:error, reason} ->
        Logger.warning(
          "Mirror workpad flush failed for session #{session.session_id}: #{inspect(reason)}"
        )

        state
    end
  end

  defp schedule_tick(%{flush_interval_ms: 0} = state), do: state

  defp schedule_tick(state) do
    ref = Process.send_after(self(), :tick, state.flush_interval_ms)
    %{state | timer_ref: ref}
  end
end
