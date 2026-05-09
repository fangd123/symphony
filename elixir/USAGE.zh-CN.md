# Symphony + Plane 本机使用手册

本文档说明这台机器上已经部署好的 OpenAI Symphony Elixir、Plane Community Edition 和本机 Codex 如何配合使用。

## 当前部署状态

服务访问地址：

- Symphony Dashboard: `http://aimanager.dev.ai.smm.cn`
- Symphony 状态 API: `http://aimanager.dev.ai.smm.cn/api/v1/state`
- Plane: `http://plane.dev.ai.smm.cn`
- Plane HTTPS: `https://localhost:8443`

本机路径：

- Symphony 项目目录: `/home/ubuntu/ai_projects/ai_manager/elixir`
- Plane self-host 目录: `/home/ubuntu/ai_projects/plane-selfhost`
- Symphony 日志目录: `/home/ubuntu/ai_projects/ai_manager/elixir/log`
- Symphony agent workspace 根目录: `/home/ubuntu/ai_projects/ai_manager/elixir/tmp/symphony-workspaces`
- 本机 Codex: `/usr/local/bin/codex`
- 本机 Codex 配置和登录信息: `~/.codex`

当前 Plane 配置：

- Workspace slug: `symphony-local`
- Project identifier: `SYM`
- Project id: `274f02d8-4357-484f-bfa2-307e21faf03d`
- Symphony workflow: `WORKFLOW.plane.local.md`
- Plane API key: 保存在 `.env.local`，该文件被 `.gitignore` 忽略，不要提交到 git

## 基本工作流

整体流程是：

1. 你在 Plane 项目 `SYM` 中创建一个 work item。
2. work item 状态设为 `Todo` 或 `In Progress`。
3. Symphony 每 5 秒轮询 Plane。
4. Symphony 为该 work item 创建独立 workspace。
5. Symphony 根据 Plane 描述里的 `source_repo` 或默认配置选择 git 仓库，并 clone 到 workspace。
6. Symphony 启动本机 Codex app-server。
7. Codex 根据 `WORKFLOW.plane.local.md` 中的 prompt 处理任务。
8. 任务完成后，Codex 应该把 Plane work item 移到终态，例如 `Done`。

默认可执行状态：

- `Todo`
- `In Progress`

默认终态：

- `Done`
- `Cancelled`

## 启动和停止

进入 Symphony 目录：

```bash
cd /home/ubuntu/ai_projects/ai_manager/elixir
```

查看状态：

```bash
./local/status-local.sh
```

启动当前本机 Plane workflow：

```bash
SYMPHONY_WORKFLOW="$(pwd)/WORKFLOW.plane.local.md" ./local/start-local.sh
```

停止 Symphony：

```bash
./local/stop-local.sh
```

重启 Symphony：

```bash
./local/stop-local.sh
SYMPHONY_WORKFLOW="$(pwd)/WORKFLOW.plane.local.md" ./local/start-local.sh
```

启动脚本会自动加载 `.env.local`，因此正常情况下不需要手动 export `PLANE_API_KEY`。

## Plane 服务管理

进入 Plane self-host 目录：

```bash
cd /home/ubuntu/ai_projects/plane-selfhost
```

启动 Plane：

```bash
./setup.sh start
```

停止 Plane：

```bash
./setup.sh stop
```

查看 Plane 容器状态：

```bash
docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' | rg 'plane-app|NAMES'
```

确认 Plane HTTP 可访问：

```bash
curl -fsSI http://plane.dev.ai.smm.cn/
```

## 创建一个任务让 Codex 执行

打开 Plane：

```text
http://plane.dev.ai.smm.cn
```

进入 workspace `symphony-local`，打开项目 `SYM`，创建一个 work item。

建议 work item 内容写清楚：

- 标题写具体目标，例如 `修复登录页按钮样式`
- 描述写清楚要修改哪个仓库、哪个文件、验收标准
- 状态设为 `Todo` 或 `In Progress`
- 如果不想让 Symphony 执行，状态不要放在 `Todo` 或 `In Progress`

示例描述：

```md
请在前端项目中修复登录页按钮 hover 样式。

要求：
- hover 时背景色变深
- 保持移动端布局不变
- 修改后运行相关 lint/test
- 完成后在 Plane 评论里说明改了什么
```

创建后等待最多一个轮询周期，当前配置是 5 秒。可以在 Symphony Dashboard 看是否出现 running agent：

```text
http://aimanager.dev.ai.smm.cn
```

也可以用 API 查看：

```bash
curl -fsS http://aimanager.dev.ai.smm.cn/api/v1/state
```

## 指定 Codex 要处理哪个代码仓库

Symphony 创建 workspace 时会执行 `WORKFLOW.plane.local.md` 中的 `hooks.after_create`：

```bash
git clone "$SYMPHONY_SOURCE_REPO_RESOLVED" .
```

默认仓库来自 `workspace.source_repo`，当前由启动脚本设置为：

```text
/home/ubuntu/ai_projects/ai_manager
```

要让某个 Plane work item 处理不同项目，直接在描述里加一行：

```md
source_repo: plane_selfhost
```

当前 `WORKFLOW.plane.local.md` 已配置的项目名：

```text
ai_manager -> /home/ubuntu/ai_projects/ai_manager
plane_selfhost -> /home/ubuntu/ai_projects/plane-selfhost
```

也可以直接写本机绝对路径：

```md
source_repo: /path/to/your/repo
```

要求：

- `source_repo` 指向的路径必须是当前机器上已存在的 git 仓库
- 如果用项目名，项目名必须在 `workspace.source_repos` 里配置
- workspace 会创建在 `tmp/symphony-workspaces/<issue-id>` 下

如果某个项目经常使用，建议加入白名单：

```yaml
workspace:
  source_repos:
    my_service: "/home/ubuntu/projects/my_service"
```

## 修改 Symphony 行为

主要配置文件是：

```text
/home/ubuntu/ai_projects/ai_manager/elixir/WORKFLOW.plane.local.md
```

常用配置项：

```yaml
tracker:
  active_states:
    - Todo
    - In Progress
  terminal_states:
    - Done
    - Cancelled
polling:
  interval_ms: 5000
agent:
  max_concurrent_agents: 5
  max_turns: 20
codex:
  command: "${CODEX_BIN:-codex} --config shell_environment_policy.inherit=all app-server"
```

含义：

- `active_states`: Symphony 会派发给 Codex 的 Plane 状态
- `terminal_states`: 认为任务结束的 Plane 状态
- `polling.interval_ms`: 轮询间隔，单位毫秒
- `agent.max_concurrent_agents`: 最多并发运行多少个 Codex agent
- `agent.max_turns`: 单个任务最多连续跑多少轮 Codex
- `codex.command`: 启动 Codex app-server 的命令

修改 workflow 后建议重启 Symphony：

```bash
./local/stop-local.sh
SYMPHONY_WORKFLOW="$(pwd)/WORKFLOW.plane.local.md" ./local/start-local.sh
```

## 本机 Codex 使用方式

Symphony 使用本机 Codex：

```bash
/usr/local/bin/codex
```

确认 Codex 版本：

```bash
codex --version
```

确认 Codex 已登录：

```bash
test -s ~/.codex/auth.json && echo "Codex auth exists"
```

当前启动脚本会导出：

```bash
CODEX_BIN=/usr/local/bin/codex
CODEX_HOME=~/.codex
CODEX_CONFIG_FILE=~/.codex/config.toml
```

Codex 使用哪个模型、reasoning effort 等配置，取决于本机 `~/.codex/config.toml`。

## 日志和排错

查看 Symphony 状态：

```bash
cd /home/ubuntu/ai_projects/ai_manager/elixir
./local/status-local.sh
```

查看 Symphony 日志：

```bash
tail -n 200 /home/ubuntu/ai_projects/ai_manager/elixir/log/local-symphony.out
```

实时查看日志：

```bash
tail -f /home/ubuntu/ai_projects/ai_manager/elixir/log/local-symphony.out
```

查看 Plane 容器日志：

```bash
cd /home/ubuntu/ai_projects/plane-selfhost
docker logs --tail 200 plane-app-api-1
docker logs --tail 200 plane-app-worker-1
```

常见问题：

- `Symphony HTTP unreachable`: 先执行 `./local/stop-local.sh`，再重新启动。
- `Plane API token missing`: 检查 `/home/ubuntu/ai_projects/ai_manager/elixir/.env.local` 是否存在 `PLANE_API_KEY=...`。
- `Plane work items request failed status=429`: Plane API key 本地限流，等一分钟再试。不要频繁手动压测 API。
- `codex is not installed or not in PATH`: 检查 `/usr/local/bin/codex` 是否存在，或设置 `CODEX_BIN`。
- `Codex auth is missing`: 检查 `~/.codex/auth.json`，或设置 `OPENAI_API_KEY`。
- agent workspace clone 失败: 检查 Plane 描述里的 `source_repo` 是否正确，以及该路径是否是 git 仓库。

## 验证 Plane API 是否可用

进入 Symphony 目录：

```bash
cd /home/ubuntu/ai_projects/ai_manager/elixir
```

加载本地环境变量后列出 Plane states：

```bash
set -a
. ./.env.local
set +a

curl -fsS \
  -H "X-Api-Key: $PLANE_API_KEY" \
  "http://plane.dev.ai.smm.cn/api/v1/workspaces/$PLANE_WORKSPACE_SLUG/projects/$PLANE_PROJECT_ID/states/?per_page=50"
```

用 Symphony 的 Plane client 验证配置：

```bash
set -a
. ./.env.local
set +a

SYMPHONY_WORKFLOW="$(pwd)/WORKFLOW.plane.local.md" \
mise exec -- mix run --no-start -e '
Application.put_env(:symphony_elixir, :workflow_file_path, System.get_env("SYMPHONY_WORKFLOW"))
Application.ensure_all_started(:req)
IO.inspect(SymphonyElixir.Config.validate!(), label: "validate")
IO.inspect(SymphonyElixir.Tracker.fetch_candidate_issues(), label: "candidate")
'
```

如果没有 `Todo` 或 `In Progress` 的 work item，`candidate` 返回 `{:ok, []}` 是正常的。

## 安全注意事项

这个部署是本机工程预览环境，不是生产系统。

需要特别注意：

- `codex.approval_policy` 当前是 `never`，Codex 不会向你请求逐步确认。
- agent 会在 workspace 内执行任务相关命令。
- 不要把 `.env.local` 提交到 git。
- 不要把真实业务密钥写进 Plane work item 描述。
- 如果把 `source_repo` 指向重要仓库，建议先确认有备份或只在测试分支使用。

## 快速命令汇总

Symphony：

```bash
cd /home/ubuntu/ai_projects/ai_manager/elixir
./local/status-local.sh
./local/stop-local.sh
SYMPHONY_WORKFLOW="$(pwd)/WORKFLOW.plane.local.md" ./local/start-local.sh
```

Plane：

```bash
cd /home/ubuntu/ai_projects/plane-selfhost
./setup.sh start
./setup.sh stop
docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' | rg 'plane-app|NAMES'
```

Dashboard：

```text
http://aimanager.dev.ai.smm.cn
```

Plane：

```text
http://plane.dev.ai.smm.cn
```
