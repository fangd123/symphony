defmodule SymphonyElixirWeb.Presenter do
  @moduledoc """
  Shared projections for the observability API and dashboard.
  """

  alias SymphonyElixir.{Config, Orchestrator, StatusDashboard}

  @spec state_payload(GenServer.name(), timeout()) :: map()
  def state_payload(orchestrator, snapshot_timeout_ms) do
    generated_at = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    case Orchestrator.snapshot(orchestrator, snapshot_timeout_ms) do
      %{} = snapshot ->
        %{
          generated_at: generated_at,
          counts: %{
            running: length(snapshot.running),
            retrying: length(snapshot.retrying)
          },
          running: Enum.map(snapshot.running, &running_entry_payload/1),
          retrying: Enum.map(snapshot.retrying, &retry_entry_payload/1),
          completed_codex_sessions:
            snapshot
            |> Map.get(:completed_codex_sessions, [])
            |> Enum.map(&completed_codex_session_payload/1),
          codex_totals: snapshot.codex_totals,
          rate_limits: snapshot.rate_limits
        }

      :timeout ->
        %{generated_at: generated_at, error: %{code: "snapshot_timeout", message: "Snapshot timed out"}}

      :unavailable ->
        %{generated_at: generated_at, error: %{code: "snapshot_unavailable", message: "Snapshot unavailable"}}
    end
  end

  @spec issue_payload(String.t(), GenServer.name(), timeout()) :: {:ok, map()} | {:error, :issue_not_found}
  def issue_payload(issue_identifier, orchestrator, snapshot_timeout_ms) when is_binary(issue_identifier) do
    case Orchestrator.snapshot(orchestrator, snapshot_timeout_ms) do
      %{} = snapshot ->
        running = Enum.find(snapshot.running, &(&1.identifier == issue_identifier))
        retry = Enum.find(snapshot.retrying, &(&1.identifier == issue_identifier))
        completed_sessions = completed_sessions_for_issue(snapshot, issue_identifier)

        if is_nil(running) and is_nil(retry) and completed_sessions == [] do
          {:error, :issue_not_found}
        else
          {:ok, issue_payload_body(issue_identifier, running, retry, completed_sessions)}
        end

      _ ->
        {:error, :issue_not_found}
    end
  end

  @spec refresh_payload(GenServer.name()) :: {:ok, map()} | {:error, :unavailable}
  def refresh_payload(orchestrator) do
    case Orchestrator.request_refresh(orchestrator) do
      :unavailable ->
        {:error, :unavailable}

      payload ->
        {:ok, Map.update!(payload, :requested_at, &DateTime.to_iso8601/1)}
    end
  end

  defp issue_payload_body(issue_identifier, running, retry, completed_sessions) do
    %{
      issue_identifier: issue_identifier,
      issue_id: issue_id_from_entries(running, retry, completed_sessions),
      status: issue_status(running, retry, completed_sessions),
      workspace: %{
        path: workspace_path(issue_identifier, running, retry, completed_sessions),
        host: workspace_host(running, retry, completed_sessions)
      },
      attempts: %{
        restart_count: restart_count(retry),
        current_retry_attempt: retry_attempt(retry)
      },
      running: running && running_issue_payload(running),
      retry: retry && retry_issue_payload(retry),
      completed_sessions: Enum.map(completed_sessions, &completed_codex_session_payload/1),
      logs: %{
        codex_session_logs: codex_session_logs(running, completed_sessions)
      },
      recent_events: recent_events_payload(running, completed_sessions),
      last_error: retry && retry.error,
      tracked: %{}
    }
  end

  defp issue_id_from_entries(running, retry, completed_sessions),
    do:
      (running && running.issue_id) ||
        (retry && retry.issue_id) ||
        completed_sessions |> List.last() |> entry_value(:issue_id)

  defp restart_count(retry), do: max(retry_attempt(retry) - 1, 0)
  defp retry_attempt(nil), do: 0
  defp retry_attempt(retry), do: retry.attempt || 0

  defp issue_status(nil, nil, _completed_sessions), do: "completed"
  defp issue_status(_running, nil, _completed_sessions), do: "running"
  defp issue_status(nil, _retry, _completed_sessions), do: "retrying"
  defp issue_status(_running, _retry, _completed_sessions), do: "running"

  defp running_entry_payload(entry) do
    %{
      issue_id: entry.issue_id,
      issue_identifier: entry.identifier,
      state: entry.state,
      worker_host: Map.get(entry, :worker_host),
      workspace_path: Map.get(entry, :workspace_path),
      session_id: entry.session_id,
      turn_count: Map.get(entry, :turn_count, 0),
      last_event: entry.last_codex_event,
      last_message: last_codex_message_payload(entry),
      started_at: iso8601(entry.started_at),
      last_event_at: iso8601(entry.last_codex_timestamp),
      codex_event_log: codex_event_log_payload(Map.get(entry, :codex_event_log, [])),
      tokens: %{
        input_tokens: entry.codex_input_tokens,
        output_tokens: entry.codex_output_tokens,
        total_tokens: entry.codex_total_tokens
      }
    }
  end

  defp retry_entry_payload(entry) do
    %{
      issue_id: entry.issue_id,
      issue_identifier: entry.identifier,
      attempt: entry.attempt,
      due_at: due_at_iso8601(entry.due_in_ms),
      error: entry.error,
      worker_host: Map.get(entry, :worker_host),
      workspace_path: Map.get(entry, :workspace_path)
    }
  end

  defp running_issue_payload(running) do
    %{
      worker_host: Map.get(running, :worker_host),
      workspace_path: Map.get(running, :workspace_path),
      session_id: running.session_id,
      turn_count: Map.get(running, :turn_count, 0),
      state: running.state,
      started_at: iso8601(running.started_at),
      last_event: running.last_codex_event,
      last_message: last_codex_message_payload(running),
      last_event_at: iso8601(running.last_codex_timestamp),
      codex_event_log: codex_event_log_payload(Map.get(running, :codex_event_log, [])),
      tokens: %{
        input_tokens: running.codex_input_tokens,
        output_tokens: running.codex_output_tokens,
        total_tokens: running.codex_total_tokens
      }
    }
  end

  defp completed_codex_session_payload(entry) do
    %{
      issue_id: entry.issue_id,
      issue_identifier: entry.identifier,
      state: entry.state,
      worker_host: Map.get(entry, :worker_host),
      workspace_path: Map.get(entry, :workspace_path),
      session_id: entry.session_id,
      turn_count: Map.get(entry, :turn_count, 0),
      started_at: iso8601(entry.started_at),
      completed_at: iso8601(entry.completed_at),
      last_event: entry.last_codex_event,
      last_message: last_codex_message_payload(entry),
      last_event_at: iso8601(entry.last_codex_timestamp),
      codex_event_log: codex_event_log_payload(Map.get(entry, :codex_event_log, [])),
      tokens: %{
        input_tokens: entry.codex_input_tokens,
        output_tokens: entry.codex_output_tokens,
        total_tokens: entry.codex_total_tokens
      }
    }
  end

  defp retry_issue_payload(retry) do
    %{
      attempt: retry.attempt,
      due_at: due_at_iso8601(retry.due_in_ms),
      error: retry.error,
      worker_host: Map.get(retry, :worker_host),
      workspace_path: Map.get(retry, :workspace_path)
    }
  end

  defp workspace_path(issue_identifier, running, retry, completed_sessions) do
    (running && Map.get(running, :workspace_path)) ||
      (retry && Map.get(retry, :workspace_path)) ||
      completed_sessions |> List.last() |> entry_value(:workspace_path) ||
      Path.join(Config.settings!().workspace.root, issue_identifier)
  end

  defp workspace_host(running, retry, completed_sessions) do
    (running && Map.get(running, :worker_host)) ||
      (retry && Map.get(retry, :worker_host)) ||
      completed_sessions |> List.last() |> entry_value(:worker_host)
  end

  defp recent_events_payload(running, completed_sessions) do
    running
    |> codex_session_logs(completed_sessions)
    |> Enum.reject(&is_nil(&1.at))
    |> Enum.take(-5)
  end

  defp codex_session_logs(running, completed_sessions) do
    completed_logs =
      completed_sessions
      |> Enum.flat_map(&(Map.get(&1, :codex_event_log, []) || []))
      |> codex_event_log_payload()

    running_logs =
      running
      |> case do
        nil -> []
        entry -> Map.get(entry, :codex_event_log, []) || []
      end
      |> codex_event_log_payload()

    completed_logs ++ running_logs
  end

  defp codex_event_log_payload(events) when is_list(events) do
    events
    |> Enum.map(fn event ->
      %{
        at: iso8601(entry_value(event, :at)),
        event: entry_value(event, :event),
        message: localize_codex_message(entry_value(event, :message)),
        session_id: entry_value(event, :session_id),
        turn_count: entry_value(event, :turn_count) || 0
      }
    end)
    |> coalesce_codex_stream_events()
  end

  defp codex_event_log_payload(_events), do: []

  defp coalesce_codex_stream_events(events) do
    events
    |> Enum.reduce([], &append_codex_event/2)
    |> Enum.reverse()
  end

  defp append_codex_event(event, [current | rest] = acc) do
    event = normalize_stream_event(event)

    case {stream_fragment(current), stream_fragment(event)} do
      {{kind, current_text}, {kind, next_text}} ->
        if same_stream_context?(current, event) do
          [%{current | at: event.at || current.at, message: format_stream_message(kind, current_text, next_text)} | rest]
        else
          [event | acc]
        end

      _ ->
        [event | acc]
    end
  end

  defp append_codex_event(event, acc), do: [normalize_stream_event(event) | acc]

  defp normalize_stream_event(event) do
    case stream_fragment(event) do
      {kind, text} -> %{event | message: format_stream_message(kind, text)}
      nil -> event
    end
  end

  defp same_stream_context?(left, right) do
    left.session_id == right.session_id and left.turn_count == right.turn_count
  end

  defp stream_fragment(%{message: message}) when is_binary(message) do
    raw_stream_fragment(message) || formatted_stream_fragment(message)
  end

  defp stream_fragment(_event), do: nil

  defp raw_stream_fragment(message) do
    prefixed_stream_fragment(message, stream_prefixes())
  end

  defp formatted_stream_fragment(message) do
    prefixed_stream_fragment(message, stream_label_prefixes())
  end

  defp prefixed_stream_fragment(message, prefixes) do
    Enum.find_value(prefixes, fn {prefix, kind} ->
      if String.starts_with?(message, prefix) do
        {kind, String.trim_leading(message, prefix)}
      end
    end)
  end

  defp stream_prefixes do
    [
      {"agent message content streaming: ", :agent_message},
      {"agent message streaming: ", :agent_message},
      {"reasoning summary streaming: ", :reasoning},
      {"reasoning content streaming: ", :reasoning},
      {"reasoning text streaming: ", :reasoning},
      {"reasoning streaming: ", :reasoning},
      {"plan streaming: ", :plan},
      {"command output streaming: ", :command_output},
      {"file change output streaming: ", :file_change_output}
    ]
  end

  defp localize_codex_message(nil), do: nil

  defp localize_codex_message(message) when is_binary(message) do
    message
    |> localize_stream_prefix()
    |> localize_known_codex_message()
  end

  defp localize_codex_message(message), do: message

  defp localize_stream_prefix(message) do
    case raw_stream_fragment(message) do
      {kind, text} -> format_stream_message(kind, text)
      nil -> message
    end
  end

  defp localize_known_codex_message(message) do
    cond do
      Regex.match?(~r/^session started(?: \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^session started(?: \((.+)\))?$/, "会话已开始")

      Regex.match?(~r/^thread started(?: \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^thread started(?: \((.+)\))?$/, "线程已开始")

      Regex.match?(~r/^turn started(?: \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^turn started(?: \((.+)\))?$/, "回合已开始")

      Regex.match?(~r/^turn completed(?: \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^turn completed(?: \((.+)\))?$/, "回合已完成")

      Regex.match?(~r/^turn failed(?:: (.+))?$/, message) ->
        replace_with_optional_detail(message, ~r/^turn failed(?:: (.+))?$/, "回合失败")

      message == "turn cancelled" ->
        "回合已取消"

      Regex.match?(~r/^turn diff updated(?: \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^turn diff updated(?: \((.+)\))?$/, "差异已更新")

      Regex.match?(~r/^plan updated(?: \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^plan updated(?: \((.+)\))?$/, "计划已更新")

      Regex.match?(~r/^thread token usage updated(?: \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^thread token usage updated(?: \((.+)\))?$/, "线程 token 用量已更新")

      Regex.match?(~r/^rate limits updated: (.+)$/, message) ->
        replace_with_colon_detail(message, ~r/^rate limits updated: (.+)$/, "速率限制已更新")

      Regex.match?(~r/^item started(?:: (.+)| \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^item started(?:: (.+)| \((.+)\))?$/, "条目已开始")

      Regex.match?(~r/^item completed(?:: (.+)| \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^item completed(?:: (.+)| \((.+)\))?$/, "条目已完成")

      Regex.match?(~r/^dynamic tool call requested(?: \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^dynamic tool call requested(?: \((.+)\))?$/, "动态工具调用已请求")

      Regex.match?(~r/^dynamic tool call completed(?: \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^dynamic tool call completed(?: \((.+)\))?$/, "动态工具调用已完成")

      Regex.match?(~r/^dynamic tool call failed(?: \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^dynamic tool call failed(?: \((.+)\))?$/, "动态工具调用失败")

      Regex.match?(~r/^command approval requested(?: \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^command approval requested(?: \((.+)\))?$/, "命令审批已请求")

      Regex.match?(~r/^file change approval requested(?: \((.+)\))?$/, message) ->
        replace_with_optional_detail(message, ~r/^file change approval requested(?: \((.+)\))?$/, "文件变更审批已请求")

      Regex.match?(~r/^tool requires user input(?:: (.+))?$/, message) ->
        replace_with_colon_detail(message, ~r/^tool requires user input(?:: (.+))?$/, "工具需要用户输入")

      message == "reasoning update" ->
        "推理已更新"

      Regex.match?(~r/^reasoning update: (.+)$/, message) ->
        replace_with_colon_detail(message, ~r/^reasoning update: (.+)$/, "推理已更新")

      message == "command output streaming" ->
        "命令输出"

      message == "file change output streaming" ->
        "文件变更输出"

      true ->
        message
    end
  end

  defp replace_with_optional_detail(message, regex, label) do
    detail =
      regex
      |> Regex.run(message, capture: :all_but_first)
      |> case do
        nil -> nil
        captures -> Enum.find(captures, &(&1 not in [nil, ""]))
      end

    if detail, do: "#{label} (#{localize_detail(detail)})", else: label
  end

  defp replace_with_colon_detail(message, regex, label) do
    detail =
      regex
      |> Regex.run(message, capture: :all_but_first)
      |> case do
        nil -> nil
        captures -> Enum.find(captures, &(&1 not in [nil, ""]))
      end

    if detail, do: "#{label}: #{localize_detail(detail)}", else: label
  end

  defp localize_detail(detail) do
    detail
    |> String.replace("completed", "已完成")
    |> String.replace("failed", "失败")
    |> String.replace("cancelled", "已取消")
    |> String.replace("lines", "行")
    |> String.replace("steps", "步")
    |> String.replace("files", "个文件")
    |> String.replace("primary", "主限制")
    |> String.replace("secondary", "次限制")
    |> String.replace("used", "已使用")
  end

  defp stream_label_prefixes do
    [
      {"助手消息: ", :agent_message},
      {"推理: ", :reasoning},
      {"计划: ", :plan},
      {"命令输出: ", :command_output},
      {"文件变更输出: ", :file_change_output},
      {"Agent message: ", :agent_message},
      {"Reasoning: ", :reasoning},
      {"Plan: ", :plan},
      {"Command output: ", :command_output},
      {"File change output: ", :file_change_output}
    ]
  end

  defp format_stream_message(kind, text), do: "#{stream_label(kind)}: #{text}"

  defp format_stream_message(kind, current_text, next_text) do
    "#{stream_label(kind)}: #{append_stream_fragment(current_text, next_text)}"
  end

  defp stream_label(:agent_message), do: "助手消息"
  defp stream_label(:reasoning), do: "推理"
  defp stream_label(:plan), do: "计划"
  defp stream_label(:command_output), do: "命令输出"
  defp stream_label(:file_change_output), do: "文件变更输出"

  defp append_stream_fragment(current_text, next_text) do
    current_text = strip_stream_label(current_text)
    next_text = strip_stream_label(next_text)

    cond do
      current_text == "" -> next_text
      next_text == "" -> current_text
      String.match?(next_text, ~r/^\s/) -> current_text <> next_text
      String.match?(current_text, ~r/\s$/) -> current_text <> next_text
      String.ends_with?(current_text, "`") -> current_text <> next_text
      String.starts_with?(next_text, "`") and inline_code_open?(current_text) -> current_text <> next_text
      String.starts_with?(next_text, "`") -> current_text <> " " <> next_text
      String.match?(next_text, ~r/^['’][[:alnum:]]/) -> current_text <> next_text
      cjk_adjacent?(current_text, next_text) -> current_text <> next_text
      suffix_fragment?(current_text, next_text) -> current_text <> next_text
      String.match?(next_text, ~r/^[\.,;:!\?\)\]\}]/) -> current_text <> next_text
      String.match?(current_text, ~r/[\(\[\{\/-]$/) -> current_text <> next_text
      true -> current_text <> " " <> next_text
    end
  end

  defp inline_code_open?(text) when is_binary(text) do
    text
    |> String.graphemes()
    |> Enum.count(&(&1 == "`"))
    |> rem(2) == 1
  end

  defp cjk_adjacent?(current_text, next_text) do
    String.match?(current_text, ~r/[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]$/u) or
      String.match?(next_text, ~r/^[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]/u)
  end

  defp suffix_fragment?(current_text, next_text) do
    String.match?(current_text, ~r/[[:lower:]]$/) and
      String.match?(next_text, ~r/^(ly|ing|ed|er|ers|s|es|ment|tion|ions|able|ible|ness|less|ful|fully|ally)$/)
  end

  defp strip_stream_label(text) when is_binary(text) do
    case String.split(text, ": ", parts: 2) do
      [label, rest]
      when label in [
             "助手消息",
             "推理",
             "计划",
             "命令输出",
             "文件变更输出",
             "Agent message",
             "Reasoning",
             "Plan",
             "Command output",
             "File change output"
           ] ->
        rest

      _ ->
        text
    end
  end

  defp completed_sessions_for_issue(snapshot, issue_identifier) do
    snapshot
    |> Map.get(:completed_codex_sessions, [])
    |> Enum.filter(&(entry_value(&1, :identifier) == issue_identifier))
  end

  defp entry_value(nil, _key), do: nil

  defp entry_value(entry, key) when is_map(entry) do
    Map.get(entry, key) || Map.get(entry, Atom.to_string(key))
  end

  defp last_codex_message_payload(entry) do
    entry
    |> Map.get(:codex_event_log, [])
    |> codex_event_log_payload()
    |> List.last()
    |> case do
      %{message: message} when is_binary(message) -> message
      _ -> summarize_message(entry.last_codex_message)
    end
  end

  defp summarize_message(nil), do: nil
  defp summarize_message(message), do: StatusDashboard.humanize_codex_message(message)

  defp due_at_iso8601(due_in_ms) when is_integer(due_in_ms) do
    DateTime.utc_now()
    |> DateTime.add(div(due_in_ms, 1_000), :second)
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end

  defp due_at_iso8601(_due_in_ms), do: nil

  defp iso8601(%DateTime{} = datetime) do
    datetime
    |> DateTime.truncate(:second)
    |> DateTime.to_iso8601()
  end

  defp iso8601(_datetime), do: nil
end
