---
tracker:
  kind: linear
  api_key: $LINEAR_API_KEY
  project_slug: "replace-with-your-linear-project-slug"
  active_states:
    - Todo
    - In Progress
    - Human Review
    - Merging
    - Rework
  terminal_states:
    - Closed
    - Cancelled
    - Canceled
    - Duplicate
    - Done
polling:
  interval_ms: 5000
workspace:
  root: $SYMPHONY_WORKSPACE_ROOT
  source_repo: $SYMPHONY_SOURCE_REPO
  source_repos: {}
  allow_issue_source_repo_path: false
hooks:
  timeout_ms: 120000
  after_create: |
    if [ -n "${SYMPHONY_SOURCE_REPO_RESOLVED:-}" ]; then
      git clone "$SYMPHONY_SOURCE_REPO_RESOLVED" .
    fi
agent:
  max_concurrent_agents: 5
  max_turns: 20
codex:
  command: "${CODEX_BIN:-codex} --config shell_environment_policy.inherit=all app-server"
  approval_policy: never
  thread_sandbox: workspace-write
  turn_sandbox_policy:
    type: workspaceWrite
---

You are working on a Linear issue `{{ issue.identifier }}`.

Title: {{ issue.title }}
State: {{ issue.state }}
Labels: {{ issue.labels }}
URL: {{ issue.url }}

{% if issue.description %}
Description:
{{ issue.description }}
{% else %}
No description was provided.
{% endif %}

Repository selection:
- Default repository comes from `workspace.source_repo`.
- To let issues select named projects, add entries under `workspace.source_repos`, then write `source_repo: project_name` in the issue description.
- Keep `allow_issue_source_repo_path: false` unless you trust issue authors to choose arbitrary local git repo paths.

Work only in the provided workspace copy. Complete the task end-to-end when possible.
