defmodule SymphonyElixir.Mirror.EventTest do
  use ExUnit.Case, async: true

  alias SymphonyElixir.Mirror.Event

  describe "decode/1" do
    test "parses a valid line with all fields" do
      ts = "2026-05-11T12:34:56Z"

      json =
        Jason.encode!(%{
          "ts" => ts,
          "source" => "claude_code",
          "session_id" => "abc",
          "kind" => "tool_call",
          "cwd" => "/tmp/x",
          "issue_hint" => %{"identifier" => "FOO-1", "from" => "env"},
          "payload" => %{"name" => "Bash", "args" => %{"cmd" => "ls"}}
        })

      assert {:ok, event} = Event.decode(json)
      assert event.source == :claude_code
      assert event.session_id == "abc"
      assert event.kind == :tool_call
      assert event.cwd == "/tmp/x"
      assert event.issue_hint.identifier == "FOO-1"
      assert event.issue_hint.from == "env"
      assert event.issue_hint.id == nil
      assert event.payload == %{"name" => "Bash", "args" => %{"cmd" => "ls"}}
      assert DateTime.to_iso8601(event.ts) =~ "2026-05-11T12:34:56"
    end

    test "rejects empty lines" do
      assert {:error, :empty} = Event.decode("   \n")
      assert {:error, :empty} = Event.decode("")
    end

    test "rejects non-JSON" do
      assert {:error, {:invalid_json, _}} = Event.decode("not json")
    end

    test "rejects JSON that is not an object" do
      assert {:error, :not_an_object} = Event.decode("[]")
      assert {:error, :not_an_object} = Event.decode("42")
    end

    test "requires session_id" do
      line = Jason.encode!(%{"source" => "codex", "kind" => "session_start"})
      assert {:error, {:missing_field, "session_id"}} = Event.decode(line)
    end

    test "requires source" do
      line = Jason.encode!(%{"session_id" => "abc", "kind" => "session_start"})
      assert {:error, {:missing_field, "source"}} = Event.decode(line)
    end

    test "requires kind" do
      line = Jason.encode!(%{"session_id" => "abc", "source" => "codex"})
      assert {:error, {:missing_field, "kind"}} = Event.decode(line)
    end

    test "unknown source decodes to :unknown" do
      line =
        Jason.encode!(%{
          "session_id" => "abc",
          "source" => "mysterious",
          "kind" => "session_start"
        })

      assert {:ok, event} = Event.decode(line)
      assert event.source == :unknown
    end

    test "unknown kind decodes to :unknown" do
      line =
        Jason.encode!(%{
          "session_id" => "abc",
          "source" => "codex",
          "kind" => "future_event"
        })

      assert {:ok, event} = Event.decode(line)
      assert event.kind == :unknown
    end

    test "missing ts falls back to utc_now" do
      line =
        Jason.encode!(%{
          "session_id" => "abc",
          "source" => "codex",
          "kind" => "session_start"
        })

      before = DateTime.utc_now()
      assert {:ok, event} = Event.decode(line)
      after_ts = DateTime.utc_now()

      assert DateTime.compare(event.ts, before) in [:eq, :gt]
      assert DateTime.compare(event.ts, after_ts) in [:eq, :lt]
    end

    test "malformed ts falls back to utc_now without crashing" do
      line =
        Jason.encode!(%{
          "session_id" => "abc",
          "source" => "codex",
          "kind" => "session_start",
          "ts" => "not a timestamp"
        })

      assert {:ok, event} = Event.decode(line)
      assert %DateTime{} = event.ts
    end

    test "blank cwd normalizes to nil" do
      line =
        Jason.encode!(%{
          "session_id" => "abc",
          "source" => "codex",
          "kind" => "session_start",
          "cwd" => ""
        })

      assert {:ok, event} = Event.decode(line)
      assert event.cwd == nil
    end

    test "non-map issue_hint normalizes to nil" do
      line =
        Jason.encode!(%{
          "session_id" => "abc",
          "source" => "codex",
          "kind" => "session_start",
          "issue_hint" => "not a map"
        })

      assert {:ok, event} = Event.decode(line)
      assert event.issue_hint == nil
    end

    test "numeric source field is treated as missing" do
      line =
        Jason.encode!(%{
          "session_id" => "abc",
          "source" => 42,
          "kind" => "session_start"
        })

      assert {:error, {:missing_field, "source"}} = Event.decode(line)
    end

    test "ts with timezone offset decodes" do
      line =
        Jason.encode!(%{
          "ts" => "2026-05-11T14:00:00+02:00",
          "session_id" => "abc",
          "source" => "codex",
          "kind" => "session_start"
        })

      assert {:ok, event} = Event.decode(line)
      # Normalized to UTC
      assert event.ts.hour == 12
    end

    test "payload defaults to empty map when missing" do
      line =
        Jason.encode!(%{
          "session_id" => "abc",
          "source" => "codex",
          "kind" => "session_start"
        })

      assert {:ok, event} = Event.decode(line)
      assert event.payload == %{}
    end
    test "numeric ts is coerced via the catch-all fallback" do
      # Triggers the parse_ts/1 fallback clause that matches non-binary, non-nil input.
      assert {:ok, event} =
               Event.from_map(%{
                 "session_id" => "abc",
                 "source" => "codex",
                 "kind" => "session_start",
                 "ts" => 12_345
               })

      assert %DateTime{} = event.ts
    end
  end

  describe "from_map/1" do
    test "accepts already decoded maps" do
      assert {:ok, event} =
               Event.from_map(%{
                 "session_id" => "abc",
                 "source" => "claude_code",
                 "kind" => "error",
                 "payload" => %{"message" => "boom"}
               })

      assert event.kind == :error
      assert event.payload == %{"message" => "boom"}
    end
  end
end
