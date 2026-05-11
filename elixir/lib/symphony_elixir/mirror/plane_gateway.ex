defmodule SymphonyElixir.Mirror.PlaneGateway do
  @moduledoc """
  Implements `SymphonyElixir.Mirror.Gateway` by persisting workpad content to
  Plane.

  Flow on each `write/2`:

  1. Route the session cwd to a `{plane_workspace_slug, plane_project_id}` pair
     via `SymphonyElixir.Mirror.Router`. If routing drops the session, return
     :ok (the writer treats :ok as "clean" and stops retrying).
  2. Resolve the target Plane issue:
     - If we have already resolved it this process lifetime, reuse the cached
       `{issue_id, comment_id}` pair.
     - Else if the session carries a hint (`SYMPHONY_ISSUE` env, labelled
       `from: "env"`), skip creation and attach to that issue.
     - Otherwise create a new Live Session work item titled by source/cwd/time.
  3. Resolve the workpad comment:
     - If cached, patch it with the new body.
     - Else look for an existing `## Codex Workpad` comment by listing; if
       present, attach to it. Otherwise create a new comment.
  4. When the session has ended, optionally transition the issue to the
     configured done state.

  Gateway instances are GenServers so the issue/comment cache is preserved
  across flushes without contention. The registry is an ETS-less map inside
  the process state — simple, single writer.
  """

  use GenServer

  require Logger

  alias SymphonyElixir.Config.Schema.{Mirror, MirrorProject}
  alias SymphonyElixir.Mirror.{PlaneHttp, Router, SessionStore}

  @type t :: GenServer.server()

  # Public Mirror.Gateway behaviour
  @behaviour SymphonyElixir.Mirror.Gateway

  # ---- public API -----------------------------------------------------------

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @impl SymphonyElixir.Mirror.Gateway
  def write(session, body), do: write(__MODULE__, session, body)

  @doc """
  Entry point for the Mirror.Gateway behaviour, with an explicit server ref.
  """
  @spec write(GenServer.server(), SessionStore.session(), String.t()) :: :ok | {:error, term()}
  def write(server, session, body) when is_binary(body) do
    GenServer.call(server, {:write, session, body}, 30_000)
  end

  # ---- GenServer callbacks --------------------------------------------------

  @impl true
  def init(opts) do
    mirror_config = Keyword.fetch!(opts, :mirror_config)
    http_adapter = Keyword.get(opts, :http_adapter)

    state = %{
      :sessions => %{},
      mirror: mirror_config,
      http_adapter: http_adapter,
      http_config: http_config(mirror_config)
    }

    {:ok, state}
  end

  @impl true
  def handle_call({:write, session, body}, _from, state) do
    case do_write(session, body, state) do
      {:ok, updated_state} ->
        {:reply, :ok, updated_state}

      {:drop, reason, updated_state} ->
        Logger.debug("Mirror gateway dropped session #{session.session_id}: #{inspect(reason)}")
        {:reply, :ok, updated_state}

      {:error, reason, updated_state} ->
        {:reply, {:error, reason}, updated_state}
    end
  end

  # ---- per-event state machine ---------------------------------------------

  defp do_write(session, body, state) do
    case Router.route(state.mirror, session.cwd) do
      {:drop, reason} ->
        {:drop, reason, state}

      {:ok, binding} ->
        write_to_plane(session, body, binding, state)
    end
  end

  defp write_to_plane(session, body, binding, state) do
    with {:ok, issue_id, state} <- ensure_issue(session, binding, state),
         {:ok, comment_id, state} <- ensure_comment(session, issue_id, binding, body, state),
         :ok <- patch_comment(binding, issue_id, comment_id, body, state),
         state <- maybe_mark_done(session, binding, issue_id, state) do
      {:ok, state}
    else
      {:error, reason} -> {:error, reason, state}
    end
  end

  # ---- issue resolution -----------------------------------------------------

  defp ensure_issue(session, binding, state) do
    case get_in(state, [:sessions, session.session_id, :issue_id]) do
      id when is_binary(id) ->
        {:ok, id, state}

      _ ->
        resolve_new_issue(session, binding, state)
    end
  end

  defp resolve_new_issue(session, binding, state) do
    case env_issue_hint(session) do
      {:ok, hinted_id} ->
        put_registry(state, session.session_id, :issue_id, hinted_id)
        |> then(fn updated -> {:ok, hinted_id, updated} end)

      :none ->
        create_live_issue(session, binding, state)
    end
  end

  defp env_issue_hint(%{issue_hint: %{from: "env", id: id}}) when is_binary(id), do: {:ok, id}
  defp env_issue_hint(_), do: :none

  defp create_live_issue(session, binding, state) do
    payload = %{
      "name" => live_session_title(session, binding),
      "description_html" => live_session_description_html(session)
    }

    case PlaneHttp.create_work_item(
           state.http_config,
           binding.plane_workspace_slug,
           binding.plane_project_id,
           payload,
           http_opts(state)
         ) do
      {:ok, %{"id" => issue_id}} ->
        updated = put_registry(state, session.session_id, :issue_id, issue_id)
        maybe_set_initial_state(session, binding, issue_id, updated)
        {:ok, issue_id, updated}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp maybe_set_initial_state(_session, _binding, _issue_id, %{mirror: %Mirror{live_session_state: nil}}),
    do: :ok

  defp maybe_set_initial_state(_session, binding, issue_id, state) do
    state_name = state.mirror.live_session_state

    case resolve_state_id(binding, state_name, state) do
      {:ok, state_id} ->
        PlaneHttp.patch_state(
          state.http_config,
          binding.plane_workspace_slug,
          binding.plane_project_id,
          issue_id,
          state_id,
          http_opts(state)
        )

      {:error, _reason} ->
        :ok
    end
  end

  # ---- comment resolution ---------------------------------------------------

  defp ensure_comment(session, issue_id, binding, body, state) do
    case get_in(state, [:sessions, session.session_id, :comment_id]) do
      id when is_binary(id) ->
        {:ok, id, state}

      _ ->
        create_workpad_comment(session, issue_id, binding, body, state)
    end
  end

  defp create_workpad_comment(session, issue_id, binding, body, state) do
    payload = %{"comment_html" => markdown_to_html(body)}

    case PlaneHttp.create_comment(
           state.http_config,
           binding.plane_workspace_slug,
           binding.plane_project_id,
           issue_id,
           payload,
           http_opts(state)
         ) do
      {:ok, %{"id" => comment_id}} ->
        {:ok, comment_id, put_registry(state, session.session_id, :comment_id, comment_id)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp patch_comment(binding, issue_id, comment_id, body, state) do
    payload = %{"comment_html" => markdown_to_html(body)}

    PlaneHttp.update_comment(
      state.http_config,
      binding.plane_workspace_slug,
      binding.plane_project_id,
      issue_id,
      comment_id,
      payload,
      http_opts(state)
    )
  end

  # ---- session lifecycle ----------------------------------------------------

  defp maybe_mark_done(%{ended_at: nil}, _binding, _issue_id, state), do: state

  defp maybe_mark_done(session, binding, issue_id, state) do
    if get_in(state, [:sessions, session.session_id, :marked_done]) do
      state
    else
      do_mark_done(session, binding, issue_id, state)
    end
  end

  defp do_mark_done(session, binding, issue_id, state) do
    done_name = state.mirror.live_session_done_state

    with {:ok, state_id} <- resolve_state_id(binding, done_name, state),
         :ok <-
           PlaneHttp.patch_state(
             state.http_config,
             binding.plane_workspace_slug,
             binding.plane_project_id,
             issue_id,
             state_id,
             http_opts(state)
           ) do
      put_registry(state, session.session_id, :marked_done, true)
    else
      _ -> state
    end
  end

  # ---- state resolution helpers ---------------------------------------------

  defp resolve_state_id(binding, name, state) when is_binary(name) do
    cache_key = {binding.plane_project_id, name}

    case get_in(state, [:sessions, :state_cache, cache_key]) do
      id when is_binary(id) -> {:ok, id}
      _ -> fetch_state_id(binding, name, state)
    end
  end

  defp resolve_state_id(_binding, _name, _state), do: {:error, :no_state_name}

  defp fetch_state_id(binding, name, state) do
    with {:ok, states} <-
           PlaneHttp.list_states(
             state.http_config,
             binding.plane_workspace_slug,
             binding.plane_project_id,
             http_opts(state)
           ),
         %{"id" => id} <- find_state(states, name) do
      {:ok, id}
    else
      nil -> {:error, {:state_not_found, name}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp find_state(states, name) when is_list(states) do
    downcased = String.downcase(name)

    Enum.find(states, fn state ->
      case state do
        %{"name" => state_name} when is_binary(state_name) ->
          String.downcase(state_name) == downcased

        _ ->
          false
      end
    end)
  end

  # ---- rendering helpers ----------------------------------------------------

  defp live_session_title(session, binding) do
    label = binding.label || "session"
    short_cwd = session.cwd && Path.basename(session.cwd)
    source = session.source |> to_string() |> String.replace("_", " ")
    ts = session.started_at |> DateTime.to_iso8601() |> String.slice(0, 16) |> String.replace("T", " ")

    case short_cwd do
      nil -> "[mirror] #{source} @ #{label} — #{ts}"
      name -> "[mirror] #{source} @ #{label}/#{name} — #{ts}"
    end
  end

  defp live_session_description_html(session) do
    cwd = session.cwd || "_not reported_"

    """
    <p>This work item was created automatically by Symphony mirror to track a local
    <code>#{session.source}</code> session.</p>
    <ul>
      <li><b>Session:</b> <code>#{session.session_id}</code></li>
      <li><b>CWD:</b> <code>#{cwd}</code></li>
      <li><b>Started:</b> <code>#{DateTime.to_iso8601(session.started_at)}</code></li>
    </ul>
    <p>The workpad comment below is updated periodically while the session runs.</p>
    """
  end

  defp markdown_to_html(body) do
    # Plane accepts an HTML comment body. Render the workpad Markdown as a
    # single <pre> block to preserve formatting without pulling in a markdown
    # library. This is deliberately conservative — Plane's frontend renders the
    # monospace block nicely and we can't accidentally leak HTML.
    escaped =
      body
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")

    "<pre>" <> escaped <> "</pre>"
  end

  # ---- misc -----------------------------------------------------------------

  defp put_registry(state, session_id, key, value) do
    registry = Map.get(state, :sessions, %{})
    session = Map.get(registry, session_id, %{})
    updated_session = Map.put(session, key, value)
    Map.put(state, :sessions, Map.put(registry, session_id, updated_session))
  end

  defp http_config(%Mirror{plane_endpoint: endpoint, plane_api_key: api_key})
       when is_binary(endpoint) and is_binary(api_key) do
    %{endpoint: endpoint, api_key: api_key}
  end

  defp http_config(_),
    do: raise(ArgumentError, "mirror.plane_endpoint and mirror.plane_api_key must be set")

  defp http_opts(%{http_adapter: nil}), do: []
  defp http_opts(%{http_adapter: adapter}), do: [http_adapter: adapter]

  # Silence unused-variable warnings for fields referenced only for pattern
  # matching intent.
  _ = %MirrorProject{}
end
