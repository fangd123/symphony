defmodule SymphonyElixir.Mirror.Router do
  @moduledoc """
  Resolves `cwd` from a mirror event to a Plane project binding.

  The router is a pure function of the parsed `Mirror` config and the event's
  `cwd`. It does no filesystem or API work; P4 wires the binding into an actual
  Plane gateway.

  Selection rules:

  1. Only entries whose `path` is a proper prefix of `cwd` are candidates.
     "Proper" means either an exact match, or `cwd` starts with `path` followed
     by a directory separator. A cwd of `/home/ubuntu/ai_manager2` must not
     match a configured `/home/ubuntu/ai_manager` — the separator test prevents
     that class of accident.
  2. Among candidates, the longest `path` wins (most specific match).
  3. If no candidate matches, the fallback Plane project (when configured) is
     used. Otherwise the event is dropped.

  Paths on both sides are `Path.expand/1`-ed so `~/foo` on one side matches
  `/home/me/foo` on the other.
  """

  alias SymphonyElixir.Config.Schema.Mirror
  alias SymphonyElixir.Config.Schema.MirrorProject

  @type binding :: %{
          plane_workspace_slug: String.t(),
          plane_project_id: String.t(),
          label: String.t() | nil,
          match: :exact | :prefix | :fallback
        }

  @type route_result ::
          {:ok, binding()}
          | {:drop, :no_cwd | :no_match_no_fallback | :mirror_disabled}

  @spec route(Mirror.t() | nil, String.t() | nil) :: route_result()
  def route(nil, _cwd), do: {:drop, :mirror_disabled}
  def route(%Mirror{enabled: false}, _cwd), do: {:drop, :mirror_disabled}
  def route(%Mirror{}, nil), do: {:drop, :no_cwd}
  def route(%Mirror{}, cwd) when not is_binary(cwd), do: {:drop, :no_cwd}
  def route(%Mirror{}, ""), do: {:drop, :no_cwd}

  def route(%Mirror{} = mirror, cwd) when is_binary(cwd) do
    expanded = Path.expand(cwd)

    case best_match(mirror.projects, expanded) do
      {:ok, project, match_kind} ->
        {:ok,
         %{
           plane_workspace_slug: project.plane_workspace_slug,
           plane_project_id: project.plane_project_id,
           label: project.label,
           match: match_kind
         }}

      :none ->
        fallback(mirror)
    end
  end

  defp best_match(projects, cwd) when is_list(projects) do
    projects
    |> Enum.flat_map(fn %MirrorProject{} = project ->
      case classify(project.path, cwd) do
        {match, expanded} ->
          [{match, String.length(expanded), project}]

        :no_match ->
          []
      end
    end)
    |> Enum.sort_by(fn {kind, length, _project} -> {rank(kind), -length} end)
    |> case do
      [] -> :none
      [{kind, _length, project} | _] -> {:ok, project, kind}
    end
  end

  defp classify(nil, _cwd), do: :no_match

  defp classify(path, cwd) do
    expanded_path = Path.expand(path)

    cond do
      expanded_path == cwd ->
        {:exact, expanded_path}

      String.starts_with?(cwd, expanded_path <> "/") ->
        {:prefix, expanded_path}

      true ->
        :no_match
    end
  end

  # Exact matches beat prefix matches when both are the same length (rare, but
  # deterministic).
  defp rank(:exact), do: 0
  defp rank(:prefix), do: 1

  defp fallback(%Mirror{
         fallback_plane_workspace_slug: slug,
         fallback_plane_project_id: project_id
       })
       when is_binary(slug) and is_binary(project_id) do
    {:ok,
     %{
       plane_workspace_slug: slug,
       plane_project_id: project_id,
       label: "fallback",
       match: :fallback
     }}
  end

  defp fallback(%Mirror{}), do: {:drop, :no_match_no_fallback}
end
