defmodule SymphonyElixir.Mirror.WorkpadRenderer do
  @moduledoc """
  Render a mirror session into the `## Codex Workpad` Markdown expected by Plane.

  The first line preserves `## Codex Workpad` for tool compatibility with the
  existing Symphony/Codex workpad protocol. A `### Live Session` subsection is
  appended so downstream readers can tell this workpad is machine-mirrored
  rather than authored by an interactive agent turn.
  """

  alias SymphonyElixir.Mirror.SessionStore

  @header "## Codex Workpad"
  @max_prompt_chars 400
  @max_tool_arg_chars 120

  @spec render(SessionStore.session(), keyword()) :: String.t()
  def render(session, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    sections =
      [
        @header,
        "",
        "### Live Session (mirrored)",
        "",
        summary_lines(session, now),
        "",
        prompt_section(session),
        tool_section(session),
        errors_section(session)
      ]
      |> Enum.reject(&is_nil/1)

    sections
    |> Enum.intersperse("\n")
    |> IO.iodata_to_binary()
    |> String.trim_trailing()
    |> Kernel.<>("\n")
  end

  defp summary_lines(session, now) do
    status =
      case session.ended_at do
        nil -> "running"
        _ -> "ended"
      end

    [
      "- Source: `#{session.source}`",
      "- Session: `#{session.session_id}`",
      "- Status: #{status}",
      "- CWD: #{cwd_line(session.cwd)}",
      "- Started: #{format_ts(session.started_at)}",
      "- Last event: #{format_ts(session.last_event_at)} (#{ago(session.last_event_at, now)})",
      "- Events observed: #{session.event_count}"
    ]
    |> Enum.intersperse("\n")
    |> IO.iodata_to_binary()
  end

  defp cwd_line(nil), do: "_not reported_"
  defp cwd_line(cwd), do: "`#{cwd}`"

  defp prompt_section(%{last_prompt: nil}), do: nil

  defp prompt_section(%{last_prompt: prompt}) do
    [
      "### Last user prompt",
      "",
      "> " <> truncate(prompt, @max_prompt_chars) |> wrap_blockquote()
    ]
    |> Enum.intersperse("\n")
    |> IO.iodata_to_binary()
  end

  defp tool_section(%{current_tool: nil, recent_tools: []}), do: nil

  defp tool_section(session) do
    current =
      case session.current_tool do
        nil -> []
        tool -> ["- in_progress `#{tool.name}` — started #{format_ts(tool.started_at)}"]
      end

    recent =
      session.recent_tools
      |> Enum.map(fn tool ->
        arg_hint = tool_arg_hint(tool)
        "- #{tool.status} `#{tool.name}`#{arg_hint} — #{format_ts(tool.finished_at)}"
      end)

    [
      "### Tool activity",
      "",
      Enum.concat(current, recent)
      |> Enum.intersperse("\n")
      |> IO.iodata_to_binary()
    ]
    |> Enum.intersperse("\n")
    |> IO.iodata_to_binary()
  end

  defp errors_section(%{recent_errors: []}), do: nil

  defp errors_section(session) do
    lines =
      session.recent_errors
      |> Enum.map(fn err -> "- #{format_ts(err.at)} — #{err.message}" end)
      |> Enum.intersperse("\n")
      |> IO.iodata_to_binary()

    [
      "### Recent errors",
      "",
      lines
    ]
    |> Enum.intersperse("\n")
    |> IO.iodata_to_binary()
  end

  defp tool_arg_hint(%{args: args}) when is_map(args) and map_size(args) > 0 do
    preview =
      args
      |> Enum.map_join(", ", fn {k, v} -> "#{k}=#{inspect_truncated(v)}" end)
      |> truncate(@max_tool_arg_chars)

    " (" <> preview <> ")"
  end

  defp tool_arg_hint(_), do: ""

  defp inspect_truncated(value) do
    value
    |> inspect(limit: 2, printable_limit: 40)
    |> truncate(40)
  end

  defp truncate(string, limit) when is_binary(string) do
    if String.length(string) <= limit do
      string
    else
      String.slice(string, 0, limit) <> "…"
    end
  end

  defp wrap_blockquote(string) do
    string
    |> String.split("\n")
    |> Enum.map_join("\n> ", & &1)
  end

  defp format_ts(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp format_ts(_), do: "_unknown_"

  defp ago(%DateTime{} = past, %DateTime{} = now) do
    seconds = DateTime.diff(now, past, :second)

    cond do
      seconds < 0 -> "just now"
      seconds < 60 -> "#{seconds}s ago"
      seconds < 3600 -> "#{div(seconds, 60)}m ago"
      true -> "#{div(seconds, 3600)}h ago"
    end
  end

  defp ago(_, _), do: "unknown"
end
