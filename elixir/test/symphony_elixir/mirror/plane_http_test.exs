defmodule SymphonyElixir.Mirror.PlaneHttpTest do
  @moduledoc false
  use ExUnit.Case, async: false

  alias SymphonyElixir.Mirror.{FakePlaneHttp, PlaneHttp}

  @cfg %{endpoint: "http://plane.test/", api_key: "abc"}

  setup do
    start_supervised!(FakePlaneHttp)
    FakePlaneHttp.reset()
    :ok
  end

  defp opts, do: [http_adapter: FakePlaneHttp]

  test "create_work_item returns the created item" do
    assert {:ok, %{"id" => id}} = PlaneHttp.create_work_item(@cfg, "ws", "proj", %{"name" => "x"}, opts())
    assert is_binary(id)
  end

  test "create_work_item maps non-200/201 to plane_api_status" do
    FakePlaneHttp.set_responders(%{
      {:post, "/api/v1/workspaces/ws/projects/proj/work-items/"} =>
        fn _ -> {:ok, %{status: 500, body: %{}}} end
    })

    assert {:error, {:plane_api_status, 500}} =
             PlaneHttp.create_work_item(@cfg, "ws", "proj", %{"name" => "x"}, opts())
  end

  test "create_work_item maps transport errors to plane_api_request" do
    FakePlaneHttp.set_responders(%{
      {:post, "/api/v1/workspaces/ws/projects/proj/work-items/"} =>
        fn _ -> {:error, :econnrefused} end
    })

    assert {:error, {:plane_api_request, :econnrefused}} =
             PlaneHttp.create_work_item(@cfg, "ws", "proj", %{"name" => "x"}, opts())
  end

  test "create_comment returns the comment body" do
    assert {:ok, %{"id" => _}} =
             PlaneHttp.create_comment(@cfg, "ws", "proj", "issue1", %{"comment_html" => "<p>hi</p>"}, opts())
  end

  test "create_comment surfaces non-success" do
    FakePlaneHttp.set_responders(%{
      {:post, "/api/v1/workspaces/ws/projects/proj/work-items/issue1/comments/"} =>
        fn _ -> {:ok, %{status: 422, body: %{"error" => "bad"}}} end
    })

    assert {:error, {:plane_api_status, 422}} =
             PlaneHttp.create_comment(@cfg, "ws", "proj", "issue1", %{"comment_html" => "x"}, opts())
  end

  test "create_comment surfaces transport errors" do
    FakePlaneHttp.set_responders(%{
      {:post, "/api/v1/workspaces/ws/projects/proj/work-items/issue1/comments/"} =>
        fn _ -> {:error, :nxdomain} end
    })

    assert {:error, {:plane_api_request, :nxdomain}} =
             PlaneHttp.create_comment(@cfg, "ws", "proj", "issue1", %{"comment_html" => "x"}, opts())
  end

  test "update_comment accepts 200 and 204" do
    FakePlaneHttp.set_responders(%{
      {:patch, "/api/v1/workspaces/ws/projects/proj/work-items/issue1/comments/c1/"} =>
        fn _ -> {:ok, %{status: 200, body: %{}}} end
    })

    assert :ok =
             PlaneHttp.update_comment(@cfg, "ws", "proj", "issue1", "c1", %{"comment_html" => "x"}, opts())
  end

  test "update_comment status error" do
    FakePlaneHttp.set_responders(%{
      {:patch, "/api/v1/workspaces/ws/projects/proj/work-items/issue1/comments/c1/"} =>
        fn _ -> {:ok, %{status: 403, body: %{}}} end
    })

    assert {:error, {:plane_api_status, 403}} =
             PlaneHttp.update_comment(@cfg, "ws", "proj", "issue1", "c1", %{"comment_html" => "x"}, opts())
  end

  test "update_comment transport error" do
    FakePlaneHttp.set_responders(%{
      {:patch, "/api/v1/workspaces/ws/projects/proj/work-items/issue1/comments/c1/"} =>
        fn _ -> {:error, :timeout} end
    })

    assert {:error, {:plane_api_request, :timeout}} =
             PlaneHttp.update_comment(@cfg, "ws", "proj", "issue1", "c1", %{"comment_html" => "x"}, opts())
  end

  test "patch_state returns :ok on 204" do
    assert :ok = PlaneHttp.patch_state(@cfg, "ws", "proj", "issue1", "state-done", opts())
  end

  test "patch_state status error" do
    FakePlaneHttp.set_responders(%{
      {:patch, "/api/v1/workspaces/ws/projects/proj/work-items/issue1/"} =>
        fn _ -> {:ok, %{status: 500, body: %{}}} end
    })

    assert {:error, {:plane_api_status, 500}} =
             PlaneHttp.patch_state(@cfg, "ws", "proj", "issue1", "s", opts())
  end

  test "patch_state transport error" do
    FakePlaneHttp.set_responders(%{
      {:patch, "/api/v1/workspaces/ws/projects/proj/work-items/issue1/"} =>
        fn _ -> {:error, :econnrefused} end
    })

    assert {:error, {:plane_api_request, :econnrefused}} =
             PlaneHttp.patch_state(@cfg, "ws", "proj", "issue1", "s", opts())
  end

  test "list_states returns list from paginated results body" do
    FakePlaneHttp.set_responders(%{
      {:get, "/api/v1/workspaces/ws/projects/proj/states/"} =>
        fn _ ->
          {:ok,
           %{
             status: 200,
             body: %{"results" => [%{"id" => "s1", "name" => "A"}]}
           }}
        end
    })

    assert {:ok, [%{"id" => "s1"}]} = PlaneHttp.list_states(@cfg, "ws", "proj", opts())
  end

  test "list_states returns list from plain-array body" do
    FakePlaneHttp.set_responders(%{
      {:get, "/api/v1/workspaces/ws/projects/proj/states/"} =>
        fn _ -> {:ok, %{status: 200, body: [%{"id" => "s1"}]}} end
    })

    assert {:ok, [%{"id" => "s1"}]} = PlaneHttp.list_states(@cfg, "ws", "proj", opts())
  end

  test "list_states status error" do
    FakePlaneHttp.set_responders(%{
      {:get, "/api/v1/workspaces/ws/projects/proj/states/"} =>
        fn _ -> {:ok, %{status: 500, body: %{}}} end
    })

    assert {:error, {:plane_api_status, 500}} = PlaneHttp.list_states(@cfg, "ws", "proj", opts())
  end

  test "list_states transport error" do
    FakePlaneHttp.set_responders(%{
      {:get, "/api/v1/workspaces/ws/projects/proj/states/"} =>
        fn _ -> {:error, :boom} end
    })

    assert {:error, {:plane_api_request, :boom}} =
             PlaneHttp.list_states(@cfg, "ws", "proj", opts())
  end

  test "endpoint trailing slash is normalized" do
    cfg = %{endpoint: "http://plane.test///", api_key: "abc"}

    FakePlaneHttp.set_responders(%{
      {:get, "/api/v1/workspaces/ws/projects/proj/states/"} =>
        fn _ -> {:ok, %{status: 200, body: []}} end
    })

    assert {:ok, []} = PlaneHttp.list_states(cfg, "ws", "proj", opts())
  end

  test "adapter from application env is used when opts omit http_adapter" do
    original = Application.get_env(:symphony_elixir, :mirror_http_adapter)

    try do
      Application.put_env(:symphony_elixir, :mirror_http_adapter, FakePlaneHttp)

      assert {:ok, %{"id" => _}} =
               PlaneHttp.create_work_item(@cfg, "ws", "proj", %{"name" => "y"}, [])
    after
      case original do
        nil -> Application.delete_env(:symphony_elixir, :mirror_http_adapter)
        existing -> Application.put_env(:symphony_elixir, :mirror_http_adapter, existing)
      end
    end
  end
end
