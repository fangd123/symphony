defmodule SymphonyElixir.Mirror.SchemaTest do
  @moduledoc """
  Config.Schema parsing coverage for the `:mirror` section.

  The main workflow tests cover the rest of the schema; this file focuses
  strictly on the mirror sub-embed.
  """

  use ExUnit.Case, async: true

  alias SymphonyElixir.Config.Schema
  alias SymphonyElixir.Config.Schema.{Mirror, MirrorProject}

  test "mirror absent leaves default (disabled, no projects, no fallback)" do
    assert {:ok, settings} = Schema.parse(%{tracker: %{kind: "memory"}})

    assert %Mirror{
             enabled: false,
             projects: [],
             socket_path: nil,
             flush_interval_ms: nil,
             fallback_plane_workspace_slug: nil,
             fallback_plane_project_id: nil
           } = settings.mirror
  end

  test "mirror parses enabled + projects with path expansion" do
    assert {:ok, settings} =
             Schema.parse(%{
               tracker: %{kind: "memory"},
               mirror: %{
                 enabled: true,
                 socket_path: "~/.symphony/mirror.sock",
                 flush_interval_ms: 20_000,
                 projects: [
                   %{
                     path: "/home/ubuntu/repo",
                     plane_workspace_slug: "ws1",
                     plane_project_id: "proj-1",
                     label: "primary"
                   }
                 ]
               }
             })

    assert settings.mirror.enabled == true
    assert settings.mirror.socket_path == "~/.symphony/mirror.sock"
    assert settings.mirror.flush_interval_ms == 20_000

    assert [
             %MirrorProject{
               path: "/home/ubuntu/repo",
               plane_workspace_slug: "ws1",
               plane_project_id: "proj-1",
               label: "primary"
             }
           ] = settings.mirror.projects
  end

  test "mirror expands tilde in project paths" do
    home = System.user_home!()

    assert {:ok, settings} =
             Schema.parse(%{
               tracker: %{kind: "memory"},
               mirror: %{
                 enabled: true,
                 projects: [
                   %{
                     path: "~/code/foo",
                     plane_workspace_slug: "ws",
                     plane_project_id: "pid"
                   }
                 ]
               }
             })

    assert [project] = settings.mirror.projects
    assert project.path == Path.join(home, "code/foo")
  end

  test "mirror project missing required fields reports an error" do
    assert {:error, {:invalid_workflow_config, message}} =
             Schema.parse(%{
               tracker: %{kind: "memory"},
               mirror: %{
                 enabled: true,
                 projects: [
                   %{path: "/x"}
                 ]
               }
             })

    assert message =~ "mirror.projects"
    assert message =~ "plane_workspace_slug"
    assert message =~ "plane_project_id"
  end

  test "mirror flush_interval_ms must be positive" do
    assert {:error, {:invalid_workflow_config, message}} =
             Schema.parse(%{
               tracker: %{kind: "memory"},
               mirror: %{enabled: true, flush_interval_ms: 0}
             })

    assert message =~ "mirror.flush_interval_ms"
  end

  test "mirror fallback requires both workspace and project id" do
    assert {:error, {:invalid_workflow_config, message}} =
             Schema.parse(%{
               tracker: %{kind: "memory"},
               mirror: %{
                 enabled: true,
                 fallback_plane_project_id: "only-id"
               }
             })

    assert message =~ "fallback"
  end

  test "mirror fallback with both fields is accepted" do
    assert {:ok, settings} =
             Schema.parse(%{
               tracker: %{kind: "memory"},
               mirror: %{
                 enabled: true,
                 fallback_plane_workspace_slug: "ws",
                 fallback_plane_project_id: "fallback-id"
               }
             })

    assert settings.mirror.fallback_plane_workspace_slug == "ws"
    assert settings.mirror.fallback_plane_project_id == "fallback-id"
  end

  test "mirror fallback with neither field is accepted (both nil is legal)" do
    assert {:ok, settings} =
             Schema.parse(%{
               tracker: %{kind: "memory"},
               mirror: %{enabled: true}
             })

    assert settings.mirror.fallback_plane_workspace_slug == nil
    assert settings.mirror.fallback_plane_project_id == nil
  end

  test "mirror with string keys (YAML-loaded config) parses correctly" do
    assert {:ok, settings} =
             Schema.parse(%{
               "tracker" => %{"kind" => "memory"},
               "mirror" => %{
                 "enabled" => true,
                 "projects" => [
                   %{
                     "path" => "/x",
                     "plane_workspace_slug" => "ws",
                     "plane_project_id" => "pid"
                   }
                 ]
               }
             })

    assert settings.mirror.enabled == true
    assert [%MirrorProject{path: "/x"}] = settings.mirror.projects
  end
end
