defmodule SymphonyElixir.Codex.DynamicToolTest do
  use SymphonyElixir.TestSupport

  alias SymphonyElixir.Codex.DynamicTool

  defmodule FakePlaneClient do
    def request(method, path, opts) do
      send(recipient(), {:plane_request_called, method, path, opts})
      {:ok, %{status: 200, body: %{"ok" => true}}}
    end

    def list_comments(issue_id) do
      send(recipient(), {:plane_list_comments_called, issue_id})
      {:ok, [%{"id" => "comment-1", "comment_html" => "<h2>Codex Workpad</h2>"}]}
    end

    def create_comment(issue_id, body) do
      send(recipient(), {:plane_create_comment_called, issue_id, body})
      :ok
    end

    def update_comment(issue_id, comment_id, body) do
      send(recipient(), {:plane_update_comment_called, issue_id, comment_id, body})
      :ok
    end

    def update_issue_state(issue_id, state_name) do
      send(recipient(), {:plane_update_issue_state_called, issue_id, state_name})
      :ok
    end

    def list_links(issue_id) do
      send(recipient(), {:plane_list_links_called, issue_id})
      {:ok, [%{"id" => "link-1", "url" => "https://example.com/pr"}]}
    end

    def create_link(issue_id, title, url) do
      send(recipient(), {:plane_create_link_called, issue_id, title, url})
      {:ok, %{"id" => "link-1", "title" => title, "url" => url}}
    end

    defp recipient do
      Process.get({__MODULE__, :recipient})
    end
  end

  setup do
    Process.put({FakePlaneClient, :recipient}, self())
    :ok
  end

  test "tool_specs advertises the supported input contracts" do
    assert [
             %{
               "description" => linear_description,
               "inputSchema" => %{
                 "properties" => %{
                   "query" => _,
                   "variables" => _
                 },
                 "required" => ["query"],
                 "type" => "object"
               },
               "name" => "linear_graphql"
             },
             %{
               "description" => plane_description,
               "inputSchema" => %{
                 "properties" => %{
                   "action" => _,
                   "issue_id" => _,
                   "method" => _,
                   "path" => _
                 },
                 "required" => ["action"],
                 "type" => "object"
               },
               "name" => "plane_api"
             }
           ] = DynamicTool.tool_specs()

    assert linear_description =~ "Linear"
    assert plane_description =~ "Plane"
  end

  test "unsupported tools return a failure payload with the supported tool list" do
    response = DynamicTool.execute("not_a_real_tool", %{})

    assert response["success"] == false

    assert Jason.decode!(response["output"]) == %{
             "error" => %{
               "message" => ~s(Unsupported dynamic tool: "not_a_real_tool".),
               "supportedTools" => ["linear_graphql", "plane_api"]
             }
           }

    assert response["contentItems"] == [
             %{
               "type" => "inputText",
               "text" => response["output"]
             }
           ]
  end

  test "linear_graphql returns successful GraphQL responses as tool text" do
    test_pid = self()

    response =
      DynamicTool.execute(
        "linear_graphql",
        %{
          "query" => "query Viewer { viewer { id } }",
          "variables" => %{"includeTeams" => false}
        },
        linear_client: fn query, variables, opts ->
          send(test_pid, {:linear_client_called, query, variables, opts})
          {:ok, %{"data" => %{"viewer" => %{"id" => "usr_123"}}}}
        end
      )

    assert_received {:linear_client_called, "query Viewer { viewer { id } }", %{"includeTeams" => false}, []}

    assert response["success"] == true
    assert Jason.decode!(response["output"]) == %{"data" => %{"viewer" => %{"id" => "usr_123"}}}
    assert response["contentItems"] == [%{"type" => "inputText", "text" => response["output"]}]
  end

  test "linear_graphql accepts a raw GraphQL query string" do
    test_pid = self()

    response =
      DynamicTool.execute(
        "linear_graphql",
        "  query Viewer { viewer { id } }  ",
        linear_client: fn query, variables, opts ->
          send(test_pid, {:linear_client_called, query, variables, opts})
          {:ok, %{"data" => %{"viewer" => %{"id" => "usr_456"}}}}
        end
      )

    assert_received {:linear_client_called, "query Viewer { viewer { id } }", %{}, []}
    assert response["success"] == true
  end

  test "linear_graphql ignores legacy operationName arguments" do
    test_pid = self()

    response =
      DynamicTool.execute(
        "linear_graphql",
        %{"query" => "query Viewer { viewer { id } }", "operationName" => "Viewer"},
        linear_client: fn query, variables, opts ->
          send(test_pid, {:linear_client_called, query, variables, opts})
          {:ok, %{"data" => %{"viewer" => %{"id" => "usr_789"}}}}
        end
      )

    assert_received {:linear_client_called, "query Viewer { viewer { id } }", %{}, []}
    assert response["success"] == true
  end

  test "linear_graphql passes multi-operation documents through unchanged" do
    test_pid = self()

    query = """
    query Viewer { viewer { id } }
    query Teams { teams { nodes { id } } }
    """

    response =
      DynamicTool.execute(
        "linear_graphql",
        %{"query" => query},
        linear_client: fn forwarded_query, variables, opts ->
          send(test_pid, {:linear_client_called, forwarded_query, variables, opts})
          {:ok, %{"errors" => [%{"message" => "Must provide operation name if query contains multiple operations."}]}}
        end
      )

    assert_received {:linear_client_called, forwarded_query, %{}, []}
    assert forwarded_query == String.trim(query)
    assert response["success"] == false
  end

  test "linear_graphql rejects blank raw query strings even when using the default client" do
    response = DynamicTool.execute("linear_graphql", "   ")

    assert response["success"] == false

    assert Jason.decode!(response["output"]) == %{
             "error" => %{
               "message" => "`linear_graphql` requires a non-empty `query` string."
             }
           }
  end

  test "linear_graphql marks GraphQL error responses as failures while preserving the body" do
    response =
      DynamicTool.execute(
        "linear_graphql",
        %{"query" => "mutation BadMutation { nope }"},
        linear_client: fn _query, _variables, _opts ->
          {:ok, %{"errors" => [%{"message" => "Unknown field `nope`"}], "data" => nil}}
        end
      )

    assert response["success"] == false

    assert Jason.decode!(response["output"]) == %{
             "data" => nil,
             "errors" => [%{"message" => "Unknown field `nope`"}]
           }
  end

  test "linear_graphql marks atom-key GraphQL error responses as failures" do
    response =
      DynamicTool.execute(
        "linear_graphql",
        %{"query" => "query Viewer { viewer { id } }"},
        linear_client: fn _query, _variables, _opts ->
          {:ok, %{errors: [%{message: "boom"}], data: nil}}
        end
      )

    assert response["success"] == false
  end

  test "linear_graphql validates required arguments before calling Linear" do
    response =
      DynamicTool.execute(
        "linear_graphql",
        %{"variables" => %{"commentId" => "comment-1"}},
        linear_client: fn _query, _variables, _opts ->
          flunk("linear client should not be called when arguments are invalid")
        end
      )

    assert response["success"] == false

    assert Jason.decode!(response["output"]) == %{
             "error" => %{
               "message" => "`linear_graphql` requires a non-empty `query` string."
             }
           }

    blank_query =
      DynamicTool.execute(
        "linear_graphql",
        %{"query" => "   "},
        linear_client: fn _query, _variables, _opts ->
          flunk("linear client should not be called when the query is blank")
        end
      )

    assert blank_query["success"] == false
  end

  test "linear_graphql rejects invalid argument types" do
    response =
      DynamicTool.execute(
        "linear_graphql",
        [:not, :valid],
        linear_client: fn _query, _variables, _opts ->
          flunk("linear client should not be called when arguments are invalid")
        end
      )

    assert response["success"] == false

    assert Jason.decode!(response["output"]) == %{
             "error" => %{
               "message" => "`linear_graphql` expects either a GraphQL query string or an object with `query` and optional `variables`."
             }
           }
  end

  test "linear_graphql rejects invalid variables" do
    response =
      DynamicTool.execute(
        "linear_graphql",
        %{"query" => "query Viewer { viewer { id } }", "variables" => ["bad"]},
        linear_client: fn _query, _variables, _opts ->
          flunk("linear client should not be called when variables are invalid")
        end
      )

    assert response["success"] == false

    assert Jason.decode!(response["output"]) == %{
             "error" => %{
               "message" => "`linear_graphql.variables` must be a JSON object when provided."
             }
           }
  end

  test "linear_graphql formats transport and auth failures" do
    missing_token =
      DynamicTool.execute(
        "linear_graphql",
        %{"query" => "query Viewer { viewer { id } }"},
        linear_client: fn _query, _variables, _opts -> {:error, :missing_linear_api_token} end
      )

    assert missing_token["success"] == false

    assert Jason.decode!(missing_token["output"]) == %{
             "error" => %{
               "message" => "Symphony is missing Linear auth. Set `linear.api_key` in `WORKFLOW.md` or export `LINEAR_API_KEY`."
             }
           }

    status_error =
      DynamicTool.execute(
        "linear_graphql",
        %{"query" => "query Viewer { viewer { id } }"},
        linear_client: fn _query, _variables, _opts -> {:error, {:linear_api_status, 503}} end
      )

    assert Jason.decode!(status_error["output"]) == %{
             "error" => %{
               "message" => "Linear GraphQL request failed with HTTP 503.",
               "status" => 503
             }
           }

    request_error =
      DynamicTool.execute(
        "linear_graphql",
        %{"query" => "query Viewer { viewer { id } }"},
        linear_client: fn _query, _variables, _opts -> {:error, {:linear_api_request, :timeout}} end
      )

    assert Jason.decode!(request_error["output"]) == %{
             "error" => %{
               "message" => "Linear GraphQL request failed before receiving a successful response.",
               "reason" => ":timeout"
             }
           }
  end

  test "linear_graphql formats unexpected failures from the client" do
    response =
      DynamicTool.execute(
        "linear_graphql",
        %{"query" => "query Viewer { viewer { id } }"},
        linear_client: fn _query, _variables, _opts -> {:error, :boom} end
      )

    assert response["success"] == false

    assert Jason.decode!(response["output"]) == %{
             "error" => %{
               "message" => "Linear GraphQL tool execution failed.",
               "reason" => ":boom"
             }
           }
  end

  test "linear_graphql falls back to inspect for non-JSON payloads" do
    response =
      DynamicTool.execute(
        "linear_graphql",
        %{"query" => "query Viewer { viewer { id } }"},
        linear_client: fn _query, _variables, _opts -> {:ok, :ok} end
      )

    assert response["success"] == true
    assert response["output"] == ":ok"
  end

  test "plane_api executes high-level comment, state, and link actions" do
    list_comments =
      DynamicTool.execute(
        "plane_api",
        %{"action" => "list_comments", "issue_id" => "issue-1"},
        plane_client: FakePlaneClient
      )

    assert_received {:plane_list_comments_called, "issue-1"}
    assert list_comments["success"] == true
    assert [%{"id" => "comment-1"}] = Jason.decode!(list_comments["output"])

    create_comment =
      DynamicTool.execute(
        "plane_api",
        %{"action" => "create_comment", "issue_id" => "issue-1", "body" => "## Codex Workpad"},
        plane_client: FakePlaneClient
      )

    assert_received {:plane_create_comment_called, "issue-1", "## Codex Workpad"}
    assert create_comment["success"] == true
    assert Jason.decode!(create_comment["output"]) == %{"success" => true}

    update_comment =
      DynamicTool.execute(
        "plane_api",
        %{
          "action" => "update_comment",
          "issue_id" => "issue-1",
          "comment_id" => "comment-1",
          "body" => "updated"
        },
        plane_client: FakePlaneClient
      )

    assert_received {:plane_update_comment_called, "issue-1", "comment-1", "updated"}
    assert update_comment["success"] == true

    update_state =
      DynamicTool.execute(
        "plane_api",
        %{"action" => "update_issue_state", "issue_id" => "issue-1", "state_name" => "Human Review"},
        plane_client: FakePlaneClient
      )

    assert_received {:plane_update_issue_state_called, "issue-1", "Human Review"}
    assert update_state["success"] == true

    list_links =
      DynamicTool.execute(
        "plane_api",
        %{"action" => "list_links", "issue_id" => "issue-1"},
        plane_client: FakePlaneClient
      )

    assert_received {:plane_list_links_called, "issue-1"}
    assert [%{"id" => "link-1"}] = Jason.decode!(list_links["output"])

    create_link =
      DynamicTool.execute(
        "plane_api",
        %{
          "action" => "create_link",
          "issue_id" => "issue-1",
          "title" => "GitHub PR",
          "url" => "https://example.com/pr"
        },
        plane_client: FakePlaneClient
      )

    assert_received {:plane_create_link_called, "issue-1", "GitHub PR", "https://example.com/pr"}
    assert %{"id" => "link-1"} = Jason.decode!(create_link["output"])
  end

  test "plane_api executes generic relative API requests" do
    response =
      DynamicTool.execute(
        "plane_api",
        %{
          "action" => "request",
          "method" => "GET",
          "path" => "/api/v1/workspaces/workspace/projects/project/work-items/",
          "query" => %{"per_page" => 5}
        },
        plane_client: FakePlaneClient
      )

    assert_received {:plane_request_called, "GET", "/api/v1/workspaces/workspace/projects/project/work-items/", [query: %{"per_page" => 5}, body: nil]}
    assert response["success"] == true
    assert Jason.decode!(response["output"]) == %{"body" => %{"ok" => true}, "status" => 200}
  end

  test "plane_api validates arguments and formats Plane failures" do
    missing_action = DynamicTool.execute("plane_api", %{}, plane_client: FakePlaneClient)

    assert missing_action["success"] == false

    assert Jason.decode!(missing_action["output"]) == %{
             "error" => %{"message" => "`plane_api` requires a non-empty `action` string."}
           }

    invalid_arguments = DynamicTool.execute("plane_api", "bad", plane_client: FakePlaneClient)

    assert Jason.decode!(invalid_arguments["output"]) == %{
             "error" => %{"message" => "`plane_api` expects an object with an `action` field."}
           }

    missing_issue =
      DynamicTool.execute("plane_api", %{"action" => "list_comments"}, plane_client: FakePlaneClient)

    assert Jason.decode!(missing_issue["output"]) == %{
             "error" => %{"message" => "`plane_api` requires `issue_id` for this action."}
           }

    unsupported =
      DynamicTool.execute("plane_api", %{"action" => "unknown"}, plane_client: FakePlaneClient)

    assert Jason.decode!(unsupported["output"]) == %{
             "error" => %{"message" => ~s(Unsupported `plane_api` action: "unknown".)}
           }

    status_error =
      DynamicTool.execute(
        "plane_api",
        %{"action" => "list_comments", "issue_id" => "issue-1"},
        plane_client: __MODULE__.FailingPlaneClient
      )

    assert Jason.decode!(status_error["output"]) == %{
             "error" => %{
               "message" => "Plane API request failed with HTTP 503.",
               "status" => 503
             }
           }
  end

  defmodule FailingPlaneClient do
    def list_comments(_issue_id), do: {:error, {:plane_api_status, 503}}
  end
end
