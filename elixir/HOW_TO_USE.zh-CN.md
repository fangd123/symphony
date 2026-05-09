# 如何使用这套 Symphony + Plane + Codex 系统

这份文档按“实际怎么用”来写。你可以把这套系统理解成一个本地 AI 开发流水线：

- Plane 负责记录任务。
- Symphony 负责从 Plane 取任务、创建工作区、调度 agent。
- Codex 负责在工作区里实际读代码、改代码、跑命令。
- 每个 Plane work item 对应一个独立 workspace。

## 一句话用法

你在 Plane 里写一个任务，把状态设成 `Todo` 或 `In Progress`，Symphony 就会自动把这个任务交给本机 Codex 执行。

## 你每天主要看哪里

Plane:

```text
http://plane.dev.ai.smm.cn
```

用于创建任务、查看任务状态、看评论。

Symphony Dashboard:

```text
http://aimanager.dev.ai.smm.cn
```

用于看当前有没有 agent 正在跑、是否排队、有没有重试。

Symphony 状态 API:

```bash
curl -fsS http://aimanager.dev.ai.smm.cn/api/v1/state
```

用于命令行快速确认系统状态。

## 第一次使用前先确认服务正常

进入 Symphony 目录：

```bash
cd /home/ubuntu/ai_projects/ai_manager/elixir
```

确认 Symphony 正在运行：

```bash
./local/status-local.sh
```

你应该能看到：

- `Process: running`
- `HTTP: reachable`
- `Codex: /usr/local/bin/codex`
- `Agents: 0/5` 或类似状态

确认 Plane 正在运行：

```bash
cd /home/ubuntu/ai_projects/plane-selfhost
docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' | rg 'plane-app|NAMES'
```

确认 Plane 页面可访问：

```bash
curl -fsSI http://plane.dev.ai.smm.cn/
```

## 最重要的概念：任务会在哪个仓库里执行

Symphony 会为每个任务创建独立 workspace，然后把目标 git 仓库 clone 到这个 workspace 里。

当前默认仓库是：

```text
/home/ubuntu/ai_projects/ai_manager
```

你现在可以直接在 Plane work item 描述里指定目标项目，不需要为了每个项目重启 Symphony。

当前已配置的项目名：

```text
ai_manager -> /home/ubuntu/ai_projects/ai_manager
plane_selfhost -> /home/ubuntu/ai_projects/plane-selfhost
```

在 Plane 描述里加一行即可：

```md
source_repo: plane_selfhost
```

也可以直接指定本机绝对路径：

```md
source_repo: /home/ubuntu/my_app
```

要求这个路径必须是一个已经存在的 git 仓库。

如果 Plane 描述里不写 `source_repo`，Codex 会在默认仓库的副本里工作。

## 一次完整任务流程

### 1. 打开 Plane

浏览器打开：

```text
http://plane.dev.ai.smm.cn
```

进入 workspace：

```text
symphony-local
```

进入项目：

```text
SYM
```

### 2. 创建 work item

创建一个新 work item。

标题要直接说明目标，例如：

```text
修复登录页按钮 hover 样式
```

描述建议写成这样：

```md
目标：
修复登录页按钮 hover 样式。

背景：
当前 hover 时按钮颜色变化不明显。

要求：
- 修改登录页按钮 hover 样式
- 保持移动端布局不变
- 如有相关测试或 lint，请运行
- 完成后说明修改内容

验收标准：
- hover 时按钮背景色明显变深
- 页面布局不破坏
- 相关检查通过
```

### 3. 把状态设为可执行状态

把 work item 状态设成下面任意一个：

- `Todo`
- `In Progress`

Symphony 只会处理这些 active states。

如果你还不想让 Codex 执行，不要把状态设成 `Todo` 或 `In Progress`。

### 4. 等待 Symphony 轮询

当前轮询间隔是 5 秒。

打开 Dashboard：

```text
http://aimanager.dev.ai.smm.cn
```

如果任务被派发，你会看到 running agent。

也可以命令行查看：

```bash
curl -fsS http://aimanager.dev.ai.smm.cn/api/v1/state
```

### 5. 查看执行过程

看 Dashboard 是最直接的方式。

也可以看日志：

```bash
cd /home/ubuntu/ai_projects/ai_manager/elixir
tail -f log/local-symphony.out
```

每个任务会创建自己的 workspace，默认在：

```text
/home/ubuntu/ai_projects/ai_manager/elixir/tmp/symphony-workspaces/
```

workspace 名称通常来自 Plane issue identifier。

### 6. 查看结果

Codex 执行结束后，你需要检查：

- Plane work item 评论里有没有 Codex 留下的说明
- work item 状态是否被移动到 `Done`
- workspace 中是否有代码修改
- 如果目标仓库是本地仓库 clone，是否需要你手动合并或提交修改

注意：这套本地部署默认是在 workspace 副本里工作，不会直接修改原始仓库工作区。

## 怎么判断任务有没有被执行

任务会被执行需要同时满足：

- Plane 服务正常
- Symphony 服务正常
- `WORKFLOW.plane.local.md` 正在使用
- `.env.local` 里有有效 `PLANE_API_KEY`
- work item 在项目 `SYM`
- work item 状态是 `Todo` 或 `In Progress`
- Plane 描述里的 `source_repo` 为空、已配置，或指向一个可用的本机 git 仓库
- 当前并发数没有超过 `agent.max_concurrent_agents`

当前配置最多并发：

```yaml
agent:
  max_concurrent_agents: 5
```

## 什么时候任务会停止

以下情况会停止或不再继续：

- Plane work item 状态变成 `Done`
- Plane work item 状态变成 `Cancelled`
- work item 从 active states 移出
- Codex 达到 `agent.max_turns`
- workspace 创建失败
- Codex app-server 启动失败
- Plane API 返回错误或限流

## 如何暂停一个任务

最简单方式是在 Plane 中把 work item 状态改成非 active state。

例如：

- 从 `In Progress` 改到 `Done`
- 从 `Todo` 改到 `Cancelled`
- 改到其他不在 `active_states` 里的状态

Symphony 下次刷新状态时会停止对应 agent。

如果要暂停整个系统：

```bash
cd /home/ubuntu/ai_projects/ai_manager/elixir
./local/stop-local.sh
```

## 如何重新执行一个任务

如果一个任务已经结束，但你想让 Codex 再处理一次：

1. 在 Plane 里打开该 work item。
2. 补充新的评论或修改描述，说明还要做什么。
3. 把状态改回 `Todo` 或 `In Progress`。
4. 等 Symphony 下一轮 poll。

如果 workspace 里已有旧内容，必要时先删除对应 workspace：

```bash
rm -rf /home/ubuntu/ai_projects/ai_manager/elixir/tmp/symphony-workspaces/<issue-identifier>
```

## 如何换一个项目给 Codex 做

假设你有一个项目：

```text
/home/ubuntu/projects/my_service
```

确认它是 git 仓库：

```bash
git -C /home/ubuntu/projects/my_service rev-parse --show-toplevel
```

然后在 Plane work item 描述里写：

```md
source_repo: /home/ubuntu/projects/my_service

任务：
...
```

如果这个项目经常使用，建议把它加入 `WORKFLOW.plane.local.md` 的白名单：

```yaml
workspace:
  source_repos:
    my_service: "/home/ubuntu/projects/my_service"
```

之后 Plane 描述就可以简写成：

```md
source_repo: my_service
```

## 如何修改任务模板

Codex 收到的指令模板在：

```text
/home/ubuntu/ai_projects/ai_manager/elixir/WORKFLOW.plane.local.md
```

底部 Markdown 部分就是 prompt 模板：

```md
You are working on a Plane work item `{{ issue.identifier }}`.

Title: {{ issue.title }}
State: {{ issue.state }}
Labels: {{ issue.labels }}

...
```

你可以改成中文，例如：

```md
你正在处理 Plane 任务 `{{ issue.identifier }}`。

任务标题：{{ issue.title }}
任务状态：{{ issue.state }}

任务描述：
{{ issue.description }}

请在当前 workspace 中完成任务。完成后说明修改了哪些文件、运行了哪些检查。
```

修改后重启 Symphony：

```bash
./local/stop-local.sh
SYMPHONY_WORKFLOW="$(pwd)/WORKFLOW.plane.local.md" ./local/start-local.sh
```

## 常用运维命令

查看 Symphony：

```bash
cd /home/ubuntu/ai_projects/ai_manager/elixir
./local/status-local.sh
```

重启 Symphony：

```bash
cd /home/ubuntu/ai_projects/ai_manager/elixir
./local/stop-local.sh
SYMPHONY_WORKFLOW="$(pwd)/WORKFLOW.plane.local.md" ./local/start-local.sh
```

看 Symphony 日志：

```bash
tail -n 200 /home/ubuntu/ai_projects/ai_manager/elixir/log/local-symphony.out
```

看 Plane API 日志：

```bash
docker logs --tail 200 plane-app-api-1
```

看 Plane worker 日志：

```bash
docker logs --tail 200 plane-app-worker-1
```

确认 Codex：

```bash
codex --version
test -s ~/.codex/auth.json && echo "Codex auth exists"
```

## 常见问题

### Plane 里创建了任务，但 Symphony 没有执行

检查：

```bash
cd /home/ubuntu/ai_projects/ai_manager/elixir
./local/status-local.sh
```

再检查 work item 状态是不是 `Todo` 或 `In Progress`。

如果状态没问题，看日志：

```bash
tail -n 200 log/local-symphony.out
```

常见原因：

- `PLANE_API_KEY` 缺失或失效
- Plane API 被限流，出现 `429`
- work item 不在项目 `SYM`
- Plane 描述里的 `source_repo` 名称未配置，或路径不是 git 仓库
- workspace clone 失败
- Codex 未登录

### 出现 Plane API 429

这是 Plane API key 限流。先等一分钟再试。

不要连续高频执行 API smoke test。

### workspace clone 失败

先看 Symphony 日志里的具体错误：

```bash
cd /home/ubuntu/ai_projects/ai_manager/elixir
tail -n 200 log/local-symphony.out
```

再确认 Plane 描述里的 `source_repo` 是否正确，并确认它能被 git 识别：

```bash
git -C /path/to/repo rev-parse --show-toplevel
```

### Codex 没有执行

确认 Codex 可用：

```bash
which codex
codex --version
test -s ~/.codex/auth.json && echo "Codex auth exists"
```

如果没有登录，需要先完成本机 Codex 登录或设置可用 API key。

## 推荐使用习惯

- 一个 Plane work item 只写一个清晰任务。
- 描述里写验收标准，不要只写一句“优化一下”。
- 不要把密码、token、私钥写进 Plane 描述。
- 对大任务先拆成多个小任务。
- 让 Codex 修改重要项目时，先用 `source_repo` 指定测试仓库或测试分支对应的仓库。
- 执行完后人工 review workspace 里的修改，再决定是否合并到主仓库。

## 最短可执行步骤

如果你只想快速跑一单：

1. 确认服务：

```bash
cd /home/ubuntu/ai_projects/ai_manager/elixir
./local/status-local.sh
```

2. 打开 Plane：

```text
http://plane.dev.ai.smm.cn
```

3. 在 `symphony-local` / `SYM` 创建 work item。

4. 把状态设为 `Todo`。

5. 打开 Dashboard 看执行：

```text
http://aimanager.dev.ai.smm.cn
```

6. 执行完后在 workspace 或 Plane 评论中检查结果。
