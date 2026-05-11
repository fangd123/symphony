defmodule SymphonyElixir.Mirror.Ingest do
  @moduledoc """
  Accepts NDJSON mirror events over a Unix domain socket.

  One line in → one event pushed to the configured writer. The socket path is
  pinned to 0600 permissions so only the owning user can push events; probes
  never authenticate beyond filesystem permissions.

  The listener is resilient: a malformed line is logged and dropped. A crashing
  connection handler runs as a supervised task so the acceptor stays up.
  """

  use GenServer

  require Logger

  alias SymphonyElixir.Mirror.Event

  @default_socket_path "~/.symphony/mirror.sock"

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @spec socket_path(keyword()) :: String.t()
  def socket_path(opts) do
    opts
    |> Keyword.get(:socket_path, @default_socket_path)
    |> Path.expand()
  end

  @impl true
  def init(opts) do
    writer = Keyword.fetch!(opts, :writer)
    task_supervisor = Keyword.get(opts, :task_supervisor, SymphonyElixir.TaskSupervisor)
    path = socket_path(opts)

    with :ok <- ensure_parent_dir(path),
         :ok <- remove_stale_socket(path),
         {:ok, listen} <- open_listener(path),
         :ok <- File.chmod(path, 0o600) do
      Process.flag(:trap_exit, true)
      acceptor = spawn_link(fn -> accept_loop(listen, writer, task_supervisor) end)

      state = %{
        listen: listen,
        path: path,
        writer: writer,
        task_supervisor: task_supervisor,
        acceptor: acceptor
      }

      {:ok, state}
    else
      {:error, reason} -> {:stop, {:ingest_start_failed, reason}}
    end
  end

  @impl true
  def handle_info({:EXIT, pid, reason}, %{acceptor: pid} = state) do
    Logger.warning("Mirror ingest acceptor exited: #{inspect(reason)}")
    acceptor = spawn_link(fn -> accept_loop(state.listen, state.writer, state.task_supervisor) end)
    {:noreply, %{state | acceptor: acceptor}}
  end

  def handle_info({:EXIT, _pid, _reason}, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    _ = :gen_tcp.close(state.listen)
    _ = File.rm(state.path)
    :ok
  end

  # Acceptor loop (runs in a linked spawned process so gen_tcp:accept can block)

  defp accept_loop(listen, writer, task_supervisor) do
    case :gen_tcp.accept(listen) do
      {:ok, socket} ->
        {:ok, pid} =
          Task.Supervisor.start_child(task_supervisor, fn -> serve(socket, writer) end)

        case :gen_tcp.controlling_process(socket, pid) do
          :ok -> :ok
          {:error, reason} -> Logger.warning("Mirror ingest controlling_process error: #{inspect(reason)}")
        end

        accept_loop(listen, writer, task_supervisor)

      {:error, :closed} ->
        :ok

      {:error, reason} ->
        Logger.warning("Mirror ingest accept error: #{inspect(reason)}")
        :timer.sleep(500)
        accept_loop(listen, writer, task_supervisor)
    end
  end

  @doc false
  @spec serve(:gen_tcp.socket(), (Event.t() -> any())) :: :ok
  def serve(socket, writer) do
    :ok = :inet.setopts(socket, packet: :line, active: false, mode: :binary)
    loop(socket, writer)
  end

  defp loop(socket, writer) do
    case :gen_tcp.recv(socket, 0) do
      {:ok, line} ->
        handle_line(line, writer)
        loop(socket, writer)

      {:error, :closed} ->
        :ok

      {:error, reason} ->
        Logger.debug("Mirror ingest connection closed: #{inspect(reason)}")
        :ok
    end
  end

  defp handle_line(line, writer) do
    case Event.decode(line) do
      {:ok, %Event{} = event} ->
        safe_push(writer, event)

      {:error, :empty} ->
        :ok

      {:error, reason} ->
        Logger.warning("Mirror ingest rejected line: #{inspect(reason)}")
    end
  end

  defp safe_push(writer, event) do
    writer.(event)
  rescue
    error ->
      Logger.warning("Mirror ingest writer raised: #{inspect(error)}")
  end

  defp ensure_parent_dir(path) do
    path
    |> Path.dirname()
    |> File.mkdir_p()
  end

  defp remove_stale_socket(path) do
    case File.lstat(path) do
      {:ok, _stat} -> File.rm(path)
      {:error, :enoent} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp open_listener(path) do
    :gen_tcp.listen(0,
      ifaddr: {:local, path},
      mode: :binary,
      active: false,
      packet: :line,
      reuseaddr: true
    )
  end
end
