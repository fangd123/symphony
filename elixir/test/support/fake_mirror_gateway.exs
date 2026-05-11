defmodule SymphonyElixir.Mirror.FakeGateway do
  @moduledoc false
  @behaviour SymphonyElixir.Mirror.Gateway

  use Agent

  def start_link(opts \\ []) do
    mode = Keyword.get(opts, :mode, :ok)
    Agent.start_link(fn -> %{mode: mode, calls: []} end, name: __MODULE__)
  end

  def set_mode(mode) do
    Agent.update(__MODULE__, fn state -> %{state | mode: mode} end)
  end

  def calls do
    Agent.get(__MODULE__, & &1.calls) |> Enum.reverse()
  end

  def reset do
    Agent.update(__MODULE__, fn state -> %{state | calls: []} end)
  end

  @impl true
  def write(session, body) do
    Agent.get_and_update(__MODULE__, fn state ->
      new_state = %{state | calls: [{session.session_id, body} | state.calls]}

      reply =
        case state.mode do
          :ok -> :ok
          {:error, reason} -> {:error, reason}
        end

      {reply, new_state}
    end)
  end
end
