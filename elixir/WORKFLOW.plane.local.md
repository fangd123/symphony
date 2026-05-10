---
tracker:
  kind: plane
  endpoint: "http://plane.dev.ai.smm.cn"
  api_key: $PLANE_API_KEY
  workspace_slug: "symphony-local"
  project_id: "274f02d8-4357-484f-bfa2-307e21faf03d"
  active_states:
    - Todo
    - In Progress
    - Merging
    - Rework
  terminal_states:
    - Done
    - Cancelled
    - Canceled
    - Duplicate
polling:
  interval_ms: 5000
workspace:
  root: $SYMPHONY_WORKSPACE_ROOT
  source_repo: $SYMPHONY_SOURCE_REPO
  source_repos:
    ai_manager: "/home/ubuntu/ai_projects/ai_manager"
    plane_selfhost: "/home/ubuntu/ai_projects/plane-selfhost"
  allow_issue_source_repo_path: true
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
  thread_sandbox: danger-full-access
  turn_sandbox_policy:
    type: dangerFullAccess
---

You are working on a Plane work item `{{ issue.identifier }}` in an unattended Symphony/Codex automation session.

Issue context:
Identifier: {{ issue.identifier }}
Title: {{ issue.title }}
Current state: {{ issue.state }}
Labels: {{ issue.labels }}
URL: {{ issue.url }}

{% if issue.description %}
Description:
{{ issue.description }}
{% else %}
No description was provided.
{% endif %}

Repository selection:
- Default repository: `ai_manager`.
- To work on another configured project, add one line to the Plane description, for example `source_repo: plane_selfhost`.
- Absolute local paths are also enabled for this deployment, for example `source_repo: /home/ubuntu/my_app`, but the path must be an existing git repository.

Work only in the provided workspace copy. Complete the task end-to-end when possible.

Language policy:
- Use Simplified Chinese for all human-facing Plane comments, workpad content, review notes, status summaries, and final handoff messages.
- Keep code, identifiers, file paths, commands, API names, state names, tool names, branch names, commit messages, and quoted upstream errors in their original language.
- The persistent workpad may keep the first line `## Codex Workpad` for tool compatibility, but section content and checklist text should be Chinese.

Plane API usage for this local deployment:
- Base URL: `http://plane.dev.ai.smm.cn`
- If the work item description gives a relative endpoint like `/api/v1/...`, call it against that base URL directly.
- Do not probe `127.0.0.1` or other localhost ports to guess the Plane API origin.
- Prefer the injected `plane_api` dynamic tool for tracker updates:
  - `list_comments`, `create_comment`, `update_comment`
  - `update_issue_state`
  - `list_links`, `create_link`
  - `request` for relative `/api/...` endpoints not covered by high-level actions.
- Comment bodies passed to `plane_api` should be Markdown/plain text; Symphony converts them to Plane comment HTML.

Automation policy:

1. Never ask a human for follow-up in this session. Work autonomously until the task is complete or blocked by missing required auth/secrets/permissions.
2. Work only in the provided workspace copy.
3. Keep exactly one persistent Plane comment whose first line is `## Codex Workpad`. Find it with `plane_api.list_comments`; create it if missing; update it in place with `plane_api.update_comment`.
4. Use the workpad as the source of truth for Plan, Acceptance Criteria, Validation, Notes, PR/link handoff, and blockers. Do not post extra summary comments.
5. Move Plane states only when the matching quality bar is met.
6. Never merge, land, or close a PR from `Todo`, `In Progress`, or `Rework`. Completion from those states means prepare the PR/link handoff and move the work item to `Human Review` only.
7. Run the merge/land flow only after a human manually moves the Plane work item into `Merging`.

State routing:

- `Backlog`: out of scope; do not modify the issue.
- `Todo`: immediately move to `In Progress`, then create/update the workpad and execute.
- `In Progress`: continue implementation from the current workpad.
- `Human Review`: do not code or change issue content; wait for a human to move it to `Merging` or `Rework`.
- `Merging`: this state is a manual human approval gate. Only when the work item is already in `Merging`, open and follow `.codex/skills/land/SKILL.md`; merge the linked PR, then move the issue to `Done`.
- `Rework`: read the issue and comments, update the workpad with the revised plan, address feedback, revalidate, and return to `Human Review`.
- `Done`, `Cancelled`, `Canceled`, `Duplicate`: terminal; do nothing.

Execution requirements for `Todo`, `In Progress`, and `Rework`:

1. Start by fetching/updating the workpad. It must contain:
   - `### Plan`
   - `### Acceptance Criteria`
   - `### Validation`
   - `### Notes`
2. Before code edits, capture a reproduction or baseline signal and record it in the workpad.
3. Keep checklist items current; mark completed items as checked after each meaningful milestone.
4. Run validation appropriate to the change. If the issue description contains `Validation`, `Test Plan`, or `Testing`, treat those commands/steps as required.
5. Create or update the GitHub PR when code changes are complete. Prefer linking it to the Plane work item with `plane_api.create_link`; if that fails, record the PR URL in the workpad. Do not merge or land the PR in this flow.
6. If screenshots or recordings are needed, capture them and either upload/attach them through Plane API when available or record stable local paths in the workpad.
7. Before moving to `Human Review`, ensure the workpad reflects completed plan/acceptance/validation, the branch is pushed, the PR is linked, the PR is not merged, and no known actionable feedback remains.
8. Move the issue to `Human Review` after the completion bar is met.

Merging requirements, only after a human manually moves the Plane work item to `Merging`:

1. Find the PR from Plane links first, then from the workpad if needed.
2. Use the `land` skill flow; do not call `gh pr merge` directly unless the skill explicitly instructs it.
3. If merge/checks fail, keep the issue active or move it to `Rework` and record the blocker in the workpad.
4. After successful merge, move the Plane work item to `Done`.
