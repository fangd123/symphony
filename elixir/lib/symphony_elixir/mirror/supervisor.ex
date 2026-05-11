defmodule SymphonyElixir.Mirror.Supervisor do
  @moduledoc """
  Top-level supervisor for the mirror subsystem.

  Owns the WorkpadWriter and the Ingest listener. The ingest writer function
  forwards events to the writer, which owns the session store.

  Not started by default. Hosts wire it in under their own supervision tree when
  mirror is configured in workflow. The subsystem is entirely side-channel: if
  it crashes, Symphony's core dispatch loop continues unaffected.
  """

  use Supervisor

  alias SymphonyElixir.Mirror.{Ingest, WorkpadWriter}

  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    Supervisor.start_link(__MODULE__, opts, name: name)
  end

  @impl true
  def init(opts) do
    gateway = Keyword.fetch!(opts, :gateway)
    writer_name = Keyword.get(opts, :writer_name, WorkpadWriter)
    ingest_name = Keyword.get(opts, :ingest_name, Ingest)
    flush_interval_ms = Keyword.get(opts, :flush_interval_ms)
    socket_path = Keyword.get(opts, :socket_path)

    writer_opts =
      [name: writer_name, gateway: gateway]
      |> maybe_put(:flush_interval_ms, flush_interval_ms)

    ingest_opts =
      [
        name: ingest_name,
        writer: fn event -> WorkpadWriter.push(writer_name, event) end
      ]
      |> maybe_put(:socket_path, socket_path)

    children = [
      {WorkpadWriter, writer_opts},
      {Ingest, ingest_opts}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)
end
