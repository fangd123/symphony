defmodule SymphonyElixir.Mirror.IngestTest do
  use ExUnit.Case, async: false

  alias SymphonyElixir.Mirror.Ingest

  # Unix domain socket paths are capped near 108 bytes on Linux — use short /tmp names.
  defp tmp_sock do
    Path.join(System.tmp_dir!(), "sym-mirror-#{System.unique_integer([:positive])}.sock")
  end

  defp send_line(path, line) do
    {:ok, socket} =
      :gen_tcp.connect({:local, String.to_charlist(path)}, 0, [
        :binary,
        active: false,
        packet: :raw
      ])

    :ok = :gen_tcp.send(socket, line)
    :ok = :gen_tcp.close(socket)
  end

  defp start_ingest(path, writer) do
    start_supervised!({
      Ingest,
      [
        name: :"ingest_#{System.unique_integer([:positive])}",
        socket_path: path,
        writer: writer,
        task_supervisor: SymphonyElixir.TaskSupervisor
      ]
    })

    on_exit(fn -> File.rm(path) end)
  end

  defp wait_for(fun, attempts \\ 50) do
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

  test "accepts an NDJSON line and forwards a decoded event" do
    test_pid = self()
    path = tmp_sock()

    start_ingest(path, fn event -> send(test_pid, {:got, event}) end)
    wait_for(fn -> File.exists?(path) end)

    line =
      Jason.encode!(%{
        "session_id" => "abc",
        "source" => "codex",
        "kind" => "session_start"
      }) <> "\n"

    send_line(path, line)

    assert_receive {:got, event}, 1_000
    assert event.session_id == "abc"
    assert event.source == :codex
  end

  test "multiple lines in one write are handled in order" do
    test_pid = self()
    path = tmp_sock()
    start_ingest(path, fn event -> send(test_pid, {:got, event}) end)
    wait_for(fn -> File.exists?(path) end)

    lines =
      Enum.map_join(1..3, "", fn i ->
        Jason.encode!(%{
          "session_id" => "s#{i}",
          "source" => "codex",
          "kind" => "session_start"
        }) <> "\n"
      end)

    send_line(path, lines)

    Enum.each(1..3, fn i ->
      expected = "s#{i}"
      assert_receive {:got, %{session_id: ^expected}}, 1_000
    end)
  end

  test "rejects malformed JSON without crashing the acceptor" do
    test_pid = self()
    path = tmp_sock()
    start_ingest(path, fn event -> send(test_pid, {:got, event}) end)
    wait_for(fn -> File.exists?(path) end)

    send_line(path, "not json\n")

    send_line(
      path,
      Jason.encode!(%{"session_id" => "ok", "source" => "codex", "kind" => "session_start"}) <> "\n"
    )

    assert_receive {:got, %{session_id: "ok"}}, 1_000
  end

  test "refuses to start when the socket path is unwritable" do
    tmp = Path.join(System.tmp_dir!(), "sym-mirror-bogus-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    File.chmod!(tmp, 0o400)
    bogus = Path.join(tmp, "x.sock")

    spec = {Ingest, [name: :failing_ingest, socket_path: bogus, writer: fn _ -> :ok end]}

    assert {:error, _reason} = start_supervised(spec)
  after
    tmp = Path.join(System.tmp_dir!(), "sym-mirror-bogus-")
    System.tmp_dir!()
    |> File.ls!()
    |> Enum.filter(&String.starts_with?(&1, "sym-mirror-bogus-"))
    |> Enum.each(fn name ->
      full = Path.join(System.tmp_dir!(), name)
      _ = File.chmod(full, 0o700)
      File.rm_rf(full)
    end)

    _ = tmp
  end

  test "removes stale socket file before listening" do
    test_pid = self()
    path = tmp_sock()
    File.write!(path, "stale")

    start_ingest(path, fn event -> send(test_pid, {:got, event}) end)
    wait_for(fn -> File.exists?(path) end)

    line =
      Jason.encode!(%{
        "session_id" => "restart",
        "source" => "codex",
        "kind" => "session_start"
      }) <> "\n"

    send_line(path, line)
    assert_receive {:got, %{session_id: "restart"}}, 1_000
  end

  test "empty lines are silently ignored" do
    test_pid = self()
    path = tmp_sock()
    start_ingest(path, fn event -> send(test_pid, {:got, event}) end)
    wait_for(fn -> File.exists?(path) end)

    send_line(path, "\n")

    send_line(
      path,
      Jason.encode!(%{"session_id" => "still_ok", "source" => "codex", "kind" => "session_start"}) <> "\n"
    )

    assert_receive {:got, %{session_id: "still_ok"}}, 1_000
  end

  test "writer raising does not break subsequent lines" do
    test_pid = self()
    counter = :counters.new(1, [])

    path = tmp_sock()

    writer = fn _event ->
      n = :counters.get(counter, 1)
      :counters.add(counter, 1, 1)

      if n == 0 do
        raise "boom"
      else
        send(test_pid, :recovered)
      end
    end

    start_ingest(path, writer)
    wait_for(fn -> File.exists?(path) end)

    send_line(
      path,
      Jason.encode!(%{"session_id" => "a", "source" => "codex", "kind" => "session_start"}) <> "\n"
    )

    send_line(
      path,
      Jason.encode!(%{"session_id" => "b", "source" => "codex", "kind" => "session_start"}) <> "\n"
    )

    assert_receive :recovered, 1_000
  end
end
