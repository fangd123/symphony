defmodule SymphonyElixir.Plane.Client do
  @moduledoc """
  Plane REST client for polling work items.
  """

  require Logger

  alias SymphonyElixir.{Config, Linear.Issue}

  @page_size 50
  @max_error_body_log_bytes 1_000

  @spec fetch_candidate_issues() :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_candidate_issues do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker(tracker) do
      fetch_issues_by_states(tracker.active_states)
    end
  end

  @spec fetch_issues_by_states([String.t()]) :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_issues_by_states(state_names) when is_list(state_names) do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker(tracker),
         {:ok, states} <- list_states(),
         wanted_state_ids <- state_ids_for_names(states, state_names) do
      case wanted_state_ids do
        [] -> {:ok, []}
        ids -> do_fetch_work_items(tracker, states, ids, nil, [])
      end
    end
  end

  @spec fetch_issue_states_by_ids([String.t()]) :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_issue_states_by_ids(issue_ids) when is_list(issue_ids) do
    tracker = Config.settings!().tracker
    ids = Enum.uniq(issue_ids)

    with :ok <- validate_tracker(tracker) do
      ids
      |> Enum.reduce_while({:ok, []}, fn issue_id, {:ok, acc} ->
        case get_work_item(tracker, issue_id) do
          {:ok, %Issue{} = issue} -> {:cont, {:ok, [issue | acc]}}
          {:error, {:plane_api_status, 404}} -> {:cont, {:ok, acc}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
      |> case do
        {:ok, issues} -> {:ok, Enum.reverse(issues)}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @spec list_states() :: {:ok, [map()]} | {:error, term()}
  def list_states do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker(tracker),
         {:ok, %{status: 200, body: body}} <- get(state_path(tracker), []) do
      {:ok, decode_list_payload(body)}
    else
      {:ok, response} ->
        log_status_error("Plane states request failed", response)
        {:error, {:plane_api_status, response.status}}

      {:error, reason} ->
        Logger.error("Plane states request failed: #{inspect(reason)}")
        {:error, {:plane_api_request, reason}}
    end
  end

  @spec create_comment(String.t(), String.t()) :: :ok | {:error, term()}
  def create_comment(issue_id, body) when is_binary(issue_id) and is_binary(body) do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker(tracker),
         {:ok, %{status: status}} when status in [200, 201] <-
           post(comment_path(tracker, issue_id), %{"comment_html" => html_comment(body)}) do
      :ok
    else
      {:ok, response} ->
        log_status_error("Plane comment request failed", response)
        {:error, {:plane_api_status, response.status}}

      {:error, reason} ->
        Logger.error("Plane comment request failed: #{inspect(reason)}")
        {:error, {:plane_api_request, reason}}
    end
  end

  @spec list_comments(String.t()) :: {:ok, [map()]} | {:error, term()}
  def list_comments(issue_id) when is_binary(issue_id) do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker(tracker) do
      do_list_comments(tracker, issue_id, nil, [])
    end
  end

  @spec update_comment(String.t(), String.t(), String.t()) :: :ok | {:error, term()}
  def update_comment(issue_id, comment_id, body)
      when is_binary(issue_id) and is_binary(comment_id) and is_binary(body) do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker(tracker),
         {:ok, %{status: status}} when status in [200, 204] <-
           patch(comment_detail_path(tracker, issue_id, comment_id), %{"comment_html" => html_comment(body)}) do
      :ok
    else
      {:ok, response} ->
        log_status_error("Plane comment update request failed", response)
        {:error, {:plane_api_status, response.status}}

      {:error, reason} ->
        Logger.error("Plane comment update request failed: #{inspect(reason)}")
        {:error, {:plane_api_request, reason}}
    end
  end

  @spec list_links(String.t()) :: {:ok, [map()]} | {:error, term()}
  def list_links(issue_id) when is_binary(issue_id) do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker(tracker) do
      do_list_links(tracker, issue_id, nil, [])
    end
  end

  @spec create_link(String.t(), String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def create_link(issue_id, title, url)
      when is_binary(issue_id) and is_binary(title) and is_binary(url) do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker(tracker),
         {:ok, %{status: status, body: body}} when status in [200, 201] <-
           post(link_path(tracker, issue_id), %{"title" => title, "url" => url}) do
      {:ok, body}
    else
      {:ok, response} ->
        log_status_error("Plane link create request failed", response)
        {:error, {:plane_api_status, response.status}}

      {:error, reason} ->
        Logger.error("Plane link create request failed: #{inspect(reason)}")
        {:error, {:plane_api_request, reason}}
    end
  end

  @spec request(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def request(method, path, opts \\ []) when is_binary(method) and is_binary(path) and is_list(opts) do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker(tracker),
         {:ok, normalized_method} <- normalize_http_method(method),
         {:ok, normalized_path} <- normalize_api_path(path),
         {:ok, query} <- normalize_request_query(Keyword.get(opts, :query, [])),
         {:ok, body} <- normalize_request_body(Keyword.get(opts, :body)) do
      case do_request(normalized_method, normalized_path, query, body) do
        {:ok, response} ->
          {:ok, %{status: response.status, body: response.body}}

        {:error, reason} ->
          Logger.error("Plane API request failed: #{inspect(reason)}")
          {:error, {:plane_api_request, reason}}
      end
    end
  end

  @spec update_issue_state(String.t(), String.t()) :: :ok | {:error, term()}
  def update_issue_state(issue_id, state_name)
      when is_binary(issue_id) and is_binary(state_name) do
    tracker = Config.settings!().tracker

    with :ok <- validate_tracker(tracker),
         {:ok, states} <- list_states(),
         {:ok, state_id} <- resolve_state_id(states, state_name),
         {:ok, %{status: status}} when status in [200, 204] <-
           patch(work_item_path(tracker, issue_id), %{"state" => state_id}) do
      :ok
    else
      {:ok, response} ->
        log_status_error("Plane state update request failed", response)
        {:error, {:plane_api_status, response.status}}

      {:error, reason} ->
        Logger.error("Plane state update request failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  @doc false
  @spec normalize_issue_for_test(map(), [map()]) :: Issue.t() | nil
  def normalize_issue_for_test(item, states \\ []) when is_map(item) and is_list(states) do
    normalize_issue(item, states)
  end

  @doc false
  @spec state_ids_for_names_for_test([map()], [String.t()]) :: [String.t()]
  def state_ids_for_names_for_test(states, names), do: state_ids_for_names(states, names)

  @doc false
  @spec html_comment_for_test(String.t()) :: String.t()
  def html_comment_for_test(body), do: html_comment(body)

  defp do_fetch_work_items(tracker, states, state_ids, cursor, acc) do
    params =
      [
        {"per_page", @page_size},
        {"state_id__in", Enum.join(state_ids, ",")}
      ]
      |> maybe_put_cursor(cursor)

    with {:ok, %{status: 200, body: body}} <- get(work_items_path(tracker), params),
         {:ok, items, next_cursor} <- decode_work_items_page(body),
         issues <-
           items
           |> Enum.filter(&work_item_in_states?(&1, state_ids))
           |> Enum.map(&normalize_issue(&1, states))
           |> Enum.reject(&is_nil/1) do
      updated_acc = Enum.reverse(issues, acc)

      case next_cursor do
        nil -> {:ok, Enum.reverse(updated_acc)}
        next -> do_fetch_work_items(tracker, states, state_ids, next, updated_acc)
      end
    else
      {:ok, response} ->
        log_status_error("Plane work items request failed", response)
        {:error, {:plane_api_status, response.status}}

      {:error, reason} ->
        Logger.error("Plane work items request failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp do_list_comments(tracker, issue_id, cursor, acc) do
    params =
      [{"per_page", @page_size}]
      |> maybe_put_cursor(cursor)

    with {:ok, %{status: 200, body: body}} <- get(comment_path(tracker, issue_id), params),
         {:ok, comments, next_cursor} <- decode_work_items_page(body) do
      updated_acc = Enum.reverse(comments, acc)

      case next_cursor do
        nil -> {:ok, Enum.reverse(updated_acc)}
        next -> do_list_comments(tracker, issue_id, next, updated_acc)
      end
    else
      {:ok, response} ->
        log_status_error("Plane comments request failed", response)
        {:error, {:plane_api_status, response.status}}

      {:error, reason} ->
        Logger.error("Plane comments request failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp do_list_links(tracker, issue_id, cursor, acc) do
    params =
      [{"per_page", @page_size}]
      |> maybe_put_cursor(cursor)

    with {:ok, %{status: 200, body: body}} <- get(link_path(tracker, issue_id), params),
         {:ok, links, next_cursor} <- decode_work_items_page(body) do
      updated_acc = Enum.reverse(links, acc)

      case next_cursor do
        nil -> {:ok, Enum.reverse(updated_acc)}
        next -> do_list_links(tracker, issue_id, next, updated_acc)
      end
    else
      {:ok, response} ->
        log_status_error("Plane links request failed", response)
        {:error, {:plane_api_status, response.status}}

      {:error, reason} ->
        Logger.error("Plane links request failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp get_work_item(tracker, issue_id) do
    with {:ok, states} <- list_states(),
         {:ok, %{status: 200, body: body}} <- get(work_item_path(tracker, issue_id), []),
         %Issue{} = issue <- normalize_issue(body, states) do
      {:ok, issue}
    else
      {:ok, response} ->
        log_status_error("Plane work item request failed", response)
        {:error, {:plane_api_status, response.status}}

      nil ->
        {:error, :plane_unknown_payload}

      {:error, reason} ->
        Logger.error("Plane work item request failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp validate_tracker(tracker) do
    cond do
      not is_binary(tracker.api_key) -> {:error, :missing_plane_api_token}
      not is_binary(tracker.workspace_slug) -> {:error, :missing_plane_workspace_slug}
      not is_binary(tracker.project_id) -> {:error, :missing_plane_project_id}
      true -> :ok
    end
  end

  defp get(path, params) do
    do_request(:get, path, params, nil)
  end

  defp post(path, payload) do
    do_request(:post, path, [], payload)
  end

  defp patch(path, payload) do
    do_request(:patch, path, [], payload)
  end

  defp do_request(method, path, params, nil) when method in [:get, :delete] do
    Req.request(method: method, url: url(path), headers: headers(), params: params, connect_options: [timeout: 30_000], retry: false)
  end

  defp do_request(method, path, params, payload) do
    Req.request(method: method, url: url(path), headers: headers(), params: params, json: payload, connect_options: [timeout: 30_000], retry: false)
  end

  defp url(path) do
    Config.settings!().tracker.endpoint
    |> String.trim_trailing("/")
    |> Kernel.<>(path)
  end

  defp headers do
    [
      {"X-Api-Key", Config.settings!().tracker.api_key},
      {"Content-Type", "application/json"}
    ]
  end

  defp work_items_path(tracker) do
    "/api/v1/workspaces/#{tracker.workspace_slug}/projects/#{tracker.project_id}/work-items/"
  end

  defp work_item_path(tracker, issue_id) do
    "/api/v1/workspaces/#{tracker.workspace_slug}/projects/#{tracker.project_id}/work-items/#{issue_id}/"
  end

  defp state_path(tracker) do
    "/api/v1/workspaces/#{tracker.workspace_slug}/projects/#{tracker.project_id}/states/"
  end

  defp comment_path(tracker, issue_id) do
    "/api/v1/workspaces/#{tracker.workspace_slug}/projects/#{tracker.project_id}/work-items/#{issue_id}/comments/"
  end

  defp comment_detail_path(tracker, issue_id, comment_id) do
    comment_path(tracker, issue_id) <> "#{comment_id}/"
  end

  defp link_path(tracker, issue_id) do
    "/api/v1/workspaces/#{tracker.workspace_slug}/projects/#{tracker.project_id}/work-items/#{issue_id}/links/"
  end

  defp maybe_put_cursor(params, nil), do: params
  defp maybe_put_cursor(params, cursor) when is_binary(cursor), do: [{"cursor", cursor} | params]

  defp decode_work_items_page(%{"results" => items} = body) when is_list(items) do
    {:ok, items, next_cursor(body)}
  end

  defp decode_work_items_page(items) when is_list(items), do: {:ok, items, nil}
  defp decode_work_items_page(_body), do: {:error, :plane_unknown_payload}

  defp decode_list_payload(%{"results" => items}) when is_list(items), do: items
  defp decode_list_payload(items) when is_list(items), do: items
  defp decode_list_payload(_body), do: []

  defp next_cursor(%{"next_page_results" => false}), do: nil

  defp next_cursor(%{"next_page_results" => true, "next_cursor" => cursor})
       when is_binary(cursor) and cursor != "",
       do: cursor

  defp next_cursor(%{"next" => next_url}) when is_binary(next_url) and next_url != "", do: query_param(next_url, "cursor")
  defp next_cursor(_body), do: nil

  defp query_param(url, key) do
    url
    |> URI.parse()
    |> Map.get(:query)
    |> case do
      nil -> nil
      query -> query |> URI.decode_query() |> Map.get(key)
    end
  end

  defp state_ids_for_names(states, names) do
    wanted_names =
      names
      |> Enum.map(&normalize_name/1)
      |> MapSet.new()

    states
    |> Enum.filter(fn state -> MapSet.member?(wanted_names, normalize_name(state["name"])) end)
    |> Enum.map(& &1["id"])
    |> Enum.reject(&is_nil/1)
  end

  defp resolve_state_id(states, state_name) do
    states
    |> Enum.find(fn state -> normalize_name(state["name"]) == normalize_name(state_name) end)
    |> case do
      %{"id" => id} when is_binary(id) -> {:ok, id}
      _ -> {:error, :state_not_found}
    end
  end

  defp work_item_in_states?(item, state_ids) when is_map(item) and is_list(state_ids) do
    item
    |> item_state_id()
    |> then(&(&1 in state_ids))
  end

  defp work_item_in_states?(_item, _state_ids), do: false

  defp normalize_issue(item, states) when is_map(item) do
    state_name = state_name_for_item(item, states)

    %Issue{
      id: item["id"],
      identifier: identifier(item),
      title: item["name"] || item["title"],
      description: item["description_html"] || item["description_stripped"] || item["description"],
      priority: parse_priority(item["priority"]),
      state: state_name,
      branch_name: item["branch_name"],
      url: item["url"],
      assignee_id: first_string(item["assignee_ids"] || item["assignees"]),
      blocked_by: [],
      labels: extract_labels(item),
      assigned_to_worker: true,
      created_at: parse_datetime(item["created_at"]),
      updated_at: parse_datetime(item["updated_at"])
    }
  end

  defp normalize_issue(_item, _states), do: nil

  defp identifier(%{"identifier" => identifier}) when is_binary(identifier), do: identifier

  defp identifier(%{"sequence_id" => sequence_id}) when is_integer(sequence_id) do
    "PLANE-#{sequence_id}"
  end

  defp identifier(%{"id" => id}) when is_binary(id), do: id
  defp identifier(_item), do: "plane-issue"

  defp item_state_id(%{"state_id" => state_id}) when is_binary(state_id), do: state_id
  defp item_state_id(%{"state" => state_id}) when is_binary(state_id), do: state_id
  defp item_state_id(%{"state" => %{"id" => state_id}}) when is_binary(state_id), do: state_id
  defp item_state_id(_item), do: nil

  defp state_name_for_item(%{"state" => %{"name" => name}}, _states) when is_binary(name), do: name

  defp state_name_for_item(item, states) when is_map(item) do
    state_name_for_id(states, item_state_id(item)) || item["state_name"]
  end

  defp state_name_for_id(states, state_id) when is_binary(state_id) do
    states
    |> Enum.find(fn state -> state["id"] == state_id end)
    |> case do
      %{"name" => name} when is_binary(name) -> name
      _ -> nil
    end
  end

  defp state_name_for_id(_states, _state_id), do: nil

  defp extract_labels(%{"label_details" => labels}) when is_list(labels) do
    labels
    |> Enum.map(& &1["name"])
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&String.downcase/1)
  end

  defp extract_labels(%{"labels" => labels}) when is_list(labels) do
    labels
    |> Enum.map(fn
      %{"name" => name} -> name
      label when is_binary(label) -> label
      _ -> nil
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&String.downcase/1)
  end

  defp extract_labels(_item), do: []

  defp first_string(values) when is_list(values), do: Enum.find(values, &is_binary/1)
  defp first_string(value) when is_binary(value), do: value
  defp first_string(_value), do: nil

  defp parse_priority(priority) when is_integer(priority), do: priority

  defp parse_priority(priority) when is_binary(priority) do
    case normalize_name(priority) do
      "urgent" ->
        1

      "high" ->
        2

      "medium" ->
        3

      "low" ->
        4

      "none" ->
        5

      value ->
        case Integer.parse(value) do
          {integer, ""} -> integer
          _ -> nil
        end
    end
  end

  defp parse_priority(_priority), do: nil

  defp parse_datetime(nil), do: nil

  defp parse_datetime(raw) do
    case DateTime.from_iso8601(raw) do
      {:ok, dt, _offset} -> dt
      _ -> nil
    end
  end

  defp normalize_name(value) when is_binary(value) do
    value
    |> String.trim()
    |> String.downcase()
  end

  defp normalize_name(value), do: value |> to_string() |> normalize_name()

  defp normalize_http_method(method) do
    case method |> String.trim() |> String.downcase() do
      "get" -> {:ok, :get}
      "post" -> {:ok, :post}
      "patch" -> {:ok, :patch}
      "put" -> {:ok, :put}
      "delete" -> {:ok, :delete}
      _ -> {:error, :invalid_plane_api_method}
    end
  end

  defp normalize_api_path(path) when is_binary(path) do
    trimmed = String.trim(path)

    cond do
      trimmed == "" ->
        {:error, :missing_plane_api_path}

      String.contains?(trimmed, ["\n", "\r", <<0>>]) ->
        {:error, :invalid_plane_api_path}

      not String.starts_with?(trimmed, "/api/") ->
        {:error, :invalid_plane_api_path}

      match?(%URI{scheme: scheme} when is_binary(scheme), URI.parse(trimmed)) ->
        {:error, :invalid_plane_api_path}

      true ->
        {:ok, trimmed}
    end
  end

  defp normalize_request_query(nil), do: {:ok, []}
  defp normalize_request_query(query) when is_list(query), do: {:ok, query}

  defp normalize_request_query(query) when is_map(query) do
    {:ok, Enum.map(query, fn {key, value} -> {to_string(key), value} end)}
  end

  defp normalize_request_query(_query), do: {:error, :invalid_plane_api_query}

  defp normalize_request_body(nil), do: {:ok, nil}
  defp normalize_request_body(body) when is_map(body) or is_list(body), do: {:ok, body}
  defp normalize_request_body(_body), do: {:error, :invalid_plane_api_body}

  defp html_comment(body) do
    normalized_body =
      body
      |> String.replace("\r\n", "\n")
      |> String.replace("\r", "\n")

    if String.trim(normalized_body) == "" do
      "<p></p>"
    else
      normalized_body
      |> String.split("\n", trim: false)
      |> markdown_blocks_to_html()
    end
  end

  defp markdown_blocks_to_html(lines) do
    lines
    |> render_markdown_blocks([], [])
    |> Enum.reverse()
    |> Enum.join()
  end

  defp render_markdown_blocks([], paragraph, html) do
    flush_paragraph(paragraph, html)
  end

  defp render_markdown_blocks([line | rest], paragraph, html) do
    cond do
      code_fence?(line) ->
        {code_lines, remaining_lines} = collect_code_block(rest, [])

        render_markdown_blocks(
          remaining_lines,
          [],
          [code_block_html(code_lines) | flush_paragraph(paragraph, html)]
        )

      heading_line?(line) ->
        render_markdown_blocks(rest, [], [heading_html(line) | flush_paragraph(paragraph, html)])

      list_item_line?(line) ->
        {items, remaining_lines} = collect_list_items([line | rest], [])
        render_markdown_blocks(remaining_lines, [], [list_html(items) | flush_paragraph(paragraph, html)])

      String.trim(line) == "" ->
        render_markdown_blocks(rest, [], flush_paragraph(paragraph, html))

      true ->
        render_markdown_blocks(rest, [line | paragraph], html)
    end
  end

  defp flush_paragraph([], html), do: html

  defp flush_paragraph(lines, html) do
    paragraph =
      lines
      |> Enum.reverse()
      |> Enum.map(&inline_markdown_html/1)
      |> Enum.join("<br>")

    ["<p>#{paragraph}</p>" | html]
  end

  defp code_fence?(line), do: Regex.match?(~r/^\s*```/, line)

  defp collect_code_block([], acc), do: {Enum.reverse(acc), []}

  defp collect_code_block([line | rest], acc) do
    if code_fence?(line) do
      {Enum.reverse(acc), rest}
    else
      collect_code_block(rest, [line | acc])
    end
  end

  defp code_block_html(lines) do
    "<pre><code>#{escape_html(Enum.join(lines, "\n"))}</code></pre>"
  end

  defp heading_line?(line), do: Regex.match?(~r/^\s{0,3}\#{1,6}\s+.+$/, line)

  defp heading_html(line) do
    [markers, text] =
      Regex.run(~r/^\s{0,3}(\#{1,6})\s+(.+?)\s*\#*\s*$/, line, capture: :all_but_first)

    level = String.length(markers)
    "<h#{level}>#{inline_markdown_html(text)}</h#{level}>"
  end

  defp list_item_line?(line), do: Regex.match?(~r/^\s*-\s+.+$/, line)

  defp collect_list_items([], acc), do: {Enum.reverse(acc), []}

  defp collect_list_items([line | rest], acc) do
    if list_item_line?(line) do
      [item] = Regex.run(~r/^\s*-\s+(.+)$/, line, capture: :all_but_first)
      collect_list_items(rest, [item | acc])
    else
      {Enum.reverse(acc), [line | rest]}
    end
  end

  defp list_html(items) do
    list_items =
      items
      |> Enum.map(&list_item_html/1)
      |> Enum.join()

    "<ul>#{list_items}</ul>"
  end

  defp list_item_html(item) do
    case Regex.run(~r/^\[( |x|X)\]\s+(.+)$/, item, capture: :all_but_first) do
      [" ", text] ->
        ~s(<li><input type="checkbox" disabled="disabled"> #{inline_markdown_html(text)}</li>)

      [_checked, text] ->
        ~s(<li><input type="checkbox" checked="checked" disabled="disabled"> #{inline_markdown_html(text)}</li>)

      nil ->
        "<li>#{inline_markdown_html(item)}</li>"
    end
  end

  defp inline_markdown_html(text) do
    parts = String.split(text, "`", trim: false)

    if rem(length(parts), 2) == 1 do
      parts
      |> Enum.with_index()
      |> Enum.map(fn
        {part, index} when rem(index, 2) == 1 -> "<code>#{escape_html(part)}</code>"
        {part, _index} -> escape_html(part)
      end)
      |> Enum.join()
    else
      escape_html(text)
    end
  end

  defp escape_html(value) do
    value
    |> Phoenix.HTML.html_escape()
    |> Phoenix.HTML.safe_to_string()
  end

  defp log_status_error(message, response) do
    Logger.error("#{message} status=#{response.status} body=#{summarize_error_body(response.body)}")
  end

  defp summarize_error_body(body) when is_binary(body) do
    body
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
    |> truncate_error_body()
    |> inspect()
  end

  defp summarize_error_body(body) do
    body
    |> inspect(limit: 20, printable_limit: @max_error_body_log_bytes)
    |> truncate_error_body()
  end

  defp truncate_error_body(body) when is_binary(body) do
    if byte_size(body) > @max_error_body_log_bytes do
      binary_part(body, 0, @max_error_body_log_bytes) <> "...<truncated>"
    else
      body
    end
  end
end
