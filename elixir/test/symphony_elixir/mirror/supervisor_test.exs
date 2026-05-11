defmodule SymphonyElixir.Mirror.SupervisorTest do
  use ExUnit.Case, async: false

  alias SymphonyElixir.Mirror.{FakeGateway, Supervisor, WorkpadWriter}

  defp tmp_sock do
    Path.join(System.tmp_dir!(), "sym-mirror-sup-#{System.unique_integer([:positive])}.sock")
  end

  defp wait_for(fun, attempts \\ 100) do
    if fun.() do
      :ok
    else
      if attempts == 0 do
        flunk("condition never became true")
      else
        Process.sleep(10)
        wait_for(fun, attempts - 1)
      end
    end
  end

  test "wires ingest socket through to writer" do
    start_supervised!(FakeGateway)
    FakeGateway.reset()

    socket_path = tmp_sock()
    on_exit(fn -> File.rm(socket_path) end)
    writer_name = :"w_#{System.unique_integer([:positive])}"
    ingest_name = :"i_#{System.unique_integer([:positive])}"

    start_supervised!(
      {Supervisor,
       [
         gateway: FakeGateway,
         writer_name: writer_name,
         ingest_name: ingest_name,
         socket_path: socket_path,
         flush_interval_ms: 0
       ]}
    )

    wait_for(fn -> File.exists?(socket_path) end)

    {:ok, sock} =
      :gen_tcp.connect({:local, String.to_charlist(socket_path)}, 0, [
        :binary,
        active: false,
        packet: :raw
      ])

    line =
      Jason.encode!(%{
        "session_id" => "end-to-end",
        "source" => "codex",
        "kind" => "session_end"
      }) <> "\n"

    :ok = :gen_tcp.send(sock, line)
    :ok = :gen_tcp.close(sock)

    wait_for(fn ->
      Enum.any?(FakeGateway.calls(), fn {id, _} -> id == "end-to-end" end)
    end)

    assert is_pid(Process.whereis(writer_name))
    assert is_pid(Process.whereis(ingest_name))
  end

  test "maybe_put skips keys whose value is nil (default fallback path)" do
    start_supervised!(FakeGateway)

    socket_path = tmp_sock()
    on_exit(fn -> File.rm(socket_path) end)
    writer_name = :"w_def_#{System.unique_integer([:positive])}"
    ingest_name = :"i_def_#{System.unique_integer([:positive])}"

    start_supervised!(
      {Supervisor,
       [
         gateway: FakeGateway,
         writer_name: writer_name,
         ingest_name: ingest_name,
         socket_path: socket_path
       ]}
    )

    wait_for(fn -> File.exists?(socket_path) end)
    assert is_pid(Process.whereis(writer_name))
    WorkpadWriter.snapshot(writer_name)
  end
end
