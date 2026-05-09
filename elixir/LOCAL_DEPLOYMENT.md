# Local Deployment

This directory is now set up to run the OpenAI Symphony Elixir reference implementation on this
machine.

## What is installed

- `mise` is used for the runtime toolchain.
- Erlang `28.5` and Elixir `1.19.5-otp-28` are installed through `mise`.
- `bin/symphony` has been built locally.
- Codex is used from the local machine at `/usr/local/bin/codex`.
- Codex auth/config are read from the local `~/.codex` directory.
- Helper scripts live under [local](./local).

## Quick start

From [elixir](./):

```bash
./local/start-local.sh
./local/status-local.sh
./local/stop-local.sh
```

Default dashboard URL:

```text
http://aimanager.dev.ai.smm.cn
```

## Default local mode

The default workflow is [WORKFLOW.local.md](./WORKFLOW.local.md).

It uses the `memory` tracker so Symphony can boot locally without a Linear token. This is useful
for validating that the service, dashboard, and `codex app-server` integration path are wired up.
It will stay idle until you provide issues through the in-memory adapter or switch to a real
tracker.

Runtime paths:

- Logs: `elixir/log/`
- Workspaces: `elixir/tmp/symphony-workspaces/`

## Local Codex

The local launcher detects `codex` from `PATH` and exports it as `CODEX_BIN` before starting
Symphony. On this machine it resolves to:

```text
/usr/local/bin/codex
```

The current local Codex config is used as-is, including model/provider defaults in
`~/.codex/config.toml`. No separate OpenAI API key is required when `~/.codex/auth.json` is present.

The local launcher also loads [`.env.local`](./.env.local) when present. That file is ignored by
git and is used for local-only secrets such as `PLANE_API_KEY`.

## Switch to Linear

1. Copy [WORKFLOW.linear.local.example.md](./WORKFLOW.linear.local.example.md) to a real workflow
   file, for example `WORKFLOW.linear.local.md`.
2. Replace `replace-with-your-linear-project-slug` with your Linear project slug.
3. Export your Linear token:

```bash
export LINEAR_API_KEY=your_token_here
```

4. Start Symphony against that workflow:

```bash
SYMPHONY_WORKFLOW="$(pwd)/WORKFLOW.linear.local.md" ./local/start-local.sh
```

## Notes

- `codex` must be installed and logged in on this machine.
- The helper scripts default `SYMPHONY_SOURCE_REPO` to this local repo path. Work items can override it
  with a `source_repo: <name-or-path>` directive when the workflow enables project mappings.
- For the ready Plane workflow, the configured project names are:
  `ai_manager` -> `/home/ubuntu/ai_projects/ai_manager`,
  `plane_selfhost` -> `/home/ubuntu/ai_projects/plane-selfhost`.
- Add more frequent projects under `workspace.source_repos` in `WORKFLOW.plane.local.md`, then use
  `source_repo: your_project_name` in the Plane work item description.
- If your Linear team does not use `Human Review`, `Merging`, or `Rework`, adjust the workflow
  state list before starting.

## Switch to Plane

Plane Community Edition is installed under:

```text
/home/ubuntu/ai_projects/plane-selfhost
```

The local Plane URL is:

```text
http://plane.dev.ai.smm.cn
```

To use Plane as Symphony's tracker:

1. Use the ready local workflow [WORKFLOW.plane.local.md](./WORKFLOW.plane.local.md), or copy
   [WORKFLOW.plane.local.example.md](./WORKFLOW.plane.local.example.md) if you want another
   workspace/project.
2. Keep the Plane API key in `.env.local`, or export it manually:

```bash
export PLANE_API_KEY=your_plane_api_key_here
```

The current local Plane resources are:

- Workspace slug: `symphony-local`
- Project identifier: `SYM`
- Project id: `274f02d8-4357-484f-bfa2-307e21faf03d`
- Smoke work item: `PLANE-1`

Start Symphony against the Plane workflow:

```bash
SYMPHONY_WORKFLOW="$(pwd)/WORKFLOW.plane.local.md" ./local/start-local.sh
```

Plane service commands:

```bash
cd /home/ubuntu/ai_projects/plane-selfhost
./setup.sh start
./setup.sh stop
```
