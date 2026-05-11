defmodule SymphonyElixir.Mirror.ProbeIntegrationTest do
  @moduledoc """
  End-to-end test for the Python mirror probe against the Elixir Ingest.

  Runs the real `priv/mirror/hooks/mirror_hook.py` as a subprocess with
  synthetic Claude Code / Codex hook payloads on stdin, pointed at a real UDS
  listener. Proves the probe's output matches what Ingest expects.

  Skipped when `python3` is not on PATH — the probe is a separate artifact and
  should not force a Python dependency on contributors who only touch Elixir.
  """

  use ExUnit.Case, async: false

  alias SymphonyElixir.Mirror.Ingest

  @probe_path Path.expand("../../../priv/mirror/hooks/mirror_hook.py", __DIR__)

  setup_all do
    if python3_available?() do
      :ok
    else
      {:skip, "python3 not on PATH"}
    end
  end

  defp python3_available?, do: System.find_executable("python3") != nil

  defp tmp_sock do
    Path.join(System.tmp_dir!(), "sym-probe-#{System.unique_integer([:positive])}.sock")
  end

  defp start_listener do
    test_pid = self()
    socket_path = tmp_sock()

    start_supervised!(
      {Ingest,
       [
         name: :"probe_ingest_#{System.unique_integer([:positive])}",
         socket_path: socket_path,
         writer: fn event -> send(test_pid, {:got, event}) end,
         task_supervisor: SymphonyElixir.TaskSupervisor
       ]}
    )

    on_exit(fn -> File.rm(socket_path) end)
    wait_for(fn -> File.exists?(socket_path) end)
    socket_path
  end

  defp wait_for(fun, attempts \\ 100) do
    if fun.() do
      :ok
    else
      if attempts == 0 do
        flunk("waited too long")
      else
        Process.sleep(10)
        wait_for(fun, attempts - 1)
      end
    end
  end

  defp run_probe(payload, socket_path, extra_env \\ %{}) do
    run_probe_raw(Jason.encode!(payload), socket_path, extra_env)
  end

  defp run_probe_raw(stdin_data, socket_path, extra_env \\ %{}) do
    input_path =
      Path.join(System.tmp_dir!(), "sym-probe-in-#{System.unique_integer([:positive])}.txt")

    File.write!(input_path, stdin_data)

    env =
      Map.merge(
        %{
          "SYMPHONY_MIRROR_SOCKET" => socket_path,
          "SYMPHONY_MIRROR_DEBUG" => "1"
        },
        extra_env
      )

    try do
      python = System.find_executable("python3")
      sh = System.find_executable("sh")

      # Redirect stdin from the temp file so Python sees a clean EOF when done.
      cmd =
        "exec #{python} " <>
          Enum.map_join([@probe_path], " ", &shell_escape/1) <>
          " < " <> shell_escape(input_path)

      {_out, status} =
        System.cmd(sh, ["-c", cmd],
          env: Map.to_list(env),
          stderr_to_stdout: true
        )

      status
    after
      File.rm(input_path)
    end
  end

  defp shell_escape(str) do
    "'" <> String.replace(str, "'", "'\\''") <> "'"
  end

  test "claude PreToolUse becomes a tool_call event" do
    socket_path = start_listener()

    payload = %{
      "session_id" => "claude-session-1",
      "transcript_path" => "/tmp/ignore.jsonl",
      "cwd" => "/home/ubuntu/demo",
      "permission_mode" => "default",
      "hook_event_name" => "PreToolUse",
      "tool_name" => "Bash",
      "tool_use_id" => "toolu_1",
      "tool_input" => %{"command" => "ls", "description" => "list files"}
    }

    assert 0 = run_probe(payload, socket_path)

    assert_receive {:got, event}, 2_000
    assert event.source == :claude_code
    assert event.kind == :tool_call
    assert event.session_id == "claude-session-1"
    assert event.cwd == "/home/ubuntu/demo"
    assert event.payload["name"] == "Bash"
    assert event.payload["tool_use_id"] == "toolu_1"
    assert event.payload["args"] == %{"command" => "ls", "description" => "list files"}
  end

  test "claude PostToolUse with non-zero exit_code becomes tool_result error" do
    socket_path = start_listener()

    payload = %{
      "session_id" => "claude-err",
      "cwd" => "/tmp",
      "permission_mode" => "default",
      "hook_event_name" => "PostToolUse",
      "tool_name" => "Bash",
      "tool_use_id" => "toolu_2",
      "tool_input" => %{"command" => "false"},
      "tool_response" => %{"exit_code" => 1, "output" => "oops\nmore"}
    }

    assert 0 = run_probe(payload, socket_path)

    assert_receive {:got, event}, 2_000
    assert event.kind == :tool_result
    assert event.payload["status"] == "error"
    assert event.payload["summary"] == "oops"
  end

  test "codex UserPromptSubmit is detected by turn_id and sent as user_prompt" do
    socket_path = start_listener()

    payload = %{
      "session_id" => "codex-1",
      "cwd" => "/home/ubuntu/repo",
      "hook_event_name" => "UserPromptSubmit",
      "model" => "gpt-5",
      "turn_id" => "turn-1",
      "prompt" => "fix the bug"
    }

    assert 0 = run_probe(payload, socket_path)

    assert_receive {:got, event}, 2_000
    assert event.source == :codex
    assert event.kind == :user_prompt
    assert event.payload["text"] == "fix the bug"
  end

  test "codex Stop maps to session_end" do
    socket_path = start_listener()

    payload = %{
      "session_id" => "codex-stop",
      "cwd" => "/home/ubuntu/repo",
      "hook_event_name" => "Stop",
      "model" => "gpt-5",
      "turn_id" => "turn-1",
      "stop_hook_active" => false,
      "last_assistant_message" => "done"
    }

    assert 0 = run_probe(payload, socket_path)

    assert_receive {:got, event}, 2_000
    assert event.kind == :session_end
    assert event.source == :codex
    assert event.payload["last_assistant_message"] == "done"
  end

  test "SYMPHONY_ISSUE env propagates as issue_hint" do
    socket_path = start_listener()

    payload = %{
      "session_id" => "with-issue",
      "cwd" => "/tmp",
      "hook_event_name" => "SessionStart",
      "source" => "startup",
      "model" => "claude",
      "permission_mode" => "default"
    }

    assert 0 = run_probe(payload, socket_path, %{"SYMPHONY_ISSUE" => "FOO-42"})

    assert_receive {:got, event}, 2_000
    assert event.issue_hint == %{id: nil, identifier: "FOO-42", from: "env"}
  end

  test "unknown hook_event_name is dropped silently" do
    socket_path = start_listener()

    payload = %{
      "session_id" => "x",
      "cwd" => "/tmp",
      "hook_event_name" => "FutureEvent",
      "model" => "whatever"
    }

    assert 0 = run_probe(payload, socket_path)
    refute_receive {:got, _}, 300
  end

  test "missing socket does not crash the probe" do
    payload = %{
      "session_id" => "abc",
      "cwd" => "/tmp",
      "hook_event_name" => "SessionStart",
      "model" => "claude",
      "permission_mode" => "default"
    }

    ghost = Path.join(System.tmp_dir!(), "does-not-exist-#{System.unique_integer([:positive])}.sock")
    assert 0 = run_probe(payload, ghost)
  end

  test "malformed JSON on stdin does not crash the probe" do
    socket_path = start_listener()
    assert 0 = run_probe_raw("this is not json", socket_path)
    refute_receive {:got, _}, 200
  end

  test "empty stdin is a no-op" do
    socket_path = start_listener()
    assert 0 = run_probe_raw("", socket_path)
    refute_receive {:got, _}, 200
  end

  test "SYMPHONY_MIRROR_SOURCE overrides autodetection" do
    socket_path = start_listener()

    payload = %{
      "session_id" => "override-src",
      "cwd" => "/tmp",
      "hook_event_name" => "SessionStart",
      "source" => "startup",
      "model" => "claude",
      "permission_mode" => "default"
    }

    assert 0 = run_probe(payload, socket_path, %{"SYMPHONY_MIRROR_SOURCE" => "codex"})

    assert_receive {:got, event}, 2_000
    assert event.source == :codex
  end
end
