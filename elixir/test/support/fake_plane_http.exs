defmodule SymphonyElixir.Mirror.FakePlaneHttp do
  @moduledoc false

  @behaviour SymphonyElixir.Mirror.PlaneHttp

  use Agent

  def start_link(opts \\ []) do
    initial = %{
      calls: [],
      responders: Keyword.get(opts, :responders, default_responders())
    }

    Agent.start_link(fn -> initial end, name: __MODULE__)
  end

  def calls do
    Agent.get(__MODULE__, & &1.calls) |> Enum.reverse()
  end

  def set_responders(responders) when is_map(responders) do
    Agent.update(__MODULE__, fn state ->
      %{state | responders: Map.merge(default_responders(), responders)}
    end)
  end

  def reset do
    Agent.update(__MODULE__, fn state ->
      %{state | calls: [], responders: default_responders()}
    end)
  end

  @impl true
  def request(method, url, _headers, body) do
    Agent.get_and_update(__MODULE__, fn state ->
      key = path_key(url)
      call = {method, key, body}
      new_state = %{state | calls: [call | state.calls]}

      responder = Map.get(state.responders, {method, key}) || Map.get(state.responders, key) || default_responder(method, key)
      response = responder.(body)
      {response, new_state}
    end)
  end

  defp path_key(url) do
    case URI.parse(url) do
      %URI{path: path} when is_binary(path) -> path
      _ -> url
    end
  end

  defp default_responders do
    %{
      :list_states => fn _ ->
        {:ok, %{status: 200, body: [%{"id" => "state-progress", "name" => "In Progress"},
                                     %{"id" => "state-done", "name" => "Done"}]}}
      end
    }
  end

  defp default_responder(:get, path) do
    if String.ends_with?(path, "/states/") do
      fn _ ->
        {:ok,
         %{
           status: 200,
           body: [
             %{"id" => "state-progress", "name" => "In Progress"},
             %{"id" => "state-done", "name" => "Done"}
           ]
         }}
      end
    else
      fn _ -> {:ok, %{status: 404, body: %{"error" => "not found"}}} end
    end
  end

  defp default_responder(:post, path) do
    cond do
      String.contains?(path, "/comments/") ->
        fn _ -> {:ok, %{status: 201, body: %{"id" => "comment-id-#{:erlang.unique_integer([:positive])}"}}} end

      String.ends_with?(path, "/work-items/") ->
        fn _ -> {:ok, %{status: 201, body: %{"id" => "issue-id-#{:erlang.unique_integer([:positive])}"}}} end

      true ->
        fn _ -> {:ok, %{status: 201, body: %{"id" => "generic-id"}}} end
    end
  end

  defp default_responder(:patch, _path), do: fn _ -> {:ok, %{status: 204, body: ""}} end
  defp default_responder(_method, _path), do: fn _ -> {:ok, %{status: 204, body: ""}} end
end
