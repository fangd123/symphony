defmodule SymphonyElixir.ExtensionsTest do
  use SymphonyElixir.TestSupport

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias SymphonyElixir.Linear.Adapter
  alias SymphonyElixir.Plane.Adapter, as: PlaneAdapter
  alias SymphonyElixir.Plane.Client, as: PlaneClient
  alias SymphonyElixir.Tracker.Memory

  @endpoint SymphonyElixirWeb.Endpoint

  defmodule FakeLinearClient do
    def fetch_candidate_issues do
      send(self(), :fetch_candidate_issues_called)
      {:ok, [:candidate]}
    end

    def fetch_issues_by_states(states) do
      send(self(), {:fetch_issues_by_states_called, states})
      {:ok, states}
    end

    def fetch_issue_states_by_ids(issue_ids) do
      send(self(), {:fetch_issue_states_by_ids_called, issue_ids})
      {:ok, issue_ids}
    end

    def graphql(query, variables) do
      send(self(), {:graphql_called, query, variables})

      case Process.get({__MODULE__, :graphql_results}) do
        [result | rest] ->
          Process.put({__MODULE__, :graphql_results}, rest)
          result

        _ ->
          Process.get({__MODULE__, :graphql_result})
      end
    end
  end

  defmodule FakePlaneClient do
    def fetch_candidate_issues do
      send(self(), :plane_fetch_candidate_issues_called)
      {:ok, [:plane_candidate]}
    end

    def fetch_issues_by_states(states) do
      send(self(), {:plane_fetch_issues_by_states_called, states})
      {:ok, states}
    end

    def fetch_issue_states_by_ids(issue_ids) do
      send(self(), {:plane_fetch_issue_states_by_ids_called, issue_ids})
      {:ok, issue_ids}
    end

    def create_comment(issue_id, body) do
      send(self(), {:plane_create_comment_called, issue_id, body})
      :ok
    end

    def list_comments(issue_id) do
      send(self(), {:plane_list_comments_called, issue_id})
      {:ok, [%{"id" => "comment-1"}]}
    end

    def update_comment(issue_id, comment_id, body) do
      send(self(), {:plane_update_comment_called, issue_id, comment_id, body})
      :ok
    end

    def list_links(issue_id) do
      send(self(), {:plane_list_links_called, issue_id})
      {:ok, [%{"id" => "link-1"}]}
    end

    def create_link(issue_id, title, url) do
      send(self(), {:plane_create_link_called, issue_id, title, url})
      {:ok, %{"id" => "link-1", "title" => title, "url" => url}}
    end

    def update_issue_state(issue_id, state_name) do
      send(self(), {:plane_update_issue_state_called, issue_id, state_name})
      :ok
    end
  end

  defmodule SlowOrchestrator do
    use GenServer

    def start_link(opts) do
      GenServer.start_link(__MODULE__, :ok, opts)
    end

    def init(:ok), do: {:ok, :ok}

    def handle_call(:snapshot, _from, state) do
      Process.sleep(25)
      {:reply, %{}, state}
    end

    def handle_call(:request_refresh, _from, state) do
      {:reply, :unavailable, state}
    end
  end

  defmodule StaticOrchestrator do
    use GenServer

    def start_link(opts) do
      name = Keyword.fetch!(opts, :name)
      GenServer.start_link(__MODULE__, opts, name: name)
    end

    def init(opts), do: {:ok, opts}

    def handle_call(:snapshot, _from, state) do
      {:reply, Keyword.fetch!(state, :snapshot), state}
    end

    def handle_call(:request_refresh, _from, state) do
      {:reply, Keyword.get(state, :refresh, :unavailable), state}
    end
  end

  setup do
    linear_client_module = Application.get_env(:symphony_elixir, :linear_client_module)
    plane_client_module = Application.get_env(:symphony_elixir, :plane_client_module)

    on_exit(fn ->
      if is_nil(linear_client_module) do
        Application.delete_env(:symphony_elixir, :linear_client_module)
      else
        Application.put_env(:symphony_elixir, :linear_client_module, linear_client_module)
      end

      if is_nil(plane_client_module) do
        Application.delete_env(:symphony_elixir, :plane_client_module)
      else
        Application.put_env(:symphony_elixir, :plane_client_module, plane_client_module)
      end
    end)

    :ok
  end

  setup do
    endpoint_config = Application.get_env(:symphony_elixir, SymphonyElixirWeb.Endpoint, [])

    on_exit(fn ->
      Application.put_env(:symphony_elixir, SymphonyElixirWeb.Endpoint, endpoint_config)
    end)

    :ok
  end

  test "workflow store reloads changes, keeps last good workflow, and falls back when stopped" do
    ensure_workflow_store_running()
    assert {:ok, %{prompt: "You are an agent for this repository."}} = Workflow.current()

    write_workflow_file!(Workflow.workflow_file_path(), prompt: "Second prompt")
    send(WorkflowStore, :poll)

    assert_eventually(fn ->
      match?({:ok, %{prompt: "Second prompt"}}, Workflow.current())
    end)

    File.write!(Workflow.workflow_file_path(), "---\ntracker: [\n---\nBroken prompt\n")
    assert {:error, _reason} = WorkflowStore.force_reload()
    assert {:ok, %{prompt: "Second prompt"}} = Workflow.current()

    third_workflow = Path.join(Path.dirname(Workflow.workflow_file_path()), "THIRD_WORKFLOW.md")
    write_workflow_file!(third_workflow, prompt: "Third prompt")
    Workflow.set_workflow_file_path(third_workflow)
    assert {:ok, %{prompt: "Third prompt"}} = Workflow.current()

    assert :ok = Supervisor.terminate_child(SymphonyElixir.Supervisor, WorkflowStore)
    assert {:ok, %{prompt: "Third prompt"}} = WorkflowStore.current()
    assert :ok = WorkflowStore.force_reload()
    assert {:ok, _pid} = Supervisor.restart_child(SymphonyElixir.Supervisor, WorkflowStore)
  end

  test "workflow store init stops on missing workflow file" do
    missing_path = Path.join(Path.dirname(Workflow.workflow_file_path()), "MISSING_WORKFLOW.md")
    Workflow.set_workflow_file_path(missing_path)

    assert {:stop, {:missing_workflow_file, ^missing_path, :enoent}} = WorkflowStore.init([])
  end

  test "workflow store start_link and poll callback cover missing-file error paths" do
    ensure_workflow_store_running()
    existing_path = Workflow.workflow_file_path()
    manual_path = Path.join(Path.dirname(existing_path), "MANUAL_WORKFLOW.md")
    missing_path = Path.join(Path.dirname(existing_path), "MANUAL_MISSING_WORKFLOW.md")

    assert :ok = Supervisor.terminate_child(SymphonyElixir.Supervisor, WorkflowStore)

    Workflow.set_workflow_file_path(missing_path)

    assert {:error, {:missing_workflow_file, ^missing_path, :enoent}} =
             WorkflowStore.force_reload()

    write_workflow_file!(manual_path, prompt: "Manual workflow prompt")
    Workflow.set_workflow_file_path(manual_path)

    assert {:ok, manual_pid} = WorkflowStore.start_link()
    assert Process.alive?(manual_pid)

    state = :sys.get_state(manual_pid)
    File.write!(manual_path, "---\ntracker: [\n---\nBroken prompt\n")
    assert {:noreply, returned_state} = WorkflowStore.handle_info(:poll, state)
    assert returned_state.workflow.prompt == "Manual workflow prompt"
    refute returned_state.stamp == nil
    assert_receive :poll, 1_100

    Workflow.set_workflow_file_path(missing_path)
    assert {:noreply, path_error_state} = WorkflowStore.handle_info(:poll, returned_state)
    assert path_error_state.workflow.prompt == "Manual workflow prompt"
    assert_receive :poll, 1_100

    Workflow.set_workflow_file_path(manual_path)
    File.rm!(manual_path)
    assert {:noreply, removed_state} = WorkflowStore.handle_info(:poll, path_error_state)
    assert removed_state.workflow.prompt == "Manual workflow prompt"
    assert_receive :poll, 1_100

    Process.exit(manual_pid, :normal)
    restart_result = Supervisor.restart_child(SymphonyElixir.Supervisor, WorkflowStore)

    assert match?({:ok, _pid}, restart_result) or
             match?({:error, {:already_started, _pid}}, restart_result)

    Workflow.set_workflow_file_path(existing_path)
    WorkflowStore.force_reload()
  end

  test "tracker delegates to memory, linear, and plane adapters" do
    issue = %Issue{id: "issue-1", identifier: "MT-1", state: "In Progress"}
    Application.put_env(:symphony_elixir, :memory_tracker_issues, [issue, %{id: "ignored"}])
    Application.put_env(:symphony_elixir, :memory_tracker_recipient, self())
    write_workflow_file!(Workflow.workflow_file_path(), tracker_kind: "memory")

    assert Config.settings!().tracker.kind == "memory"
    assert SymphonyElixir.Tracker.adapter() == Memory
    assert {:ok, [^issue]} = SymphonyElixir.Tracker.fetch_candidate_issues()
    assert {:ok, [^issue]} = SymphonyElixir.Tracker.fetch_issues_by_states([" in progress ", 42])
    assert {:ok, [^issue]} = SymphonyElixir.Tracker.fetch_issue_states_by_ids(["issue-1"])
    assert :ok = SymphonyElixir.Tracker.create_comment("issue-1", "comment")
    assert {:ok, []} = SymphonyElixir.Tracker.list_comments("issue-1")
    assert :ok = SymphonyElixir.Tracker.update_comment("issue-1", "comment-1", "updated")
    assert {:ok, []} = SymphonyElixir.Tracker.list_links("issue-1")

    assert {:ok, %{"id" => "memory-link", "issue_id" => "issue-1", "title" => "PR", "url" => "https://example.com/pr"}} =
             SymphonyElixir.Tracker.create_link("issue-1", "PR", "https://example.com/pr")

    assert :ok = SymphonyElixir.Tracker.update_issue_state("issue-1", "Done")
    assert_receive {:memory_tracker_comment, "issue-1", "comment"}
    assert_receive {:memory_tracker_list_comments, "issue-1"}
    assert_receive {:memory_tracker_update_comment, "issue-1", "comment-1", "updated"}
    assert_receive {:memory_tracker_list_links, "issue-1"}
    assert_receive {:memory_tracker_create_link, "issue-1", "PR", "https://example.com/pr"}
    assert_receive {:memory_tracker_state_update, "issue-1", "Done"}

    Application.delete_env(:symphony_elixir, :memory_tracker_recipient)
    assert :ok = Memory.create_comment("issue-1", "quiet")
    assert {:ok, []} = Memory.list_comments("issue-1")
    assert :ok = Memory.update_comment("issue-1", "comment-1", "quiet")
    assert {:ok, []} = Memory.list_links("issue-1")
    assert {:ok, %{"id" => "memory-link"}} = Memory.create_link("issue-1", "Quiet", "https://example.com")
    assert :ok = Memory.update_issue_state("issue-1", "Quiet")

    write_workflow_file!(Workflow.workflow_file_path(), tracker_kind: "linear")
    assert SymphonyElixir.Tracker.adapter() == Adapter

    write_workflow_file!(Workflow.workflow_file_path(),
      tracker_kind: "plane",
      tracker_endpoint: "http://localhost:8082",
      tracker_api_token: "plane-token",
      tracker_workspace_slug: "workspace",
      tracker_project_id: "project-id"
    )

    assert SymphonyElixir.Tracker.adapter() == PlaneAdapter
  end

  test "plane adapter delegates through configured client module" do
    Application.put_env(:symphony_elixir, :plane_client_module, FakePlaneClient)

    assert {:ok, [:plane_candidate]} = PlaneAdapter.fetch_candidate_issues()
    assert_receive :plane_fetch_candidate_issues_called

    assert {:ok, ["Todo"]} = PlaneAdapter.fetch_issues_by_states(["Todo"])
    assert_receive {:plane_fetch_issues_by_states_called, ["Todo"]}

    assert {:ok, ["issue-1"]} = PlaneAdapter.fetch_issue_states_by_ids(["issue-1"])
    assert_receive {:plane_fetch_issue_states_by_ids_called, ["issue-1"]}

    assert :ok = PlaneAdapter.create_comment("issue-1", "hello")
    assert_receive {:plane_create_comment_called, "issue-1", "hello"}

    assert {:ok, [%{"id" => "comment-1"}]} = PlaneAdapter.list_comments("issue-1")
    assert_receive {:plane_list_comments_called, "issue-1"}

    assert :ok = PlaneAdapter.update_comment("issue-1", "comment-1", "updated")
    assert_receive {:plane_update_comment_called, "issue-1", "comment-1", "updated"}

    assert {:ok, [%{"id" => "link-1"}]} = PlaneAdapter.list_links("issue-1")
    assert_receive {:plane_list_links_called, "issue-1"}

    assert {:ok, %{"id" => "link-1"}} = PlaneAdapter.create_link("issue-1", "PR", "https://example.com/pr")
    assert_receive {:plane_create_link_called, "issue-1", "PR", "https://example.com/pr"}

    assert :ok = PlaneAdapter.update_issue_state("issue-1", "Done")
    assert_receive {:plane_update_issue_state_called, "issue-1", "Done"}
  end

  test "plane client normalizes work items and resolves state names" do
    states = [
      %{"id" => "state-todo", "name" => "Todo"},
      %{"id" => "state-done", "name" => "Done"}
    ]

    item = %{
      "id" => "issue-id",
      "sequence_id" => 42,
      "name" => "Implement local tracker",
      "description_stripped" => "Description",
      "priority" => "2",
      "state_id" => "state-todo",
      "assignee_ids" => ["assignee-1"],
      "labels" => [%{"name" => "Agent"}],
      "created_at" => "2026-05-09T00:00:00Z",
      "updated_at" => "2026-05-09T01:00:00Z"
    }

    issue = PlaneClient.normalize_issue_for_test(item, states)

    assert issue.id == "issue-id"
    assert issue.identifier == "PLANE-42"
    assert issue.title == "Implement local tracker"
    assert issue.description == "Description"
    assert issue.priority == 2
    assert issue.state == "Todo"
    assert issue.assignee_id == "assignee-1"
    assert issue.labels == ["agent"]

    assert PlaneClient.state_ids_for_names_for_test(states, [" todo ", "missing"]) == ["state-todo"]
    assert PlaneClient.html_comment_for_test("a < b\nnext") == "<p>a &lt; b<br>next</p>"
  end

  test "plane client renders markdown comment bodies as Plane HTML" do
    markdown = """
    ## Codex Workpad

    ### Plan
    - [x] Inspect `dashboard`
    - [ ] Update comments

    ```elixir
    assert 1 < 2
    ```
    """

    assert PlaneClient.html_comment_for_test(markdown) ==
             "<h2>Codex Workpad</h2><h3>Plan</h3>" <>
               ~s(<ul><li><input type="checkbox" checked="checked" disabled="disabled"> Inspect <code>dashboard</code></li>) <>
               ~s(<li><input type="checkbox" disabled="disabled"> Update comments</li></ul>) <>
               "<pre><code>assert 1 &lt; 2</code></pre>"
  end

  test "linear adapter delegates reads and validates mutation responses" do
    Application.put_env(:symphony_elixir, :linear_client_module, FakeLinearClient)

    assert {:ok, [:candidate]} = Adapter.fetch_candidate_issues()
    assert_receive :fetch_candidate_issues_called

    assert {:ok, ["Todo"]} = Adapter.fetch_issues_by_states(["Todo"])
    assert_receive {:fetch_issues_by_states_called, ["Todo"]}

    assert {:ok, ["issue-1"]} = Adapter.fetch_issue_states_by_ids(["issue-1"])
    assert_receive {:fetch_issue_states_by_ids_called, ["issue-1"]}

    Process.put(
      {FakeLinearClient, :graphql_result},
      {:ok, %{"data" => %{"commentCreate" => %{"success" => true}}}}
    )

    assert :ok = Adapter.create_comment("issue-1", "hello")
    assert_receive {:graphql_called, create_comment_query, %{body: "hello", issueId: "issue-1"}}
    assert create_comment_query =~ "commentCreate"

    Process.put(
      {FakeLinearClient, :graphql_result},
      {:ok, %{"data" => %{"commentCreate" => %{"success" => false}}}}
    )

    assert {:error, :comment_create_failed} =
             Adapter.create_comment("issue-1", "broken")

    Process.put({FakeLinearClient, :graphql_result}, {:error, :boom})

    assert {:error, :boom} = Adapter.create_comment("issue-1", "boom")

    Process.put({FakeLinearClient, :graphql_result}, {:ok, %{"data" => %{}}})
    assert {:error, :comment_create_failed} = Adapter.create_comment("issue-1", "weird")

    Process.put({FakeLinearClient, :graphql_result}, :unexpected)
    assert {:error, :comment_create_failed} = Adapter.create_comment("issue-1", "odd")

    assert {:error, :unsupported_tracker_operation} = Adapter.list_comments("issue-1")
    assert {:error, :unsupported_tracker_operation} = Adapter.update_comment("issue-1", "comment-1", "body")
    assert {:error, :unsupported_tracker_operation} = Adapter.list_links("issue-1")
    assert {:error, :unsupported_tracker_operation} = Adapter.create_link("issue-1", "PR", "https://example.com/pr")

    Process.put(
      {FakeLinearClient, :graphql_results},
      [
        {:ok,
         %{
           "data" => %{
             "issue" => %{"team" => %{"states" => %{"nodes" => [%{"id" => "state-1"}]}}}
           }
         }},
        {:ok, %{"data" => %{"issueUpdate" => %{"success" => true}}}}
      ]
    )

    assert :ok = Adapter.update_issue_state("issue-1", "Done")
    assert_receive {:graphql_called, state_lookup_query, %{issueId: "issue-1", stateName: "Done"}}
    assert state_lookup_query =~ "states"

    assert_receive {:graphql_called, update_issue_query, %{issueId: "issue-1", stateId: "state-1"}}

    assert update_issue_query =~ "issueUpdate"

    Process.put(
      {FakeLinearClient, :graphql_results},
      [
        {:ok,
         %{
           "data" => %{
             "issue" => %{"team" => %{"states" => %{"nodes" => [%{"id" => "state-1"}]}}}
           }
         }},
        {:ok, %{"data" => %{"issueUpdate" => %{"success" => false}}}}
      ]
    )

    assert {:error, :issue_update_failed} =
             Adapter.update_issue_state("issue-1", "Broken")

    Process.put({FakeLinearClient, :graphql_results}, [{:error, :boom}])

    assert {:error, :boom} = Adapter.update_issue_state("issue-1", "Boom")

    Process.put({FakeLinearClient, :graphql_results}, [{:ok, %{"data" => %{}}}])
    assert {:error, :state_not_found} = Adapter.update_issue_state("issue-1", "Missing")

    Process.put(
      {FakeLinearClient, :graphql_results},
      [
        {:ok,
         %{
           "data" => %{
             "issue" => %{"team" => %{"states" => %{"nodes" => [%{"id" => "state-1"}]}}}
           }
         }},
        {:ok, %{"data" => %{}}}
      ]
    )

    assert {:error, :issue_update_failed} = Adapter.update_issue_state("issue-1", "Weird")

    Process.put(
      {FakeLinearClient, :graphql_results},
      [
        {:ok,
         %{
           "data" => %{
             "issue" => %{"team" => %{"states" => %{"nodes" => [%{"id" => "state-1"}]}}}
           }
         }},
        :unexpected
      ]
    )

    assert {:error, :issue_update_failed} = Adapter.update_issue_state("issue-1", "Odd")
  end

  test "phoenix observability api preserves state, issue, and refresh responses" do
    snapshot = static_snapshot()
    orchestrator_name = Module.concat(__MODULE__, :ObservabilityApiOrchestrator)

    {:ok, _pid} =
      StaticOrchestrator.start_link(
        name: orchestrator_name,
        snapshot: snapshot,
        refresh: %{
          queued: true,
          coalesced: false,
          requested_at: DateTime.utc_now(),
          operations: ["poll", "reconcile"]
        }
      )

    start_test_endpoint(orchestrator: orchestrator_name, snapshot_timeout_ms: 50)

    conn = get(build_conn(), "/api/v1/state")
    state_payload = json_response(conn, 200)

    assert state_payload == %{
             "generated_at" => state_payload["generated_at"],
             "counts" => %{"running" => 1, "retrying" => 1},
             "running" => [
               %{
                 "issue_id" => "issue-http",
                 "issue_identifier" => "MT-HTTP",
                 "state" => "In Progress",
                 "worker_host" => nil,
                 "workspace_path" => nil,
                 "session_id" => "thread-http",
                 "turn_count" => 7,
                 "last_event" => "notification",
                 "last_message" => "rendered",
                 "started_at" => state_payload["running"] |> List.first() |> Map.fetch!("started_at"),
                 "last_event_at" => nil,
                 "codex_event_log" => [
                   %{
                     "at" => "2026-01-02T03:04:05Z",
                     "event" => "notification",
                     "message" => "rendered",
                     "session_id" => "thread-http",
                     "turn_count" => 7
                   }
                 ],
                 "tokens" => %{"input_tokens" => 4, "output_tokens" => 8, "total_tokens" => 12}
               }
             ],
             "retrying" => [
               %{
                 "issue_id" => "issue-retry",
                 "issue_identifier" => "MT-RETRY",
                 "attempt" => 2,
                 "due_at" => state_payload["retrying"] |> List.first() |> Map.fetch!("due_at"),
                 "error" => "boom",
                 "worker_host" => nil,
                 "workspace_path" => nil
               }
             ],
             "completed_codex_sessions" => [
               %{
                 "issue_id" => "issue-done",
                 "issue_identifier" => "MT-DONE",
                 "state" => "Done",
                 "worker_host" => nil,
                 "workspace_path" => nil,
                 "session_id" => "thread-done",
                 "turn_count" => 3,
                 "started_at" => state_payload["completed_codex_sessions"] |> List.first() |> Map.fetch!("started_at"),
                 "completed_at" => state_payload["completed_codex_sessions"] |> List.first() |> Map.fetch!("completed_at"),
                 "last_event" => "turn_completed",
                 "last_message" => "回合已完成 (已完成)",
                 "last_event_at" => "2026-01-02T03:05:05Z",
                 "codex_event_log" => [
                   %{
                     "at" => "2026-01-02T03:05:05Z",
                     "event" => "turn_completed",
                     "message" => "回合已完成 (已完成)",
                     "session_id" => "thread-done",
                     "turn_count" => 3
                   }
                 ],
                 "tokens" => %{"input_tokens" => 5, "output_tokens" => 6, "total_tokens" => 11}
               }
             ],
             "codex_totals" => %{
               "input_tokens" => 4,
               "output_tokens" => 8,
               "total_tokens" => 12,
               "seconds_running" => 42.5
             },
             "rate_limits" => %{"primary" => %{"remaining" => 11}}
           }

    conn = get(build_conn(), "/api/v1/MT-HTTP")
    issue_payload = json_response(conn, 200)

    assert issue_payload == %{
             "issue_identifier" => "MT-HTTP",
             "issue_id" => "issue-http",
             "status" => "running",
             "workspace" => %{
               "path" => Path.join(Config.settings!().workspace.root, "MT-HTTP"),
               "host" => nil
             },
             "attempts" => %{"restart_count" => 0, "current_retry_attempt" => 0},
             "running" => %{
               "worker_host" => nil,
               "workspace_path" => nil,
               "session_id" => "thread-http",
               "turn_count" => 7,
               "state" => "In Progress",
               "started_at" => issue_payload["running"]["started_at"],
               "last_event" => "notification",
               "last_message" => "rendered",
               "last_event_at" => nil,
               "codex_event_log" => [
                 %{
                   "at" => "2026-01-02T03:04:05Z",
                   "event" => "notification",
                   "message" => "rendered",
                   "session_id" => "thread-http",
                   "turn_count" => 7
                 }
               ],
               "tokens" => %{"input_tokens" => 4, "output_tokens" => 8, "total_tokens" => 12}
             },
             "retry" => nil,
             "completed_sessions" => [],
             "logs" => %{
               "codex_session_logs" => [
                 %{
                   "at" => "2026-01-02T03:04:05Z",
                   "event" => "notification",
                   "message" => "rendered",
                   "session_id" => "thread-http",
                   "turn_count" => 7
                 }
               ]
             },
             "recent_events" => [
               %{
                 "at" => "2026-01-02T03:04:05Z",
                 "event" => "notification",
                 "message" => "rendered",
                 "session_id" => "thread-http",
                 "turn_count" => 7
               }
             ],
             "last_error" => nil,
             "tracked" => %{}
           }

    conn = get(build_conn(), "/api/v1/MT-DONE")
    completed_issue_payload = json_response(conn, 200)

    assert %{
             "issue_identifier" => "MT-DONE",
             "issue_id" => "issue-done",
             "status" => "completed",
             "running" => nil,
             "retry" => nil,
             "completed_sessions" => [
               %{
                 "issue_identifier" => "MT-DONE",
                 "last_message" => "回合已完成 (已完成)"
               }
             ],
             "logs" => %{
               "codex_session_logs" => [
                 %{
                   "event" => "turn_completed",
                   "message" => "回合已完成 (已完成)",
                   "session_id" => "thread-done"
                 }
               ]
             }
           } = completed_issue_payload

    conn = get(build_conn(), "/api/v1/MT-RETRY")

    assert %{"status" => "retrying", "retry" => %{"attempt" => 2, "error" => "boom"}} =
             json_response(conn, 200)

    conn = get(build_conn(), "/api/v1/MT-MISSING")

    assert json_response(conn, 404) == %{
             "error" => %{"code" => "issue_not_found", "message" => "Issue not found"}
           }

    conn = post(build_conn(), "/api/v1/refresh", %{})

    assert %{"queued" => true, "coalesced" => false, "operations" => ["poll", "reconcile"]} =
             json_response(conn, 202)
  end

  test "phoenix observability api preserves 405, 404, and unavailable behavior" do
    unavailable_orchestrator = Module.concat(__MODULE__, :UnavailableOrchestrator)
    start_test_endpoint(orchestrator: unavailable_orchestrator, snapshot_timeout_ms: 5)

    assert json_response(post(build_conn(), "/api/v1/state", %{}), 405) ==
             %{"error" => %{"code" => "method_not_allowed", "message" => "Method not allowed"}}

    assert json_response(get(build_conn(), "/api/v1/refresh"), 405) ==
             %{"error" => %{"code" => "method_not_allowed", "message" => "Method not allowed"}}

    assert json_response(post(build_conn(), "/", %{}), 405) ==
             %{"error" => %{"code" => "method_not_allowed", "message" => "Method not allowed"}}

    assert json_response(post(build_conn(), "/api/v1/MT-1", %{}), 405) ==
             %{"error" => %{"code" => "method_not_allowed", "message" => "Method not allowed"}}

    assert json_response(get(build_conn(), "/unknown"), 404) ==
             %{"error" => %{"code" => "not_found", "message" => "Route not found"}}

    state_payload = json_response(get(build_conn(), "/api/v1/state"), 200)

    assert state_payload ==
             %{
               "generated_at" => state_payload["generated_at"],
               "error" => %{"code" => "snapshot_unavailable", "message" => "Snapshot unavailable"}
             }

    assert json_response(post(build_conn(), "/api/v1/refresh", %{}), 503) ==
             %{
               "error" => %{
                 "code" => "orchestrator_unavailable",
                 "message" => "Orchestrator is unavailable"
               }
             }
  end

  test "phoenix observability api coalesces codex stream deltas into readable events" do
    orchestrator_name = Module.concat(__MODULE__, :StreamTimelineOrchestrator)
    event_at = ~U[2026-01-02 03:04:05Z]

    snapshot =
      static_snapshot()
      |> Map.put(:running, [
        %{
          issue_id: "issue-stream",
          identifier: "MT-STREAM",
          state: "In Progress",
          session_id: "thread-stream",
          turn_count: 2,
          codex_app_server_pid: nil,
          last_codex_message: "agent message content streaming: .",
          last_codex_timestamp: DateTime.add(event_at, 13, :second),
          last_codex_event: :notification,
          codex_event_log: [
            %{
              at: event_at,
              event: :notification,
              message: "agent message streaming: The",
              session_id: "thread-stream",
              turn_count: 2
            },
            %{
              at: DateTime.add(event_at, 1, :second),
              event: :notification,
              message: "agent message streaming: Plane",
              session_id: "thread-stream",
              turn_count: 2
            },
            %{
              at: DateTime.add(event_at, 2, :second),
              event: :notification,
              message: "agent message streaming: item",
              session_id: "thread-stream",
              turn_count: 2
            },
            %{
              at: DateTime.add(event_at, 3, :second),
              event: :notification,
              message: "agent message streaming: is",
              session_id: "thread-stream",
              turn_count: 2
            },
            %{
              at: DateTime.add(event_at, 4, :second),
              event: :notification,
              message: "agent message streaming: now",
              session_id: "thread-stream",
              turn_count: 2
            },
            %{
              at: DateTime.add(event_at, 5, :second),
              event: :notification,
              message: "agent message streaming: in",
              session_id: "thread-stream",
              turn_count: 2
            },
            %{
              at: DateTime.add(event_at, 6, :second),
              event: :notification,
              message: "agent message streaming: `",
              session_id: "thread-stream",
              turn_count: 2
            },
            %{
              at: DateTime.add(event_at, 7, :second),
              event: :notification,
              message: "agent message streaming: Human",
              session_id: "thread-stream",
              turn_count: 2
            },
            %{
              at: DateTime.add(event_at, 8, :second),
              event: :notification,
              message: "agent message streaming: Review",
              session_id: "thread-stream",
              turn_count: 2
            },
            %{
              at: DateTime.add(event_at, 9, :second),
              event: :notification,
              message: "agent message streaming: `.",
              session_id: "thread-stream",
              turn_count: 2
            },
            %{
              at: DateTime.add(event_at, 10, :second),
              event: :notification,
              message: "thread token usage updated (in 1, out 2, total 3)",
              session_id: "thread-stream",
              turn_count: 2
            },
            %{
              at: DateTime.add(event_at, 11, :second),
              event: :notification,
              message: "agent message content streaming: clean",
              session_id: "thread-stream",
              turn_count: 2
            },
            %{
              at: DateTime.add(event_at, 12, :second),
              event: :notification,
              message: "agent message content streaming: ly",
              session_id: "thread-stream",
              turn_count: 2
            },
            %{
              at: DateTime.add(event_at, 13, :second),
              event: :notification,
              message: "agent message content streaming: .",
              session_id: "thread-stream",
              turn_count: 2
            }
          ],
          codex_input_tokens: 1,
          codex_output_tokens: 2,
          codex_total_tokens: 3,
          started_at: event_at
        }
      ])
      |> Map.put(:completed_codex_sessions, [])

    {:ok, _pid} =
      StaticOrchestrator.start_link(
        name: orchestrator_name,
        snapshot: snapshot
      )

    start_test_endpoint(orchestrator: orchestrator_name, snapshot_timeout_ms: 50)

    state_payload = json_response(get(build_conn(), "/api/v1/state"), 200)
    running_entry = state_payload["running"] |> List.first()

    assert running_entry["last_message"] == "助手消息: cleanly."

    assert [
             %{
               "message" => "助手消息: The Plane item is now in `Human Review`.",
               "at" => "2026-01-02T03:04:14Z"
             },
             %{"message" => "线程 token 用量已更新 (in 1, out 2, total 3)"},
             %{
               "message" => "助手消息: cleanly.",
               "at" => "2026-01-02T03:04:18Z"
             }
           ] = Map.fetch!(running_entry, "codex_event_log")

    conn = get(build_conn(), "/api/v1/MT-STREAM")
    issue_payload = json_response(conn, 200)

    assert Enum.map(issue_payload["logs"]["codex_session_logs"], & &1["message"]) == [
             "助手消息: The Plane item is now in `Human Review`.",
             "线程 token 用量已更新 (in 1, out 2, total 3)",
             "助手消息: cleanly."
           ]
  end

  test "phoenix observability api joins Chinese codex stream deltas without spaces" do
    orchestrator_name = Module.concat(__MODULE__, :ChineseStreamTimelineOrchestrator)
    event_at = ~U[2026-01-02 03:04:05Z]

    snapshot =
      static_snapshot()
      |> Map.put(:running, [
        %{
          issue_id: "issue-chinese-stream",
          identifier: "MT-ZH",
          state: "In Progress",
          session_id: "thread-zh",
          turn_count: 1,
          codex_app_server_pid: nil,
          last_codex_message: "agent message streaming: 了",
          last_codex_timestamp: DateTime.add(event_at, 3, :second),
          last_codex_event: :notification,
          codex_event_log: [
            %{
              at: event_at,
              event: :notification,
              message: "agent message streaming: 我",
              session_id: "thread-zh",
              turn_count: 1
            },
            %{
              at: DateTime.add(event_at, 1, :second),
              event: :notification,
              message: "agent message streaming: 已",
              session_id: "thread-zh",
              turn_count: 1
            },
            %{
              at: DateTime.add(event_at, 2, :second),
              event: :notification,
              message: "agent message streaming: 完成",
              session_id: "thread-zh",
              turn_count: 1
            },
            %{
              at: DateTime.add(event_at, 3, :second),
              event: :notification,
              message: "agent message streaming: 了",
              session_id: "thread-zh",
              turn_count: 1
            }
          ],
          codex_input_tokens: 1,
          codex_output_tokens: 2,
          codex_total_tokens: 3,
          started_at: event_at
        }
      ])
      |> Map.put(:completed_codex_sessions, [])

    {:ok, _pid} =
      StaticOrchestrator.start_link(
        name: orchestrator_name,
        snapshot: snapshot
      )

    start_test_endpoint(orchestrator: orchestrator_name, snapshot_timeout_ms: 50)

    state_payload = json_response(get(build_conn(), "/api/v1/state"), 200)
    running_entry = state_payload["running"] |> List.first()

    assert running_entry["last_message"] == "助手消息: 我已完成了"
    assert [%{"message" => "助手消息: 我已完成了"}] = Map.fetch!(running_entry, "codex_event_log")
  end

  test "phoenix observability api preserves snapshot timeout behavior" do
    timeout_orchestrator = Module.concat(__MODULE__, :TimeoutOrchestrator)
    {:ok, _pid} = SlowOrchestrator.start_link(name: timeout_orchestrator)
    start_test_endpoint(orchestrator: timeout_orchestrator, snapshot_timeout_ms: 1)

    timeout_payload = json_response(get(build_conn(), "/api/v1/state"), 200)

    assert timeout_payload ==
             %{
               "generated_at" => timeout_payload["generated_at"],
               "error" => %{"code" => "snapshot_timeout", "message" => "Snapshot timed out"}
             }
  end

  test "dashboard bootstraps liveview from embedded static assets" do
    orchestrator_name = Module.concat(__MODULE__, :AssetOrchestrator)

    {:ok, _pid} =
      StaticOrchestrator.start_link(
        name: orchestrator_name,
        snapshot: static_snapshot(),
        refresh: %{
          queued: true,
          coalesced: false,
          requested_at: DateTime.utc_now(),
          operations: ["poll"]
        }
      )

    start_test_endpoint(orchestrator: orchestrator_name, snapshot_timeout_ms: 50)

    html = html_response(get(build_conn(), "/"), 200)
    assert html =~ "/dashboard.css"
    assert html =~ "/vendor/phoenix_html/phoenix_html.js"
    assert html =~ "/vendor/phoenix/phoenix.js"
    assert html =~ "/vendor/phoenix_live_view/phoenix_live_view.js"
    refute html =~ "/assets/app.js"
    refute html =~ "<style>"

    dashboard_css = response(get(build_conn(), "/dashboard.css"), 200)
    assert dashboard_css =~ ":root {"
    assert dashboard_css =~ ".status-badge-live"
    assert dashboard_css =~ "[data-phx-main].phx-connected .status-badge-live"
    assert dashboard_css =~ "[data-phx-main].phx-connected .status-badge-offline"

    phoenix_html_js = response(get(build_conn(), "/vendor/phoenix_html/phoenix_html.js"), 200)
    assert phoenix_html_js =~ "phoenix.link.click"

    phoenix_js = response(get(build_conn(), "/vendor/phoenix/phoenix.js"), 200)
    assert phoenix_js =~ "var Phoenix = (() => {"

    live_view_js =
      response(get(build_conn(), "/vendor/phoenix_live_view/phoenix_live_view.js"), 200)

    assert live_view_js =~ "var LiveView = (() => {"
  end

  test "dashboard liveview renders and refreshes over pubsub" do
    orchestrator_name = Module.concat(__MODULE__, :DashboardOrchestrator)
    snapshot = static_snapshot()

    {:ok, orchestrator_pid} =
      StaticOrchestrator.start_link(
        name: orchestrator_name,
        snapshot: snapshot,
        refresh: %{
          queued: true,
          coalesced: true,
          requested_at: DateTime.utc_now(),
          operations: ["poll"]
        }
      )

    start_test_endpoint(orchestrator: orchestrator_name, snapshot_timeout_ms: 50)

    {:ok, view, html} = live(build_conn(), "/")
    assert html =~ "Operations Dashboard"
    assert html =~ "MT-HTTP"
    assert html =~ "MT-RETRY"
    assert html =~ "rendered"
    assert html =~ "Runtime"
    assert html =~ "Live"
    assert html =~ "Offline"
    assert html =~ "Copy ID"
    assert html =~ "Codex update"
    assert html =~ "Codex execution timeline"
    assert html =~ "MT-DONE"
    assert html =~ "回合已完成 (已完成)"
    refute html =~ "data-runtime-clock="
    refute html =~ "setInterval(refreshRuntimeClocks"
    refute html =~ "Refresh now"
    refute html =~ "Transport"
    assert html =~ "status-badge-live"
    assert html =~ "status-badge-offline"

    updated_snapshot =
      put_in(snapshot.running, [
        %{
          issue_id: "issue-http",
          identifier: "MT-HTTP",
          state: "In Progress",
          session_id: "thread-http",
          turn_count: 8,
          last_codex_event: :notification,
          last_codex_message: %{
            event: :notification,
            message: %{
              payload: %{
                "method" => "codex/event/agent_message_content_delta",
                "params" => %{
                  "msg" => %{
                    "content" => "structured update"
                  }
                }
              }
            }
          },
          last_codex_timestamp: DateTime.utc_now(),
          codex_input_tokens: 10,
          codex_output_tokens: 12,
          codex_total_tokens: 22,
          codex_event_log: [
            %{
              at: DateTime.utc_now(),
              event: :notification,
              message: "agent message content streaming: structured update",
              session_id: "thread-http",
              turn_count: 8
            }
          ],
          started_at: DateTime.utc_now()
        }
      ])

    :sys.replace_state(orchestrator_pid, fn state ->
      Keyword.put(state, :snapshot, updated_snapshot)
    end)

    StatusDashboard.notify_update()

    assert_eventually(fn ->
      render(view) =~ "助手消息: structured update"
    end)
  end

  test "dashboard liveview renders an unavailable state without crashing" do
    start_test_endpoint(
      orchestrator: Module.concat(__MODULE__, :MissingDashboardOrchestrator),
      snapshot_timeout_ms: 5
    )

    {:ok, _view, html} = live(build_conn(), "/")
    assert html =~ "Snapshot unavailable"
    assert html =~ "snapshot_unavailable"
  end

  test "http server serves embedded assets, accepts form posts, and rejects invalid hosts" do
    spec = HttpServer.child_spec(port: 0)
    assert spec.id == HttpServer
    assert spec.start == {HttpServer, :start_link, [[port: 0]]}

    assert :ignore = HttpServer.start_link(port: nil)
    assert HttpServer.bound_port() == nil

    snapshot = static_snapshot()
    orchestrator_name = Module.concat(__MODULE__, :BoundPortOrchestrator)

    refresh = %{
      queued: true,
      coalesced: false,
      requested_at: DateTime.utc_now(),
      operations: ["poll"]
    }

    server_opts = [
      host: "127.0.0.1",
      port: 0,
      orchestrator: orchestrator_name,
      snapshot_timeout_ms: 50
    ]

    start_supervised!({StaticOrchestrator, name: orchestrator_name, snapshot: snapshot, refresh: refresh})

    start_supervised!({HttpServer, server_opts})

    port = wait_for_bound_port()
    assert port == HttpServer.bound_port()

    response = Req.get!("http://127.0.0.1:#{port}/api/v1/state")
    assert response.status == 200
    assert response.body["counts"] == %{"running" => 1, "retrying" => 1}

    dashboard_css = Req.get!("http://127.0.0.1:#{port}/dashboard.css")
    assert dashboard_css.status == 200
    assert dashboard_css.body =~ ":root {"

    phoenix_js = Req.get!("http://127.0.0.1:#{port}/vendor/phoenix/phoenix.js")
    assert phoenix_js.status == 200
    assert phoenix_js.body =~ "var Phoenix = (() => {"

    refresh_response =
      Req.post!("http://127.0.0.1:#{port}/api/v1/refresh",
        headers: [{"content-type", "application/x-www-form-urlencoded"}],
        body: ""
      )

    assert refresh_response.status == 202
    assert refresh_response.body["queued"] == true

    method_not_allowed_response =
      Req.post!("http://127.0.0.1:#{port}/api/v1/state",
        headers: [{"content-type", "application/x-www-form-urlencoded"}],
        body: ""
      )

    assert method_not_allowed_response.status == 405
    assert method_not_allowed_response.body["error"]["code"] == "method_not_allowed"

    assert {:error, _reason} = HttpServer.start_link(host: "bad host", port: 0)
  end

  defp start_test_endpoint(overrides) do
    endpoint_config =
      :symphony_elixir
      |> Application.get_env(SymphonyElixirWeb.Endpoint, [])
      |> Keyword.merge(server: false, secret_key_base: String.duplicate("s", 64))
      |> Keyword.merge(overrides)

    Application.put_env(:symphony_elixir, SymphonyElixirWeb.Endpoint, endpoint_config)
    start_supervised!({SymphonyElixirWeb.Endpoint, []})
  end

  defp static_snapshot do
    running_event_at = ~U[2026-01-02 03:04:05Z]
    completed_event_at = ~U[2026-01-02 03:05:05Z]

    %{
      running: [
        %{
          issue_id: "issue-http",
          identifier: "MT-HTTP",
          state: "In Progress",
          session_id: "thread-http",
          turn_count: 7,
          codex_app_server_pid: nil,
          last_codex_message: "rendered",
          last_codex_timestamp: nil,
          last_codex_event: :notification,
          codex_event_log: [
            %{
              at: running_event_at,
              event: :notification,
              message: "rendered",
              session_id: "thread-http",
              turn_count: 7
            }
          ],
          codex_input_tokens: 4,
          codex_output_tokens: 8,
          codex_total_tokens: 12,
          started_at: DateTime.utc_now()
        }
      ],
      retrying: [
        %{
          issue_id: "issue-retry",
          identifier: "MT-RETRY",
          attempt: 2,
          due_in_ms: 2_000,
          error: "boom"
        }
      ],
      completed_codex_sessions: [
        %{
          issue_id: "issue-done",
          identifier: "MT-DONE",
          state: "Done",
          worker_host: nil,
          workspace_path: nil,
          session_id: "thread-done",
          turn_count: 3,
          started_at: DateTime.add(completed_event_at, -60, :second),
          completed_at: completed_event_at,
          last_codex_message: %{
            event: :turn_completed,
            message: %{"method" => "turn/completed", "params" => %{"turn" => %{"status" => "completed"}}},
            timestamp: completed_event_at
          },
          last_codex_timestamp: completed_event_at,
          last_codex_event: :turn_completed,
          codex_event_log: [
            %{
              at: completed_event_at,
              event: :turn_completed,
              message: "turn completed (completed)",
              session_id: "thread-done",
              turn_count: 3
            }
          ],
          codex_input_tokens: 5,
          codex_output_tokens: 6,
          codex_total_tokens: 11
        }
      ],
      codex_totals: %{input_tokens: 4, output_tokens: 8, total_tokens: 12, seconds_running: 42.5},
      rate_limits: %{"primary" => %{"remaining" => 11}}
    }
  end

  defp wait_for_bound_port do
    assert_eventually(fn ->
      is_integer(HttpServer.bound_port())
    end)

    HttpServer.bound_port()
  end

  defp assert_eventually(fun, attempts \\ 20)

  defp assert_eventually(fun, attempts) when attempts > 0 do
    if fun.() do
      true
    else
      Process.sleep(25)
      assert_eventually(fun, attempts - 1)
    end
  end

  defp assert_eventually(_fun, 0), do: flunk("condition not met in time")

  defp ensure_workflow_store_running do
    if Process.whereis(WorkflowStore) do
      :ok
    else
      case Supervisor.restart_child(SymphonyElixir.Supervisor, WorkflowStore) do
        {:ok, _pid} -> :ok
        {:error, {:already_started, _pid}} -> :ok
      end
    end
  end
end
