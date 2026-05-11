defmodule SymphonyElixir.Mirror.RouterTest do
  use ExUnit.Case, async: true

  alias SymphonyElixir.Config.Schema.{Mirror, MirrorProject}
  alias SymphonyElixir.Mirror.Router

  defp project(path, id, opts \\ []) do
    %MirrorProject{
      path: path,
      plane_workspace_slug: Keyword.get(opts, :workspace, "ws"),
      plane_project_id: id,
      label: Keyword.get(opts, :label)
    }
  end

  defp mirror(projects, opts \\ []) do
    %Mirror{
      enabled: Keyword.get(opts, :enabled, true),
      projects: projects,
      fallback_plane_workspace_slug: Keyword.get(opts, :fallback_ws),
      fallback_plane_project_id: Keyword.get(opts, :fallback_id)
    }
  end

  test "nil mirror config drops with :mirror_disabled" do
    assert {:drop, :mirror_disabled} = Router.route(nil, "/anywhere")
  end

  test "disabled mirror drops with :mirror_disabled" do
    m = mirror([], enabled: false)
    assert {:drop, :mirror_disabled} = Router.route(m, "/anywhere")
  end

  test "nil cwd drops with :no_cwd" do
    m = mirror([project("/a", "id-a")])
    assert {:drop, :no_cwd} = Router.route(m, nil)
  end

  test "non-binary cwd drops with :no_cwd" do
    m = mirror([project("/a", "id-a")])
    assert {:drop, :no_cwd} = Router.route(m, 42)
  end

  test "empty cwd drops with :no_cwd" do
    m = mirror([project("/a", "id-a")])
    assert {:drop, :no_cwd} = Router.route(m, "")
  end

  test "exact match wins with :exact kind" do
    m = mirror([project("/home/ubuntu/repo", "id-1")])
    assert {:ok, binding} = Router.route(m, "/home/ubuntu/repo")
    assert binding.plane_project_id == "id-1"
    assert binding.match == :exact
  end

  test "prefix match on a subdirectory" do
    m = mirror([project("/home/ubuntu/repo", "id-1")])
    assert {:ok, binding} = Router.route(m, "/home/ubuntu/repo/lib/foo")
    assert binding.plane_project_id == "id-1"
    assert binding.match == :prefix
  end

  test "longest prefix wins among multiple candidates" do
    m =
      mirror([
        project("/home/ubuntu", "broad"),
        project("/home/ubuntu/repo", "specific"),
        project("/home/ubuntu/repo/sub", "most-specific")
      ])

    assert {:ok, binding} = Router.route(m, "/home/ubuntu/repo/sub/file")
    assert binding.plane_project_id == "most-specific"
  end

  test "separator boundary prevents ai_manager vs ai_manager2 confusion" do
    m =
      mirror(
        [project("/home/ubuntu/ai_manager", "primary")],
        fallback_ws: "fw",
        fallback_id: "fallback"
      )

    assert {:ok, binding} = Router.route(m, "/home/ubuntu/ai_manager2/file.ex")
    assert binding.match == :fallback
    assert binding.plane_project_id == "fallback"
  end

  test "no match without fallback drops" do
    m = mirror([project("/a/b", "id-1")])
    assert {:drop, :no_match_no_fallback} = Router.route(m, "/c/d")
  end

  test "no match with fallback returns fallback binding" do
    m =
      mirror([project("/a/b", "id-1")],
        fallback_ws: "fallback-ws",
        fallback_id: "fallback-id"
      )

    assert {:ok, binding} = Router.route(m, "/c/d")
    assert binding.plane_project_id == "fallback-id"
    assert binding.plane_workspace_slug == "fallback-ws"
    assert binding.match == :fallback
    assert binding.label == "fallback"
  end

  test "tilde in both config and cwd expand and match" do
    home = System.user_home!()
    m = mirror([project("~/project", "home-id")])
    assert {:ok, binding} = Router.route(m, Path.join(home, "project/sub"))
    assert binding.plane_project_id == "home-id"
  end

  test "label propagates on non-fallback match" do
    m = mirror([project("/work", "id-1", label: "my-service")])
    assert {:ok, binding} = Router.route(m, "/work")
    assert binding.label == "my-service"
  end

  test "nil project path is ignored (guard clause)" do
    m = mirror([%MirrorProject{path: nil, plane_workspace_slug: "w", plane_project_id: "x"}])
    assert {:drop, :no_match_no_fallback} = Router.route(m, "/anywhere")
  end

  test "exact match ranks above prefix of equal length (rare tie case)" do
    # Two projects pointing at the same path — exact should win over prefix, but
    # they're the same in this setup. Verify the sort does not crash on ties.
    m =
      mirror([
        project("/x", "first"),
        project("/x", "second")
      ])

    assert {:ok, binding} = Router.route(m, "/x")
    # Either is acceptable — we assert stable, non-crashing behaviour
    assert binding.plane_project_id in ["first", "second"]
    assert binding.match == :exact
  end

  test "cwd with trailing slash still matches" do
    m = mirror([project("/work", "id-1")])
    assert {:ok, _} = Router.route(m, "/work/")
  end

  test "relative cwd is expanded against current directory before matching" do
    # Path.expand("./x") resolves against File.cwd!() — just confirm we do not crash.
    m = mirror([project("/no/match/here", "id-1")], fallback_ws: "fw", fallback_id: "fid")
    assert {:ok, binding} = Router.route(m, "./nowhere")
    assert binding.match == :fallback
  end
end
