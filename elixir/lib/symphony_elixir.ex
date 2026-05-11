defmodule SymphonyElixir do
  @moduledoc """
  Entry point for the Symphony orchestrator.
  """

  @doc """
  Start the orchestrator in the current BEAM node.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    SymphonyElixir.Orchestrator.start_link(opts)
  end
end

defmodule SymphonyElixir.Application do
  @moduledoc """
  OTP application entrypoint that starts core supervisors and workers.
  """

  use Application

  @impl true
  def start(_type, _args) do
    :ok = SymphonyElixir.LogFile.configure()

    children =
      [
        {Phoenix.PubSub, name: SymphonyElixir.PubSub},
        {Task.Supervisor, name: SymphonyElixir.TaskSupervisor},
        SymphonyElixir.WorkflowStore,
        SymphonyElixir.Orchestrator,
        SymphonyElixir.HttpServer,
        SymphonyElixir.StatusDashboard
      ] ++ mirror_children()

    Supervisor.start_link(
      children,
      strategy: :one_for_one,
      name: SymphonyElixir.Supervisor
    )
  end

  @impl true
  def stop(_state) do
    SymphonyElixir.StatusDashboard.render_offline_status()
    :ok
  end

  defp mirror_children do
    case SymphonyElixir.Config.settings() do
      {:ok, %{mirror: %SymphonyElixir.Config.Schema.Mirror{enabled: true} = mirror}} ->
        [mirror_gateway_spec(mirror), mirror_supervisor_spec(mirror)]

      _ ->
        []
    end
  end

  defp mirror_gateway_spec(mirror) do
    {SymphonyElixir.Mirror.PlaneGateway,
     [
       name: SymphonyElixir.Mirror.PlaneGateway,
       mirror_config: mirror
     ]}
  end

  defp mirror_supervisor_spec(mirror) do
    opts =
      [
        gateway: SymphonyElixir.Mirror.PlaneGateway
      ]
      |> maybe_put_opt(:socket_path, mirror.socket_path)
      |> maybe_put_opt(:flush_interval_ms, mirror.flush_interval_ms)

    {SymphonyElixir.Mirror.Supervisor, opts}
  end

  defp maybe_put_opt(opts, _key, nil), do: opts
  defp maybe_put_opt(opts, key, value), do: Keyword.put(opts, key, value)
end
