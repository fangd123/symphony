defmodule SymphonyElixir.Mirror.PlaneHttp do
  @moduledoc """
  Minimal Plane REST client for the mirror subsystem.

  Exists separately from `SymphonyElixir.Plane.Client` because mirror must
  target arbitrary workspace/project pairs using its own endpoint + API key,
  independent of the main tracker config. (The primary tracker may be memory
  or linear while mirror is forwarding to a Plane deployment.)

  A caller-supplied `http_adapter` is injected for tests. The default hits
  Plane via Req.
  """

  require Logger

  @type config :: %{endpoint: String.t(), api_key: String.t()}
  @type response :: %{status: non_neg_integer(), body: term()}

  @callback request(
              method :: :get | :post | :patch | :put | :delete,
              url :: String.t(),
              headers :: [{String.t(), String.t()}],
              body :: map() | nil
            ) :: {:ok, response()} | {:error, term()}

  @doc """
  Create a work item in a given workspace/project. Returns the created item's
  payload (in particular `"id"`) on success.
  """
  @spec create_work_item(config(), String.t(), String.t(), map(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def create_work_item(%{} = cfg, workspace_slug, project_id, payload, opts \\ [])
      when is_binary(workspace_slug) and is_binary(project_id) and is_map(payload) do
    path = "/api/v1/workspaces/#{workspace_slug}/projects/#{project_id}/work-items/"

    case do_request(cfg, :post, path, payload, opts) do
      {:ok, %{status: status, body: %{"id" => _} = body}} when status in [200, 201] ->
        {:ok, body}

      {:ok, response} ->
        {:error, {:plane_api_status, response.status}}

      {:error, reason} ->
        {:error, {:plane_api_request, reason}}
    end
  end

  @doc """
  Create a comment on a work item. Returns the created comment payload.
  """
  @spec create_comment(config(), String.t(), String.t(), String.t(), map(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def create_comment(%{} = cfg, workspace_slug, project_id, issue_id, payload, opts \\ []) do
    path =
      "/api/v1/workspaces/#{workspace_slug}/projects/#{project_id}" <>
        "/work-items/#{issue_id}/comments/"

    case do_request(cfg, :post, path, payload, opts) do
      {:ok, %{status: status, body: %{"id" => _} = body}} when status in [200, 201] ->
        {:ok, body}

      {:ok, response} ->
        {:error, {:plane_api_status, response.status}}

      {:error, reason} ->
        {:error, {:plane_api_request, reason}}
    end
  end

  @doc """
  Patch an existing comment. Returns :ok on 200/204.
  """
  @spec update_comment(
          config(),
          String.t(),
          String.t(),
          String.t(),
          String.t(),
          map(),
          keyword()
        ) :: :ok | {:error, term()}
  def update_comment(%{} = cfg, workspace_slug, project_id, issue_id, comment_id, payload, opts \\ []) do
    path =
      "/api/v1/workspaces/#{workspace_slug}/projects/#{project_id}" <>
        "/work-items/#{issue_id}/comments/#{comment_id}/"

    case do_request(cfg, :patch, path, payload, opts) do
      {:ok, %{status: status}} when status in [200, 204] ->
        :ok

      {:ok, response} ->
        {:error, {:plane_api_status, response.status}}

      {:error, reason} ->
        {:error, {:plane_api_request, reason}}
    end
  end

  @doc """
  Patch the state (status) of a work item by state_id.
  """
  @spec patch_state(config(), String.t(), String.t(), String.t(), String.t(), keyword()) ::
          :ok | {:error, term()}
  def patch_state(%{} = cfg, workspace_slug, project_id, issue_id, state_id, opts \\ []) do
    path = "/api/v1/workspaces/#{workspace_slug}/projects/#{project_id}/work-items/#{issue_id}/"

    case do_request(cfg, :patch, path, %{"state" => state_id}, opts) do
      {:ok, %{status: status}} when status in [200, 204] -> :ok
      {:ok, response} -> {:error, {:plane_api_status, response.status}}
      {:error, reason} -> {:error, {:plane_api_request, reason}}
    end
  end

  @doc """
  List states for a project. Used to resolve state names to IDs.
  """
  @spec list_states(config(), String.t(), String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def list_states(%{} = cfg, workspace_slug, project_id, opts \\ []) do
    path = "/api/v1/workspaces/#{workspace_slug}/projects/#{project_id}/states/"

    case do_request(cfg, :get, path, nil, opts) do
      {:ok, %{status: 200, body: %{"results" => items}}} when is_list(items) -> {:ok, items}
      {:ok, %{status: 200, body: items}} when is_list(items) -> {:ok, items}
      {:ok, response} -> {:error, {:plane_api_status, response.status}}
      {:error, reason} -> {:error, {:plane_api_request, reason}}
    end
  end

  @doc false
  @spec do_request(config(), atom(), String.t(), map() | nil, keyword()) ::
          {:ok, response()} | {:error, term()}
  def do_request(cfg, method, path, body, opts) do
    adapter = Keyword.get(opts, :http_adapter) || default_adapter()
    headers = headers(cfg)
    url = String.trim_trailing(cfg.endpoint, "/") <> path
    adapter.request(method, url, headers, body)
  end

  defp headers(%{api_key: api_key}) do
    [
      {"X-Api-Key", api_key},
      {"Content-Type", "application/json"},
      {"Accept", "application/json"}
    ]
  end

  defp default_adapter do
    Application.get_env(
      :symphony_elixir,
      :mirror_http_adapter,
      SymphonyElixir.Mirror.PlaneHttp.Req
    )
  end
end

defmodule SymphonyElixir.Mirror.PlaneHttp.Req do
  @moduledoc false
  @behaviour SymphonyElixir.Mirror.PlaneHttp

  @impl true
  def request(method, url, headers, nil) do
    Req.request(
      method: method,
      url: url,
      headers: headers,
      connect_options: [timeout: 30_000],
      retry: false
    )
    |> normalize()
  end

  def request(method, url, headers, body) when is_map(body) do
    Req.request(
      method: method,
      url: url,
      headers: headers,
      json: body,
      connect_options: [timeout: 30_000],
      retry: false
    )
    |> normalize()
  end

  defp normalize({:ok, %Req.Response{status: status, body: body}}) do
    {:ok, %{status: status, body: body}}
  end

  defp normalize({:error, reason}), do: {:error, reason}
end
