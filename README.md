# DSH 悬浮看板（dsh-floating-board）

**DSH 的只读状态总览看板**：一个常驻桌面的 Windows WPF 悬浮窗，把一个 DSH profile 的总览、实时对话、任务、插件，以及可选的个人工作台模块集中在一处。它不写入 DSH 会话、不替代 DSH 窗口，也不上传任何数据。

**English:** A read-only, always-on-top Windows WPF status board for [DeepSeek Harness (DSH)](https://github.com/shalockcurry-sketch/dsh-floating-board). It shows an at-a-glance overview, live conversation summaries, tasks, installed plugins, and an optional local study/workbench module. Workbench is optional; everything else works out of the box. Windows 10/11 + DSH Desktop required.

> 截图位于 `docs/`，全部使用脱敏演示数据，不包含真实会话、余额、用户名或个人路径。

## 界面

<table>
  <tr>
    <td width="50%"><img src="docs/overview.png" alt="总览"></td>
    <td width="50%"><img src="docs/conversations.png" alt="对话"></td>
  </tr>
  <tr>
    <td><img src="docs/workbench.png" alt="工作台（可选模块）"></td>
    <td><img src="docs/tasks.png" alt="任务"></td>
  </tr>
  <tr>
    <td colspan="2" align="center"><img src="docs/plugins.png" alt="插件" width="50%"></td>
  </tr>
</table>

## 页面与定位

看板定位为**只读状态总览**，保留五个页面以保持既有接口与使用习惯兼容；减法通过「默认迷你条 + 迷你条固定信息 + 内容自适应高度 + 底部固定操作区」实现，而不是砍掉页面。

| 页面 | 内容 |
| --- | --- |
| 总览 | DSH 在线/离线/数据过期状态、今日用量（保留采集时间）、余额（保留更新时间）、今日会话、待办任务、已装插件、工作台打卡摘要、最近活跃工作区（显示前 6 并单独标注总数）、近 7 天会话、任务完成数 |
| 对话 | 真实活跃会话（15 分钟窗口）及其最近 3 条消息；没有活跃会话时回退显示最近的 3 个有内容会话；空会话不占名额 |
| 工作台（可选） | 距初试天数、阶段进度、今日专注、连续打卡、到期复习、错题重做、薄弱点、`+30 min` 打卡、打开驾驶舱；未配置时显示明确指引，不崩溃也不反复弹错 |
| 任务 | 任务板待办/已完成/已关闭统计、按时间排序的最近任务 |
| 插件 | profile 依赖总数、本地/官方/第三方分类、配置 bundle 数、已安装列表 |

## 环境要求

- Windows 10/11（64 位）。
- DSH `>= 0.2.2-rc.3`（推荐 0.3.x），自带 Node `>= 22.15`（会话 transcript 需要 `zlib.zstdDecompressSync`）。
- Windows PowerShell 5.1（系统自带，WPF 窗口不引入额外运行时）。
- 不需要 Electron，不需要额外 npm 依赖。

`package.json` 同时在顶层 `engines` 与 `dsh.engines` 声明 DSH 兼容范围，并设置 `"os": ["win32"]`，非 Windows 环境会在安装期提前报错。

## 安装（Installation）

`dsh` 是 DSH 安装目录下的 `resources\runtime\cli\bin\dsh.cmd`。如果命令不在 PATH 中，请用完整路径替换下面的 `dsh`。安装后重启 DSH 生效。

### 首选：npm（Plugin Manager / CLI）

DSH Desktop 使用 `desktop` profile，Web/无界面服务使用 `web` profile：

```powershell
# DSH Desktop（最常见）
dsh plugin --profile desktop add dsh-floating-board

# DSH Web / 无界面 profile
dsh plugin --profile web add dsh-floating-board
```

安装后确认 profile 的 `package.json` 中：

- `dependencies["dsh-floating-board"]` 是具体版本号；
- `dsh.profile.bundles` 中包含 `dsh-floating-board`。

### GitHub 来源安装

```powershell
dsh plugin --profile desktop add github:shalockcurry-sketch/dsh-floating-board
# Web profile 把 desktop 换成 web
```

GitHub 来源安装首次可能被 pnpm 的构建脚本授权拦截（`allowBuilds` / `ignored build scripts` 提示）。这是 pnpm 对依赖构建脚本的确认机制：按提示允许后**重新执行同一条命令**即可完成安装；若管理器界面要求二次确认，确认后再重试。该包本身没有原生构建脚本，授权只是为了完成 pnpm 的依赖校验。

### 本地开发安装（link）

仅用于改代码调试，普通用户请用 npm 命令：

```powershell
dsh plugin --profile desktop add link:D:\path\to\dsh-floating-board
```

### English install

```powershell
# Preferred (npm)
dsh plugin --profile desktop add dsh-floating-board
dsh plugin --profile web add dsh-floating-board

# From GitHub (approve pnpm allowBuilds/build-script prompt, then rerun if asked)
dsh plugin --profile desktop add github:shalockcurry-sketch/dsh-floating-board

# Local development only
dsh plugin --profile desktop add link:D:\path\to\dsh-floating-board
```

Restart DSH after installing. `desktop` is the DSH Desktop profile; `web` is for the web/headless profile.

## 配置工作台（可选模块）

工作台默认不绑定任何目录。全新安装、未配置 `workbenchRoot` 时，总览 / 对话 / 任务 / 插件照常工作，工作台页显示「未配置工作台（可选模块）」和配置指引，不会报错。

在 `cordis.patch.yml` 中配置自己的目录，或设置环境变量 `DSH_WORKBENCH`：

```yaml
- insert:
    - id: dsh-floating-board
      name: 'dsh-floating-board'
      config:
        workbenchRoot: 'D:\你的工作台'
        autoOpen: false
```

```powershell
$env:DSH_WORKBENCH = 'D:\你的工作台'
```

目录约定：

```text
<workbenchRoot>\05-工具\看板数据.json
<workbenchRoot>\05-工具\看板数据.py
<workbenchRoot>\05-工具\打卡.py
<workbenchRoot>\05-工具\学习驾驶舱.html
```

宿主只把看板需要的字段（考试日期、阶段、近两周打卡、复习/错题数量、薄弱点前 5）写入 `data.json`；本机脚本绝对路径只写入仅本机使用的 `runtime.json`。

## 打开方式与快捷键

1. 右侧栏「+」→「桌面看板」，再点「打开看板」。
2. 在 DSH 输入 `/deskboard`（`/board` 同样注册，但可能被自动补全抢走，推荐 `/deskboard`）。
3. 首次启动默认进入迷你条；双击迷你条或点展开按钮展开五页看板。
4. 全局快捷键 `Ctrl+Alt+B`：把被遮挡/取消置顶的窗口前置并展开；窗口已激活时再次按下可折叠。
5. `Esc`：收起为迷你条；关闭按钮会二次确认，不会误点直接退出。
6. 拖动只发生在标题栏和迷你条本体；拖动滚动条或选中文字不会拖动窗口。
7. 再次执行打开命令时，已有窗口会被前置并展开，而不是静默退出。

## 数据与状态

运行数据只写入本机 DSH home（默认 `%USERPROFILE%\.dsh\floating-board\`），不写入仓库：

```text
data.json          宿主每 15 秒采集（schema 2）
live.json          宿主每 3 秒写入对话快照与心跳
runtime.json       仅本机：工作台脚本/驾驶舱路径
配置.json          窗口位置、折叠、主题、当前页
board.ack.json     启动确认（宿主等待最多 6 秒）
board.log          看板诊断日志（含启动失败原因）
```

- **离线与过期**：DSH 退出时宿主写入 `online:false` 与离线快照，清理对话正文、工作台明细和余额。看板按 45 秒阈值判断数据年龄：超过阈值显示「DSH 离线 · 数据为 X 分钟前」或「数据已过期 · 数据为 X 分钟前」，整卡降饱和；页脚只显示数据生成时间而非本地检查时间。DSH 重启后自动恢复在线。
- **真实口径**：`active_count` 是全部真实活跃会话数（不截断到 3）；`sessions_total` 排除 `self-test`、隐藏目录、缺失 transcript 的目录；`workspaces_total` 与展示的前 6 个工作区分开；任务按时间排序，`archived/failed/cancelled` 不计入待办/完成；插件「官方」只指 `@deepseek-ai/` 包，配置 bundle 数单独标注。
- **原子写**：宿主使用同目录临时文件 + `rename` 覆盖，避免看板读到写了一半的文件。
- **启动失败有回音**：VBS 启动器同步等待 PowerShell；XAML、`Add-Type`、组策略（AllSigned / WDAC / Constrained Language）等任一失败会写入 `board.log` 与 `board.ack.json`，弹窗提示日志路径，宿主命令返回失败而非假成功。

看板脚本参数：`-Theme <0|1|2>`、`-AllowSecond`（允许第二测试窗口）、`-NoRefresh`（不自动刷新工作台）、`-StateDir <dir>`、`-DataFile <path>`。环境变量：`DSH_FLOATING_BOARD_DATA`、`DSH_FLOATING_BOARD_STATE`、`DSH_FLOATING_BOARD_ACK`、`DSH_FLOATING_BOARD_LOG`。

## 实时对话与活跃口径

- 会话来源：`%USERPROFILE%\.dsh\sessions\<工作区>\<会话目录>\session.v4.jsonl.zstd`，兼容 `session-<uuid>` 与纯 `<uuid>` 目录名。
- 会话文件由多个 zstd frame 拼接。读取时按 frame/block 头精确切帧（不会把压缩载荷里的 `28 B5 2F FD` 当帧头），逐帧解压；不支持 zstd 的 Node 会明确警告而不是永久空白。
- 冷启动先读尾部 96 KB，没有有效记录再升级到 512 KB；之后增量读尾部 512 KB 并按 `seq` 合并。读失败不推进 size/mtime，下一次会重试；缓存做 LRU/删除淘汰。
- **统一活跃窗口 15 分钟**（总览、对话页、模块摘要一致）：文件 mtime 在 15 分钟内且会话有内容为活跃；未配对 `turn/start` 在 15 分钟内显示「进行中」，超过 15 分钟降级为「可能中断」，不会永远标进行中。
- 只显示最多 3 个会话、每个会话最近 3 条消息（数据层与界面一致）；空会话不占名额，不触发 active 模式；`active_count` 报真实活跃数。
- 只提取 `user/message`（`source.kind = user`）与 `assistant/message` 文本，过滤 `system-reminder`、运行时上下文、记忆注入和纯工具调用；内容按 `seq` 去重，3 秒刷新时签名不变不重建控件。
- 右侧栏面板显示连接/离线/过期/未设考试状态；页面隐藏时暂停轮询，恢复可见立即刷新；`/status` 只返回页面需要的计数、标题与状态，不含 pid、home 或正文。

## 隐私与权限说明

- 看板只读本机 DSH 数据，**不联网、不上传**任何会话内容；所有网络无关功能在本地完成。
- 本机会在 `%USERPROFILE%\.dsh\floating-board\data.json` 与 `live.json` 保存最近展示所需的**明文副本**（标题、最近 3 个会话各最多 3 条消息、任务/插件名称、余额、今日用量）。不保存 `cwd`、`pid`、`DSH_HOME`、冗余 `last_text` 或完整工作台数据。DSH 关闭时会清理对话正文、工作台明细和余额，只保留最小离线快照；如需彻底清除，退出 DSH 后删除该目录即可。
- `runtime.json` 只包含本机工作台脚本路径，不进入 `data.json`/`live.json`。
- 宿主路由：`GET /status` 为只读精简状态；`POST /open` 与 `POST /refresh` 要求自定义请求头 `x-dsh-floating-board: 1`，并拒绝 `Sec-Fetch-Site: cross-site` 或跨站 Origin，降低跨站触发的风险。
- 权限范围：插件需要 `cordis.patch.yml` 注册与 `exec/runtime_patch` 能力来拉起仓库自带的 VBS 启动器与 PowerShell WPF 脚本。这是本地桌面窗口运行所需的能力面，不代表会联网或修改会话数据；代码完全开源可审。

## 窗口细节与已知限制

- 默认迷你条固定显示「对话数 + 今日专注/待办」，不随上次停留页面变化；展开时宽度 420 DIP，高度按内容计算并设上限，切换页面以底边为锚点不跳动；按钮固定在滚动区外。任务/插件空列表不占半屏。
- 辅助字号下限 10 DIP，按钮命中区 32 DIP，三套主题的 Muted/Faint 已调亮到小字可读；置顶/状态不只靠颜色（配合文字/Tooltip）。
- 屏幕钳制按窗口所在显示器的工作区计算，并声明 Per-Monitor DPI 感知（`SetProcessDpiAwarenessContext(-4)`）。受 Windows PowerShell 5.1 / .NET Framework WPF 限制，混合 DPI 多屏下极少数场景仍可能出现轻微缩放偏差；保存的位置不记录显示器标识，拔掉副屏后会回到当前可见工作区。这是已知限制。
- 未内置托盘图标；找回被遮挡窗口使用 `Ctrl+Alt+B` 全局快捷键（每 80 ms 轮询按键状态，不占用系统热键注册）。
- 打卡操作有确认框与异步进度（不冻结窗口），失败会提示；未提供撤销历史，需要修正请在工作台里编辑打卡记录。
- 任务/插件列表最多显示 8 条；对话页最多 3 个会话、每个 3 条消息。
- 工作台未配置时显示未连接/未配置指引；若 PowerShell 被组策略拦截，启动会失败并在 `board.ack.json` / `board.log` 给出原因与日志路径。
- 只支持 Windows；非 Windows 平台会在安装期由 `os` 字段拒绝。

## 测试与 CI

```powershell
npm run check   # node --check index.js conversations.js client.js
npm test        # node --test test/*.test.mjs
```

`test/conversations.test.mjs` 使用合成 zstd fixture 覆盖：多 frame 拼接、压缩载荷内含 magic、活跃/中断判定、空会话隔离、`active_count` 真实计数、self-test/隐藏目录排除、尾部增量读取。`test/index.test.mjs` 覆盖 `/status` 字段最小化、离线清理、工作台数据压缩。GitHub Actions 在 Linux 跑 Node 测试，在 Windows 用 PowerShell Parser 检查 `floating-board.ps1` 语法与必需文件。

## 结构

```text
index.js                 DSH 宿主半：数据泵、离线写出、路由、命令、启动 ACK
conversations.js         zstd transcript 切帧、活跃判断、LRU 缓存
client.js                右侧栏「桌面看板」面板
cordis.patch.yml         Loader 注册与可选配置
runtime/board/           WPF 看板（floating-board.ps1）、VBS 启动器（start-board.vbs）、图标
test/                    自动化 fixture 测试
docs/                    脱敏演示截图（不包含在 npm 包内）
.github/workflows/ci.yml CI
CHANGELOG.md             版本记录
```

## License

MIT。见 [LICENSE](LICENSE)。