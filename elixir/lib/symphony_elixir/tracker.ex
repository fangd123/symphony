defmodule SymphonyElixir.Tracker do
  @moduledoc """
  Adapter boundary for issue tracker reads and writes.
  """

  alias SymphonyElixir.Config

  @callback fetch_candidate_issues() :: {:ok, [term()]} | {:error, term()}
  @callback fetch_issues_by_states([String.t()]) :: {:ok, [term()]} | {:error, term()}
  @callback fetch_issue_states_by_ids([String.t()]) :: {:ok, [term()]} | {:error, term()}
  @callback create_comment(String.t(), String.t()) :: :ok | {:error, term()}
  @callback list_comments(String.t()) :: {:ok, [map()]} | {:error, term()}
  @callback update_comment(String.t(), String.t(), String.t()) :: :ok | {:error, term()}
  @callback list_links(String.t()) :: {:ok, [map()]} | {:error, term()}
  @callback create_link(String.t(), String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  @callback update_issue_state(String.t(), String.t()) :: :ok | {:error, term()}

  @spec fetch_candidate_issues() :: {:ok, [term()]} | {:error, term()}
  def fetch_candidate_issues do
    adapter().fetch_candidate_issues()
  end

  @spec fetch_issues_by_states([String.t()]) :: {:ok, [term()]} | {:error, term()}
  def fetch_issues_by_states(states) do
    adapter().fetch_issues_by_states(states)
  end

  @spec fetch_issue_states_by_ids([String.t()]) :: {:ok, [term()]} | {:error, term()}
  def fetch_issue_states_by_ids(issue_ids) do
    adapter().fetch_issue_states_by_ids(issue_ids)
  end

  @spec create_comment(String.t(), String.t()) :: :ok | {:error, term()}
  def create_comment(issue_id, body) do
    adapter().create_comment(issue_id, body)
  end

  @spec list_comments(String.t()) :: {:ok, [map()]} | {:error, term()}
  def list_comments(issue_id) do
    adapter().list_comments(issue_id)
  end

  @spec update_comment(String.t(), String.t(), String.t()) :: :ok | {:error, term()}
  def update_comment(issue_id, comment_id, body) do
    adapter().update_comment(issue_id, comment_id, body)
  end

  @spec list_links(String.t()) :: {:ok, [map()]} | {:error, term()}
  def list_links(issue_id) do
    adapter().list_links(issue_id)
  end

  @spec create_link(String.t(), String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def create_link(issue_id, title, url) do
    adapter().create_link(issue_id, title, url)
  end

  @spec update_issue_state(String.t(), String.t()) :: :ok | {:error, term()}
  def update_issue_state(issue_id, state_name) do
    adapter().update_issue_state(issue_id, state_name)
  end

  @spec adapter() :: module()
  def adapter do
    case Config.settings!().tracker.kind do
      "memory" -> SymphonyElixir.Tracker.Memory
      "plane" -> SymphonyElixir.Plane.Adapter
      _ -> SymphonyElixir.Linear.Adapter
    end
  end
end
