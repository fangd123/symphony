# Plane Demo 工作流复刻备忘

本文记录对 Symphony demo 视频的观察，以及后续把同类体验落到 Plane 集成上的开发拆解。

参考视频：

`https://github.com/openai/symphony/raw/refs/heads/main/.github/media/symphony-demo.mp4`

本次分析时用 `ffmpeg` 生成过临时关键帧，路径在 `/tmp/symphony-demo-video/`。如果临时文件还在，可以直接查看：

- `/tmp/symphony-demo-video/contact-sheet.png`
- `/tmp/symphony-demo-video/frame-05.png`
- `/tmp/symphony-demo-video/frame-06.png`
- `/tmp/symphony-demo-video/merge-08.png`

重新生成关键帧：

```bash
mkdir -p /tmp/symphony-demo-video
curl -L --fail --output /tmp/symphony-demo-video/symphony-demo.mp4 \
  https://github.com/openai/symphony/raw/refs/heads/main/.github/media/symphony-demo.mp4
ffmpeg -hide_banner -loglevel error -y \
  -i /tmp/symphony-demo-video/symphony-demo.mp4 \
  -vf fps=1/5 /tmp/symphony-demo-video/frame-%02d.png
ffmpeg -hide_banner -loglevel error -y \
  -i /tmp/symphony-demo-video/symphony-demo.mp4 \
  -vf fps=1/5,scale=480:-1,tile=3x3 \
  /tmp/symphony-demo-video/contact-sheet.png
```

## 视频里的核心流程

demo 展示的不是 `request_user_input` 式的实时交互选择，而是基于 issue 状态机的异步协作：

1. 用户在 `Todo` 中创建一个简短 issue。
2. Symphony/Codex 看到 `Todo` 后，自动把 issue 移到 `In Progress`。
3. Agent 在 issue 评论区创建并维护一个 `## Codex Workpad`。
4. Workpad 里包含完整计划、验收标准、验证项，并在执行过程中自动打勾。
5. Agent 完成代码修改、验证、PR 创建后，把 GitHub PR 作为 resource/link 关联回 issue。
6. 对 UI 或 app 类任务，Agent 把最终截图或录屏贴回 issue 评论，作为人工验收材料。
7. Agent 把 issue 移到 `Human Review`，此时系统停下来等待人工。
8. 人工审核通过后，把 issue 手动移动到 `Merging`。
9. `Merging` 是 active state，系统再次调度 Agent，执行 `land` 流程合并 PR。
10. PR 合并完成后，Agent 把 issue 移到 `Done`。

关键点：`Human Review` 是人工停靠区，不应该被自动继续执行；`Merging` 是人工批准后的自动落地入口。

## 目标状态机

建议 Plane 侧按下面的状态组织：

```text
Backlog       -> 不处理，等待人工移到 Todo
Todo          -> 自动接单，立即转 In Progress
In Progress   -> Codex 实施、更新 workpad、创建 PR、贴验收材料
Human Review  -> 非 active，等待人工验收
Merging       -> active，运行 land/merge 流程
Rework        -> active，重新规划并处理反馈
Done          -> terminal，清理工作区
Cancelled     -> terminal，停止处理
Duplicate     -> terminal，停止处理
```

配置原则：

- `active_states` 包含 `Todo`、`In Progress`、`Merging`、`Rework`。
- `terminal_states` 包含 `Done`、`Cancelled`、`Canceled`、`Duplicate`。
- `Human Review` 不放在 `active_states`，否则会继续自动跑。
- `Merging` 必须放在 `active_states`，否则人工移过去后不会触发自动 merge。

## 当前代码现状

已有能力：

- `WORKFLOW.md` 的 Linear 版本已经包含完整状态机和 workpad 规则。
- `WORKFLOW.plane.local.md` 已经能连接本地 Plane，并支持 `Todo` / `In Progress` 基础调度。
- Plane tracker 目前支持拉取 work items、创建评论、更新 issue 状态。
- `AppServer` 会在一个 issue active 时连续跑多个 turn，直到 issue 离开 active state、进入 terminal state，或达到 `agent.max_turns`。

主要差距：

- Plane workflow 还没有移植 demo 那套完整状态机。
- Plane client 还没有“查找并更新同一个 workpad 评论”的能力。
- Plane client 还没有稳定的附件/图片/录屏上传能力。
- Codex app-server 只内置了 `linear_graphql` 动态工具；Plane 侧还没有同等的 `plane_api` 或 tracker 工具。
- PR/resource 关联在 Linear workflow 里依赖 Linear/MCP/GitHub 习惯，Plane 侧需要确认 API 字段和上传方式。

## 推荐开发拆解

### 阶段 1：Workflow 先对齐 demo 状态机

目标：先用 prompt 和现有 Plane API 能力跑通大流程。

改动建议：

- 更新 `WORKFLOW.plane.local.md` 和 `WORKFLOW.plane.local.example.md`。
- 把 `active_states` 扩展为 `Todo`、`In Progress`、`Merging`、`Rework`。
- 把 prompt 改成接近 `WORKFLOW.md` 的状态路由规则。
- 明确 `Todo -> In Progress`、`In Progress -> Human Review`、`Merging -> Done`。
- 明确 `Human Review` 不执行，只等待人工把 issue 移到 `Merging` 或 `Rework`。

阶段 1 完成后，应该可以做到：

- 用户在 Plane `Todo` 写 issue。
- Agent 自动移到 `In Progress`。
- Agent 通过评论记录计划和结果。
- 完成后移动到 `Human Review`。
- 人工移到 `Merging` 后，Agent 再次启动。

### 阶段 2：Plane Workpad 评论更新

目标：做出视频里“同一个计划评论持续更新、自动打勾”的体验。

需要补的能力：

- `Plane.Client.list_comments(issue_id)`。
- `Plane.Client.update_comment(comment_id, body)` 或 Plane 对应的 work item comment update API。
- Tracker boundary 增加 comment list/update，或新增 Plane 专用工具。
- Prompt 里要求只维护一个 `## Codex Workpad` 评论。

验收标准：

- 同一个 issue 不会产生多个重复 workpad。
- Plan、Acceptance Criteria、Validation 能在同一个评论里持续更新。
- 已完成项会被自动勾选。

### 阶段 3：PR / Resource / 附件回传

目标：让 Plane issue 像视频里一样看到 PR 链接和最终截图/录屏。

需要确认 Plane API：

- 是否有 work item link/resource API。
- 是否支持 comment 内上传图片或附件。
- 是否需要先上传 asset，再把 asset URL 写入评论。

实现路径：

- 最小版：把 PR URL 和本地截图路径写进 workpad。
- 可用版：把 PR URL 作为 Plane link/resource 关联到 issue。
- 完整版：上传截图/录屏，并在评论中内嵌展示。

建议优先支持截图，录屏可以后置。

### 阶段 4：Merging 自动落地

目标：人工把 issue 移到 `Merging` 后，Agent 自动合并 PR，并移动到 `Done`。

需要补齐：

- Plane workflow 里明确 `Merging` 时运行 `land` skill。
- Agent 能找到当前 issue 对应的 PR。
- PR checks green 后执行 squash merge。
- merge 成功后调用 Plane state update，把 issue 移到 `Done`。

注意事项：

- `Merging` 要放在 `active_states`。
- `Done` 要放在 `terminal_states`。
- merge 失败或 CI 失败时不要直接 Done，要保持 active 或转 `Rework`，并在 workpad 里记录原因。

## 不建议先做的方向

暂时不建议先实现 `request_user_input` 式的实时交互。

原因：

- demo 里展示的主流程不是实时交互，而是 issue 状态驱动。
- 当前 app-server 在 Plane 自动化链路里不会真正暂停等待用户点击选项。
- 真交互需要持久化 pending question、保持 Codex session 可恢复、在 Plane UI/评论里回传答案，改动面更大。

更实用的优先级：

1. 先复刻 `Todo -> In Progress -> Human Review -> Merging -> Done`。
2. 再做可更新 workpad。
3. 再做截图/录屏和 PR resource 回传。
4. 最后再考虑人工决策选项或实时交互。

## Plane issue 编写建议

用户创建 issue 时保持简单即可：

```md
目标：
在 Todo 应用底部的 Active 和 Completed 筛选项后面显示数量徽标。

验收标准：
- Active 后显示当前未完成数量。
- Completed 后显示当前已完成数量。
- 切换筛选时原有行为不变。
- 提供截图或录屏作为验收材料。

source_repo: ai_manager
```

如果任务属于其他仓库，使用已配置的仓库名：

```md
source_repo: plane_selfhost
```

## 后续开发入口

建议下一次从这两个文件开始：

- `elixir/WORKFLOW.plane.local.md`
- `elixir/WORKFLOW.plane.local.example.md`

然后补 Plane 评论读取/更新：

- `elixir/lib/symphony_elixir/plane/client.ex`
- `elixir/lib/symphony_elixir/plane/adapter.ex`
- `elixir/lib/symphony_elixir/tracker.ex`

最后再考虑把 Plane 操作暴露成 Codex dynamic tool，类似当前的 `linear_graphql`：

- `elixir/lib/symphony_elixir/codex/dynamic_tool.ex`
