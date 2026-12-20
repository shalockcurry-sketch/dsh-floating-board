# DSH 悬浮看板（dsh-floating-board）

DSH 的本地桌面悬浮看板插件。它不是独立应用：数据、入口和状态由 DSH 插件提供，浮在桌面上的是 WPF 窗口。

看板面向整个 DSH，**工作台只是五个模块之一**：

| 模块 | 内容 |
| --- | --- |
| 总览 | DSH 在线状态、今日用量、余额、今日会话、待办、插件数、工作台打卡、最近活跃工作区（显示前 3，标注总数）、近 7 天会话、任务完成数 |
| 对话 | 正在进行的对话：会话切换、最近 3 条消息、工作区、活跃状态；没有进行中时回退显示最近的对话 |
| 工作台 | 距考试天数、阶段进度、今日专注、连续打卡、到期复习、错题重做、薄弱点、`+30 min`、打开驾驶舱 |
| 任务 | DSH 任务板的待办/已完成统计和最近任务 |
| 插件 | profile 依赖总数、本地插件数、启用 bundle 数、已安装列表 |

> 截图在 `docs/`，使用脱敏的演示数据；不包含真实会话、余额或个人工作区。

## 界面

<table>
  <tr>
    <td width="50%"><img src="docs/overview.png" alt="总览"></td>
    <td width="50%"><img src="docs/conversations.png" alt="对话"></td>
  </tr>
  <tr>
    <td><img src="docs/workbench.png" alt="工作台"></td>
    <td><img src="docs/tasks.png" alt="任务"></td>
  </tr>
  <tr>
    <td colspan="2" align="center"><img src="docs/plugins.png" alt="插件" width="50%"></td>
  </tr>
</table>

## 特性

- 无边框、始终置顶、可拖动、可折叠的 WPF 窗口。
- 总览 / 对话 / 工作台 / 任务 / 插件五页，三套主题。
- 对话页每 3 秒刷新，读取 DSH 本地会话 transcript；不离开桌面就能看到最近消息。
- 会话目录兼容 `session-<uuid>` 与纯 `<uuid>` 两种命名，活跃时间取 transcript 文件修改时间。
- 对话页内容没变时不重建控件；页脚显示看板最近一次检查 `live.json` 的时间。
- 右侧栏注册「桌面看板」标签，可打开看板、刷新数据，并显示活跃对话摘要。
- 工作台目录缺失时，工作台页显示未连接，其他模块仍可用。
- 工作台未设置考试日期时，「距初试」显示「— / 未设置初试日期」，模块摘要显示「未设考试」，不会误报 0 天。
- 切换主题后立即重绘工作台统计数字与对话页颜色，无需等待下一轮 15 秒刷新。

## 环境要求

- Windows 10/11。
- DSH Desktop。
- Windows PowerShell 5.1（WPF）。
- DSH 版本 `>= 0.2.2-rc.3`（见 `package.json` 的 `dsh.engines`）。

## 安装

把仓库放到任意目录，例如：

```text
D:\dsh-plugins\dsh-floating-board
```

然后在 DSH profile 里注册本地插件：

```powershell
& '<DSH_INSTALL>\resources\runtime\cli\bin\dsh.cmd' plugin --profile desktop add 'link:<REPO_PATH>'
```

其中：

- `<DSH_INSTALL>` 是 DSH 安装目录。
- `<REPO_PATH>` 是本仓库的绝对路径。

安装后确认 profile 的 `package.json` 同时有：

- `dependencies["dsh-floating-board"] = "link:<REPO_PATH>"`
- `dsh.profile.bundles` 中包含 `dsh-floating-board`

然后正常重启 DSH。

## 配置工作台（可选）

工作台模块默认不绑定任何目录。要接入自己的学习工作台，在 `cordis.patch.yml` 中设置：

```yaml
- insert:
    - id: dsh-floating-board
      name: 'dsh-floating-board'
      config:
        workbenchRoot: 'D:\你的工作台'
        autoOpen: false
```

也可以设置环境变量：

```powershell
$env:DSH_WORKBENCH = 'D:\你的工作台'
```

工作台目录约定为：

```text
<workbenchRoot>\05-工具\看板数据.json
<workbenchRoot>\05-工具\看板数据.py
<workbenchRoot>\05-工具\打卡.py
<workbenchRoot>\05-工具\学习驾驶舱.html
```

目录或 `看板数据.json` 不存在时，工作台页显示「未连接」，其他页面不受影响。

## 打开方式

1. 右侧栏标签条的「+」→「桌面看板」。
2. 打开「桌面看板」面板后点「打开看板」。
3. 在 DSH 输入 `/deskboard`。
4. 引导页里的「桌面看板」卡片。

`/board` 仍然注册，但可能被其他命令的自动补全抢走，日常建议用 `/deskboard`。

## 数据与状态

所有运行数据都在 DSH home 下，不写入仓库：

```text
%USERPROFILE%\.dsh\floating-board\data.json
%USERPROFILE%\.dsh\floating-board\live.json
%USERPROFILE%\.dsh\floating-board\配置.json
```

- `data.json`：宿主每 15 秒采集一次，包含总览、任务、插件、工作台和对话快照。
- `live.json`：宿主每 3 秒检查会话，内容变化才写入；看板每 3 秒读取。
- `配置.json`：窗口位置、折叠状态、主题和当前页。

看板参数：

- `-Theme`：主题。
- `-AllowSecond`：允许第二个测试窗口。
- `-NoRefresh`：不自动刷新工作台。
- `-StateDir`：状态目录。
- `-DataFile`：数据文件。

对应环境变量：`DSH_FLOATING_BOARD_DATA`、`DSH_FLOATING_BOARD_STATE`。

## 实时对话

- 会话来源：`%USERPROFILE%\.dsh\sessions\<工作区>\<会话目录>\session.v4.jsonl.zstd`，会话目录可能是 `session-<uuid>` 或纯 `<uuid>`。
- 会话的活跃时间取 transcript 文件的 mtime（目录 mtime 不会随写入更新），总览的「最近活跃」和「近 7 天会话」也基于它计算。
- 该文件是多个 zstd frame 顺序拼接；读取时按 `28 B5 2F FD` 切帧、逐帧解压，不能对整个文件调用一次 `zstdDecompressSync`。
- “进行中”窗口为 15 分钟：文件 mtime 在 15 分钟内，或 transcript 里最后一个 `turn/start` 没有对应的 `turn/end`。
- 没有进行中的会话时，回退展示最近 30 天内最近 3 个有内容的会话，标题为「最近对话」；30 天内没有会话时仍会显示最近的会话。只有会话头、没有消息的空会话会跳过，不占用名额。
- 只提取 `user/message` 中 `source.kind = user` 的真实用户消息，以及 `assistant/message` 的文本块；会过滤 `time-context`、`system-reminder`、`meow-memory-*`、运行时上下文和纯工具调用。
- 一次最多展示 3 个会话；点会话胶囊切换，正文显示选中会话的最近 3 条消息。消息是摘要式只读展示，不替代 DSH 里的完整会话。
- 首次读取会解析整个 transcript；之后只读尾部 512 KB 并按 `seq` 合并，避免每次刷新都重解大文件。

## 隐私

- 看板只读取本机 DSH 数据，不上传任何会话内容。
- `data.json`、`live.json`、`配置.json` 已加入 `.gitignore`，不会进入仓库。
- 仓库中的截图使用脱敏演示数据；不要把自己的 `docs/` 截图直接提交到公开仓库。

## 结构

```text
index.js                 DSH 宿主半：数据泵、命令、宿主路由
conversations.js         会话 transcript 读取和活跃判断
client.js                右侧栏「桌面看板」面板
cordis.patch.yml         Loader 注册和插件配置
runtime/board/           WPF 看板、VBS 启动器、图标
docs/                    脱敏截图
```

## 已知限制

- 只支持 Windows（WPF + PowerShell 5.1）。
- 对话页最多同时显示 3 个会话胶囊、每个会话最近 3 条消息；标题在胶囊上会截断，完整标题看卡片或 Tooltip。
- `workspace` 名称含 `self-test` 的自动化测试会话不会进入对话页。
- 对话内容是摘要式只读展示，不能在看板里直接回复；需要继续对话时点「打开 DSH」。
- 任务/插件列表最多显示 8 条；插件页高度 530 DIP，8 条刚好放下；对话页高度 582 DIP，可完整显示 3 条消息和操作按钮。
- 工作台目录缺失时，工作台页显示「未连接」，总览/对话/任务/插件仍可用；有工作台数据但未设置考试日期时，距初试显示「—」，模块摘要为「未设考试」。

## License

MIT。见 [LICENSE](LICENSE)。
