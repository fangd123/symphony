---
tracker:
  kind: memory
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
  max_concurrent_agents: 2
  max_turns: 10
codex:
  command: "${CODEX_BIN:-codex} --config shell_environment_policy.inherit=all app-server"
  approval_policy: never
  thread_sandbox: workspace-write
  turn_sandbox_policy:
    type: workspaceWrite
---

You are working on a local Symphony issue `{{ issue.identifier }}`.

Title: {{ issue.title }}
State: {{ issue.state }}

{% if issue.description %}
Description:
{{ issue.description }}
{% else %}
No description was provided.
{% endif %}

Repository selection:
- Default repository comes from `workspace.source_repo`.
- Named project selection is available through `workspace.source_repos` and a `source_repo: project_name` line in the issue description.

Work only in the provided workspace copy. Complete the task end-to-end when possible.
