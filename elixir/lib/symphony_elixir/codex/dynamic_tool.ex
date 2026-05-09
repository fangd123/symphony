defmodule SymphonyElixir.Codex.DynamicTool do
  @moduledoc """
  Executes client-side tool calls requested by Codex app-server turns.
  """

  alias SymphonyElixir.{Linear.Client, Plane}

  @linear_graphql_tool "linear_graphql"
  @plane_api_tool "plane_api"
  @linear_graphql_description """
  Execute a raw GraphQL query or mutation against Linear using Symphony's configured auth.
  """
  @plane_api_description """
  Execute Plane tracker actions using Symphony's configured Plane auth.

  Prefer high-level actions when possible: list_comments, create_comment, update_comment, update_issue_state,
  list_links, and create_link. For newer Plane APIs, use request with method/path/query/body.
  """
  @linear_graphql_input_schema %{
    "type" => "object",
    "additionalProperties" => false,
    "required" => ["query"],
    "properties" => %{
      "query" => %{
        "type" => "string",
        "description" => "GraphQL query or mutation document to execute against Linear."
      },
      "variables" => %{
        "type" => ["object", "null"],
        "description" => "Optional GraphQL variables object.",
        "additionalProperties" => true
      }
    }
  }
  @plane_api_input_schema %{
    "type" => "object",
    "additionalProperties" => false,
    "required" => ["action"],
    "properties" => %{
      "action" => %{
        "type" => "string",
        "description" => "One of: request, list_comments, create_comment, update_comment, update_issue_state, list_links, create_link."
      },
      "issue_id" => %{"type" => "string", "description" => "Plane work item UUID."},
      "comment_id" => %{"type" => "string", "description" => "Plane comment UUID for update_comment."},
      "body" => %{"type" => ["object", "array", "string", "null"], "description" => "Request JSON body or comment body."},
      "state_name" => %{"type" => "string", "description" => "Target Plane state name for update_issue_state."},
      "title" => %{"type" => "string", "description" => "Link title for create_link."},
      "url" => %{"type" => "string", "description" => "External URL for create_link."},
      "method" => %{"type" => "string", "description" => "HTTP method for request action."},
      "path" => %{"type" => "string", "description" => "Relative Plane API path starting with /api/."},
      "query" => %{
        "type" => ["object", "array", "null"],
        "description" => "Optional query params for request action."
      }
    }
  }

  @spec execute(String.t() | nil, term(), keyword()) :: map()
  def execute(tool, arguments, opts \\ []) do
    case tool do
      @linear_graphql_tool ->
        execute_linear_graphql(arguments, opts)

      @plane_api_tool ->
        execute_plane_api(arguments, opts)

      other ->
        failure_response(%{
          "error" => %{
            "message" => "Unsupported dynamic tool: #{inspect(other)}.",
            "supportedTools" => supported_tool_names()
          }
        })
    end
  end

  @spec tool_specs() :: [map()]
  def tool_specs do
    [
      %{
        "name" => @linear_graphql_tool,
        "description" => @linear_graphql_description,
        "inputSchema" => @linear_graphql_input_schema
      },
      %{
        "name" => @plane_api_tool,
        "description" => @plane_api_description,
        "inputSchema" => @plane_api_input_schema
      }
    ]
  end

  defp execute_linear_graphql(arguments, opts) do
    linear_client = Keyword.get(opts, :linear_client, &Client.graphql/3)

    with {:ok, query, variables} <- normalize_linear_graphql_arguments(arguments),
         {:ok, response} <- linear_client.(query, variables, []) do
      graphql_response(response)
    else
      {:error, reason} ->
        failure_response(tool_error_payload(reason))
    end
  end

  defp execute_plane_api(arguments, opts) do
    plane_client = Keyword.get(opts, :plane_client, Plane.Client)

    with {:ok, action, args} <- normalize_plane_api_arguments(arguments),
         {:ok, response} <- execute_plane_action(plane_client, action, args) do
      dynamic_tool_response(true, encode_payload(response))
    else
      {:error, reason} ->
        failure_response(tool_error_payload(reason))
    end
  end

  defp execute_plane_action(plane_client, "request", args) do
    with {:ok, method} <- required_string(args, "method", :missing_plane_api_method),
         {:ok, path} <- required_string(args, "path", :missing_plane_api_path) do
      plane_client.request(method, path,
        query: Map.get(args, "query"),
        body: Map.get(args, "body")
      )
    end
  end

  defp execute_plane_action(plane_client, "list_comments", args) do
    with {:ok, issue_id} <- required_string(args, "issue_id", :missing_plane_issue_id) do
      plane_client.list_comments(issue_id)
    end
  end

  defp execute_plane_action(plane_client, "create_comment", args) do
    with {:ok, issue_id} <- required_string(args, "issue_id", :missing_plane_issue_id),
         {:ok, body} <- required_string(args, "body", :missing_plane_comment_body),
         :ok <- plane_client.create_comment(issue_id, body) do
      {:ok, %{"success" => true}}
    end
  end

  defp execute_plane_action(plane_client, "update_comment", args) do
    with {:ok, issue_id} <- required_string(args, "issue_id", :missing_plane_issue_id),
         {:ok, comment_id} <- required_string(args, "comment_id", :missing_plane_comment_id),
         {:ok, body} <- required_string(args, "body", :missing_plane_comment_body),
         :ok <- plane_client.update_comment(issue_id, comment_id, body) do
      {:ok, %{"success" => true}}
    end
  end

  defp execute_plane_action(plane_client, "update_issue_state", args) do
    with {:ok, issue_id} <- required_string(args, "issue_id", :missing_plane_issue_id),
         {:ok, state_name} <- required_string(args, "state_name", :missing_plane_state_name),
         :ok <- plane_client.update_issue_state(issue_id, state_name) do
      {:ok, %{"success" => true}}
    end
  end

  defp execute_plane_action(plane_client, "list_links", args) do
    with {:ok, issue_id} <- required_string(args, "issue_id", :missing_plane_issue_id) do
      plane_client.list_links(issue_id)
    end
  end

  defp execute_plane_action(plane_client, "create_link", args) do
    with {:ok, issue_id} <- required_string(args, "issue_id", :missing_plane_issue_id),
         {:ok, title} <- required_string(args, "title", :missing_plane_link_title),
         {:ok, url} <- required_string(args, "url", :missing_plane_link_url) do
      plane_client.create_link(issue_id, title, url)
    end
  end

  defp execute_plane_action(_plane_client, action, _args), do: {:error, {:unsupported_plane_api_action, action}}

  defp normalize_linear_graphql_arguments(arguments) when is_binary(arguments) do
    case String.trim(arguments) do
      "" -> {:error, :missing_query}
      query -> {:ok, query, %{}}
    end
  end

  defp normalize_linear_graphql_arguments(arguments) when is_map(arguments) do
    case normalize_query(arguments) do
      {:ok, query} ->
        case normalize_variables(arguments) do
          {:ok, variables} ->
            {:ok, query, variables}

          {:error, reason} ->
            {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp normalize_linear_graphql_arguments(_arguments), do: {:error, :invalid_arguments}

  defp normalize_plane_api_arguments(arguments) when is_map(arguments) do
    case normalize_action(arguments) do
      {:ok, action} -> {:ok, action, stringify_keys(arguments)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp normalize_plane_api_arguments(_arguments), do: {:error, :invalid_plane_api_arguments}

  defp normalize_action(arguments) do
    case Map.get(arguments, "action") || Map.get(arguments, :action) do
      action when is_binary(action) ->
        case String.trim(action) do
          "" -> {:error, :missing_plane_api_action}
          trimmed -> {:ok, trimmed}
        end

      _ ->
        {:error, :missing_plane_api_action}
    end
  end

  defp stringify_keys(value) when is_map(value) do
    Map.new(value, fn {key, nested} -> {to_string(key), stringify_keys(nested)} end)
  end

  defp stringify_keys(value) when is_list(value), do: Enum.map(value, &stringify_keys/1)
  defp stringify_keys(value), do: value

  defp required_string(args, key, error) do
    case Map.get(args, key) do
      value when is_binary(value) ->
        case String.trim(value) do
          "" -> {:error, error}
          trimmed -> {:ok, trimmed}
        end

      _ ->
        {:error, error}
    end
  end

  defp normalize_query(arguments) do
    case Map.get(arguments, "query") || Map.get(arguments, :query) do
      query when is_binary(query) ->
        case String.trim(query) do
          "" -> {:error, :missing_query}
          trimmed -> {:ok, trimmed}
        end

      _ ->
        {:error, :missing_query}
    end
  end

  defp normalize_variables(arguments) do
    case Map.get(arguments, "variables") || Map.get(arguments, :variables) || %{} do
      variables when is_map(variables) -> {:ok, variables}
      _ -> {:error, :invalid_variables}
    end
  end

  defp graphql_response(response) do
    success =
      case response do
        %{"errors" => errors} when is_list(errors) and errors != [] -> false
        %{errors: errors} when is_list(errors) and errors != [] -> false
        _ -> true
      end

    dynamic_tool_response(success, encode_payload(response))
  end

  defp failure_response(payload) do
    dynamic_tool_response(false, encode_payload(payload))
  end

  defp dynamic_tool_response(success, output) when is_boolean(success) and is_binary(output) do
    %{
      "success" => success,
      "output" => output,
      "contentItems" => [
        %{
          "type" => "inputText",
          "text" => output
        }
      ]
    }
  end

  defp encode_payload(payload) when is_map(payload) or is_list(payload) do
    Jason.encode!(payload, pretty: true)
  end

  defp encode_payload(payload), do: inspect(payload)

  defp tool_error_payload(:missing_query) do
    %{
      "error" => %{
        "message" => "`linear_graphql` requires a non-empty `query` string."
      }
    }
  end

  defp tool_error_payload(:invalid_arguments) do
    %{
      "error" => %{
        "message" => "`linear_graphql` expects either a GraphQL query string or an object with `query` and optional `variables`."
      }
    }
  end

  defp tool_error_payload(:invalid_variables) do
    %{
      "error" => %{
        "message" => "`linear_graphql.variables` must be a JSON object when provided."
      }
    }
  end

  defp tool_error_payload(:invalid_plane_api_arguments) do
    %{
      "error" => %{
        "message" => "`plane_api` expects an object with an `action` field."
      }
    }
  end

  defp tool_error_payload(:missing_plane_api_action) do
    %{
      "error" => %{
        "message" => "`plane_api` requires a non-empty `action` string."
      }
    }
  end

  defp tool_error_payload({:unsupported_plane_api_action, action}) do
    %{
      "error" => %{
        "message" => "Unsupported `plane_api` action: #{inspect(action)}."
      }
    }
  end

  defp tool_error_payload(:missing_plane_api_method), do: missing_plane_argument_payload("method")
  defp tool_error_payload(:missing_plane_api_path), do: missing_plane_argument_payload("path")
  defp tool_error_payload(:missing_plane_issue_id), do: missing_plane_argument_payload("issue_id")
  defp tool_error_payload(:missing_plane_comment_id), do: missing_plane_argument_payload("comment_id")
  defp tool_error_payload(:missing_plane_comment_body), do: missing_plane_argument_payload("body")
  defp tool_error_payload(:missing_plane_state_name), do: missing_plane_argument_payload("state_name")
  defp tool_error_payload(:missing_plane_link_title), do: missing_plane_argument_payload("title")
  defp tool_error_payload(:missing_plane_link_url), do: missing_plane_argument_payload("url")

  defp tool_error_payload(:invalid_plane_api_method) do
    %{"error" => %{"message" => "`plane_api.request.method` must be one of GET, POST, PATCH, PUT, DELETE."}}
  end

  defp tool_error_payload(:invalid_plane_api_path) do
    %{"error" => %{"message" => "`plane_api.request.path` must be a relative Plane API path starting with `/api/`."}}
  end

  defp tool_error_payload(:invalid_plane_api_query) do
    %{"error" => %{"message" => "`plane_api.request.query` must be an object, array of pairs, or null."}}
  end

  defp tool_error_payload(:invalid_plane_api_body) do
    %{"error" => %{"message" => "`plane_api.request.body` must be a JSON object, array, or null."}}
  end

  defp tool_error_payload(:missing_plane_api_token) do
    %{
      "error" => %{
        "message" => "Symphony is missing Plane auth. Set `tracker.api_key` in `WORKFLOW.md` or export `PLANE_API_KEY`."
      }
    }
  end

  defp tool_error_payload({:plane_api_status, status}) do
    %{
      "error" => %{
        "message" => "Plane API request failed with HTTP #{status}.",
        "status" => status
      }
    }
  end

  defp tool_error_payload({:plane_api_request, reason}) do
    %{
      "error" => %{
        "message" => "Plane API request failed before receiving a successful response.",
        "reason" => inspect(reason)
      }
    }
  end

  defp tool_error_payload(:missing_linear_api_token) do
    %{
      "error" => %{
        "message" => "Symphony is missing Linear auth. Set `linear.api_key` in `WORKFLOW.md` or export `LINEAR_API_KEY`."
      }
    }
  end

  defp tool_error_payload({:linear_api_status, status}) do
    %{
      "error" => %{
        "message" => "Linear GraphQL request failed with HTTP #{status}.",
        "status" => status
      }
    }
  end

  defp tool_error_payload({:linear_api_request, reason}) do
    %{
      "error" => %{
        "message" => "Linear GraphQL request failed before receiving a successful response.",
        "reason" => inspect(reason)
      }
    }
  end

  defp tool_error_payload(reason) do
    %{
      "error" => %{
        "message" => "Linear GraphQL tool execution failed.",
        "reason" => inspect(reason)
      }
    }
  end

  defp missing_plane_argument_payload(argument) do
    %{"error" => %{"message" => "`plane_api` requires `#{argument}` for this action."}}
  end

  defp supported_tool_names do
    Enum.map(tool_specs(), & &1["name"])
  end
end
