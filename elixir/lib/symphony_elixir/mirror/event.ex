defmodule SymphonyElixir.Mirror.Event do
  @moduledoc """
  Normalized event emitted by a local coding-agent probe (Claude Code or Codex).

  Probes push newline-delimited JSON over a Unix domain socket; each line decodes
  into one `%Event{}`. The schema is intentionally narrow and stable so new agent
  sources can plug in without changes to the ingest pipeline.
  """

  @typedoc """
  Supported event kinds. Any other value decodes to `:unknown` so an older ingest
  can still accept events from a newer probe without crashing.
  """
  @type kind ::
          :session_start
          | :user_prompt
          | :tool_call
          | :tool_result
          | :permission
          | :session_end
          | :error
          | :unknown

  @type source :: :claude_code | :codex | :unknown

  @type issue_hint :: %{
          optional(:id) => String.t() | nil,
          optional(:identifier) => String.t() | nil,
          optional(:from) => String.t() | nil
        }

  @type t :: %__MODULE__{
          ts: DateTime.t(),
          source: source(),
          session_id: String.t(),
          kind: kind(),
          cwd: String.t() | nil,
          issue_hint: issue_hint() | nil,
          payload: map()
        }

  @enforce_keys [:ts, :source, :session_id, :kind]
  defstruct [:ts, :source, :session_id, :kind, :cwd, :issue_hint, payload: %{}]

  @known_kinds ~w(session_start user_prompt tool_call tool_result permission session_end error)a
  @known_sources ~w(claude_code codex)a

  @doc """
  Decode a raw NDJSON line into an event.

  Returns `{:ok, event}` or `{:error, reason}`. The ingest layer always wraps the
  decoded event in a struct to prevent downstream code from accidentally trusting
  the shape of attacker-controlled JSON.
  """
  @spec decode(binary()) :: {:ok, t()} | {:error, term()}
  def decode(line) when is_binary(line) do
    trimmed = String.trim(line)

    if trimmed == "" do
      {:error, :empty}
    else
      decode_json(trimmed)
    end
  end

  defp decode_json(json) do
    case Jason.decode(json) do
      {:ok, map} when is_map(map) -> from_map(map)
      {:ok, _other} -> {:error, :not_an_object}
      {:error, reason} -> {:error, {:invalid_json, reason}}
    end
  end

  @doc """
  Build an event struct from an already-decoded map.

  Missing optional fields default to nil / %{}. Required fields (`session_id`,
  `kind`, `source`) must be present; otherwise `{:error, {:missing_field, name}}`.
  """
  @spec from_map(map()) :: {:ok, t()} | {:error, term()}
  def from_map(%{} = map) do
    with {:ok, session_id} <- fetch_string(map, "session_id"),
         {:ok, source} <- normalize_source(Map.get(map, "source")),
         {:ok, kind} <- normalize_kind(Map.get(map, "kind")),
         {:ok, ts} <- parse_ts(Map.get(map, "ts")) do
      {:ok,
       %__MODULE__{
         ts: ts,
         source: source,
         session_id: session_id,
         kind: kind,
         cwd: normalize_maybe_string(Map.get(map, "cwd")),
         issue_hint: normalize_hint(Map.get(map, "issue_hint")),
         payload: Map.get(map, "payload") || %{}
       }}
    end
  end

  defp fetch_string(map, key) do
    case Map.get(map, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, {:missing_field, key}}
    end
  end

  defp normalize_source(value) when is_binary(value) do
    atom = String.to_existing_atom(value)
    if atom in @known_sources, do: {:ok, atom}, else: {:ok, :unknown}
  rescue
    ArgumentError -> {:ok, :unknown}
  end

  defp normalize_source(_), do: {:error, {:missing_field, "source"}}

  defp normalize_kind(value) when is_binary(value) do
    atom = String.to_existing_atom(value)
    if atom in @known_kinds, do: {:ok, atom}, else: {:ok, :unknown}
  rescue
    ArgumentError -> {:ok, :unknown}
  end

  defp normalize_kind(_), do: {:error, {:missing_field, "kind"}}

  defp parse_ts(nil), do: {:ok, DateTime.utc_now()}

  defp parse_ts(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _offset} -> {:ok, dt}
      {:error, _} -> {:ok, DateTime.utc_now()}
    end
  end

  defp parse_ts(_), do: {:ok, DateTime.utc_now()}

  defp normalize_maybe_string(value) when is_binary(value) and value != "", do: value
  defp normalize_maybe_string(_), do: nil

  defp normalize_hint(%{} = hint) do
    %{
      id: normalize_maybe_string(Map.get(hint, "id")),
      identifier: normalize_maybe_string(Map.get(hint, "identifier")),
      from: normalize_maybe_string(Map.get(hint, "from"))
    }
  end

  defp normalize_hint(_), do: nil
end
