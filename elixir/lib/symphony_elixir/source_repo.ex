defmodule SymphonyElixir.SourceRepo do
  @moduledoc """
  Resolves the source repository used to seed a per-issue workspace.
  """

  alias SymphonyElixir.Config

  @type issue :: map() | struct() | term()

  @description_key_pattern ~r/^\s*(?:symphony[\s._-]*)?(?:source[\s._-]*repo|project[\s._-]*dir|repo[\s._-]*dir|项目目录|仓库目录)\s*[:=：]\s*(?<value>.+?)\s*$/iu
  @label_key_pattern ~r/^\s*(?:symphony[\s._-]*)?(?:source[\s._-]*repo|project[\s._-]*dir|repo[\s._-]*dir)\s*[:=]\s*(?<value>.+?)\s*$/iu

  @spec resolve(issue()) :: {:ok, String.t() | nil} | {:error, term()}
  def resolve(issue) do
    settings = Config.settings!()
    workspace = settings.workspace
    requested = requested_source_repo(issue)

    (requested || blank_to_nil(workspace.source_repo))
    |> resolve_value(workspace.source_repos || %{}, requested != nil, workspace.allow_issue_source_repo_path)
  end

  @doc false
  @spec requested_source_repo_for_test(issue()) :: String.t() | nil
  def requested_source_repo_for_test(issue), do: requested_source_repo(issue)

  defp resolve_value(nil, _source_repos, _from_issue?, _allow_issue_path?), do: {:ok, nil}

  defp resolve_value(value, source_repos, from_issue?, allow_issue_path?) when is_binary(value) do
    trimmed = value |> String.trim() |> strip_wrapping_quotes()

    cond do
      trimmed == "" ->
        {:ok, nil}

      Map.has_key?(source_repos, trimmed) ->
        resolve_configured_source_repo(source_repos[trimmed])

      from_issue? and issue_path_allowed?(trimmed, allow_issue_path?) ->
        resolve_local_git_repo(trimmed)

      from_issue? ->
        {:error, {:unknown_source_repo, trimmed}}

      true ->
        resolve_configured_source_repo(trimmed)
    end
  end

  defp resolve_value(value, _source_repos, _from_issue?, _allow_issue_path?) do
    {:error, {:invalid_source_repo, value}}
  end

  defp resolve_configured_source_repo(nil), do: {:ok, nil}

  defp resolve_configured_source_repo(value) when is_binary(value) do
    trimmed = String.trim(value)

    cond do
      trimmed == "" -> {:ok, nil}
      remote_git_url?(trimmed) -> {:ok, trimmed}
      true -> resolve_local_git_repo(trimmed)
    end
  end

  defp resolve_configured_source_repo(value), do: {:error, {:invalid_source_repo, value}}

  defp issue_path_allowed?(value, true), do: local_path?(value)
  defp issue_path_allowed?(_value, _allow_issue_path?), do: false

  defp local_path?("/" <> _rest), do: true
  defp local_path?("~/" <> _rest), do: true
  defp local_path?(_value), do: false

  defp resolve_local_git_repo(path) do
    expanded = Path.expand(path)

    case System.cmd("git", ["-C", expanded, "rev-parse", "--show-toplevel"], stderr_to_stdout: true) do
      {top_level, 0} ->
        {:ok, String.trim(top_level)}

      {output, status} ->
        {:error, {:invalid_source_repo_path, expanded, status, String.trim(output)}}
    end
  rescue
    error in ErlangError ->
      {:error, {:invalid_source_repo_path, path, error}}
  end

  defp remote_git_url?(value) do
    String.match?(value, ~r/^[a-z][a-z0-9+.-]*:\/\//i) or
      String.match?(value, ~r/^[^@\s]+@[^:\s]+:.+$/)
  end

  defp requested_source_repo(issue) do
    label_source_repo(issue) || description_source_repo(issue)
  end

  defp label_source_repo(issue) do
    issue
    |> value_for(:labels)
    |> case do
      labels when is_list(labels) -> Enum.find_value(labels, &label_value/1)
      _ -> nil
    end
  end

  defp label_value(label) when is_binary(label) do
    case Regex.named_captures(@label_key_pattern, label) do
      %{"value" => value} -> normalize_directive_value(value)
      _ -> nil
    end
  end

  defp label_value(_label), do: nil

  defp description_source_repo(issue) do
    issue
    |> value_for(:description)
    |> description_lines()
    |> Enum.find_value(&description_value/1)
  end

  defp description_lines(description) when is_binary(description) do
    description
    |> html_to_text()
    |> String.split(~r/\R/, trim: true)
  end

  defp description_lines(_description), do: []

  defp description_value(line) do
    case Regex.named_captures(@description_key_pattern, line) do
      %{"value" => value} -> normalize_directive_value(value)
      _ -> nil
    end
  end

  defp html_to_text(text) do
    text
    |> String.replace(~r/<\s*br\s*\/?\s*>/iu, "\n")
    |> String.replace(~r/<\s*\/\s*(p|div|li|h[1-6]|tr)\s*>/iu, "\n")
    |> String.replace(~r/<[^>]*>/u, "")
    |> decode_basic_entities()
  end

  defp decode_basic_entities(text) do
    text
    |> String.replace("&nbsp;", " ")
    |> String.replace("&amp;", "&")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
  end

  defp normalize_directive_value(value) do
    value
    |> String.trim()
    |> strip_wrapping_quotes()
    |> blank_to_nil()
  end

  defp strip_wrapping_quotes(value) when byte_size(value) >= 2 do
    first = String.first(value)
    last = String.last(value)

    if first == last and first in ["\"", "'", "`"] do
      value |> String.slice(1..-2//1) |> String.trim()
    else
      value
    end
  end

  defp strip_wrapping_quotes(value), do: value

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_value), do: nil

  defp value_for(issue, key) when is_map(issue) do
    Map.get(issue, key) || Map.get(issue, to_string(key))
  end

  defp value_for(_issue, _key), do: nil
end
