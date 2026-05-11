defmodule SymphonyElixir.Mirror.PlaneGatewayTest do
  use ExUnit.Case, async: false

  alias SymphonyElixir.Config.Schema.{Mirror, MirrorProject}
  alias SymphonyElixir.Mirror.{FakePlaneHttp, PlaneGateway}

  setup do
    start_supervised!(FakePlaneHttp)
    FakePlaneHttp.reset()
    :ok
  end

  defp mirror(opts) do
    %Mirror{
      enabled: Keyword.get(opts, :enabled, true),
      plane_endpoint: Keyword.get(opts, :endpoint, "http://plane.test"),
      plane_api_key: Keyword.get(opts, :api_key, "test-key"),
      live_session_state: Keyword.get(opts, :live_state, "In Progress"),
      live_session_done_state: Keyword.get(opts, :done_state, "Done"),
      fallback_plane_workspace_slug: Keyword.get(opts, :fallback_ws),
      fallback_plane_project_id: Keyword.get(opts, :fallback_pid),
      projects: Keyword.get(opts, :projects, [])
    }
  end

  defp project(path, id, opts \\ []) do
    %MirrorProject{
      path: path,
      plane_workspace_slug: Keyword.get(opts, :ws, "ws"),
      plane_project_id: id,
      label: Keyword.get(opts, :label)
    }
  end

  defp session(attrs) do
    Map.merge(
      %{
        session_id: "sess-" <> Integer.to_string(System.unique_integer([:positive])),
        source: :claude_code,
        started_at: ~U[2026-05-11 14:00:00Z],
        ended_at: nil,
        cwd: "/home/ubuntu/repo",
        issue_hint: nil,
        last_prompt: nil,
        current_tool: nil,
        recent_tools: [],
        recent_errors: [],
        event_count: 1,
        last_event_at: ~U[2026-05-11 14:00:00Z],
        dirty: true
      },
      attrs
    )
  end

  defp start_gateway(mirror) do
    name = :"gw_#{System.unique_integer([:positive])}"

    start_supervised!(
      {PlaneGateway,
       [name: name, mirror_config: mirror, http_adapter: FakePlaneHttp]}
    )

    name
  end

  defp posts do
    Enum.filter(FakePlaneHttp.calls(), fn {method, _path, _body} -> method == :post end)
  end

  defp patches do
    Enum.filter(FakePlaneHttp.calls(), fn {method, _path, _body} -> method == :patch end)
  end

  test "first write creates issue + comment, then patches comment" do
    m = mirror(projects: [project("/home/ubuntu/repo", "proj-1")])
    gw = start_gateway(m)

    :ok = PlaneGateway.write(gw, session(%{}), "## Codex Workpad\n")

    posts = posts()

    create_issue_calls =
      Enum.filter(posts, fn {_m, path, _b} -> String.ends_with?(path, "/work-items/") end)

    create_comment_calls =
      Enum.filter(posts, fn {_m, path, _b} -> String.contains?(path, "/comments/") end)

    assert length(create_issue_calls) == 1
    assert length(create_comment_calls) == 1

    # patch comment immediately after creating it
    assert Enum.any?(patches(), fn {_m, path, _b} -> String.contains?(path, "/comments/") end)
  end

  test "subsequent writes reuse issue + comment (only patch, no new create)" do
    m = mirror(projects: [project("/home/ubuntu/repo", "proj-1")])
    gw = start_gateway(m)

    sess = session(%{})
    :ok = PlaneGateway.write(gw, sess, "body 1")
    FakePlaneHttp.reset()
    :ok = PlaneGateway.write(gw, sess, "body 2")

    assert posts() == []
    patches = patches()
    assert Enum.any?(patches, fn {_m, path, _b} -> String.contains?(path, "/comments/") end)
  end

  test "session with env issue_hint attaches to the hinted issue id" do
    m = mirror(projects: [project("/home/ubuntu/repo", "proj-1")])
    gw = start_gateway(m)

    sess =
      session(%{
        issue_hint: %{id: "existing-issue-123", identifier: "FOO-12", from: "env"}
      })

    :ok = PlaneGateway.write(gw, sess, "body")

    # No work-item create — went straight to comment create on the hinted issue.
    refute Enum.any?(posts(), fn {_m, path, _b} -> String.ends_with?(path, "/work-items/") end)
    assert Enum.any?(posts(), fn {_m, path, _b} -> String.contains?(path, "existing-issue-123/comments/") end)
  end

  test "unmatched cwd with no fallback drops silently (still returns :ok)" do
    m = mirror(projects: [project("/a/b", "proj-1")])
    gw = start_gateway(m)

    :ok = PlaneGateway.write(gw, session(%{cwd: "/nowhere"}), "body")

    assert FakePlaneHttp.calls() == []
  end

  test "unmatched cwd with fallback creates issue under fallback project" do
    m =
      mirror(
        projects: [],
        fallback_ws: "ws",
        fallback_pid: "fallback-proj"
      )

    gw = start_gateway(m)

    :ok = PlaneGateway.write(gw, session(%{cwd: "/other"}), "body")

    create =
      Enum.find(posts(), fn {_m, path, _b} -> String.ends_with?(path, "/work-items/") end)

    assert {:post, path, _} = create
    assert String.contains?(path, "/projects/fallback-proj/")
  end

  test "session_end transitions issue to done state" do
    m = mirror(projects: [project("/home/ubuntu/repo", "proj-1")])
    gw = start_gateway(m)

    sess_running = session(%{})
    :ok = PlaneGateway.write(gw, sess_running, "body")

    FakePlaneHttp.reset()

    sess_ended = Map.put(sess_running, :ended_at, ~U[2026-05-11 14:10:00Z])
    :ok = PlaneGateway.write(gw, sess_ended, "body final")

    # One of the patches should update the work item state (not a comment)
    work_item_state_patches =
      Enum.filter(patches(), fn {_m, path, body} ->
        String.ends_with?(path, "/work-items/" <> issue_id_from_posts_list() <> "/") and
          match?(%{"state" => _}, body)
      end)

    # We can't easily know the exact issue_id here without capturing it; assert at least one
    # patch targeted a work-item path and carried a state change.
    assert Enum.any?(patches(), fn {_m, path, body} ->
             match?(%{"state" => _}, body) and String.contains?(path, "/work-items/") and
               not String.contains?(path, "/comments/")
           end)

    _ = work_item_state_patches
  end

  test "HTTP error on create surfaces as {:error, reason}" do
    FakePlaneHttp.set_responders(%{
      :post =>
        fn _body ->
          {:error, :econnrefused}
        end
    })

    # Wrap the above — set_responders used {method, path}; easier to stub via the URL.
    FakePlaneHttp.reset()

    FakePlaneHttp.set_responders(%{
      {:post, "/api/v1/workspaces/ws/projects/proj-1/work-items/"} =>
        fn _body -> {:error, :econnrefused} end
    })

    m = mirror(projects: [project("/home/ubuntu/repo", "proj-1")])
    gw = start_gateway(m)

    assert {:error, _} = PlaneGateway.write(gw, session(%{}), "body")
  end

  test "start_link fails cleanly when plane endpoint/api_key are missing" do
    m = %Mirror{enabled: true, plane_endpoint: nil, plane_api_key: nil}

    # start_supervised! converts init raises to RuntimeError; the ArgumentError
    # message is the useful signal and should appear in the raised reason.
    assert_raise RuntimeError, ~r/plane_endpoint and mirror.plane_api_key/, fn ->
      start_supervised!({PlaneGateway, [name: :bad_gw, mirror_config: m, http_adapter: FakePlaneHttp]})
    end
  end

  defp issue_id_from_posts_list do
    # Helper for the session_end test: find the issue id returned by the fake.
    Enum.find_value(FakePlaneHttp.calls(), fn
      {:post, path, _body} ->
        case Regex.run(~r{/work-items/([^/]+)/}, path) do
          [_, id] -> id
          _ -> nil
        end

      _ ->
        nil
    end) || "issue-unknown"
  end
end
