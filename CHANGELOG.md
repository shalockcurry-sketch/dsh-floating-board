# Changelog

## [1.1.0] - 2026-12-23

### Fixed
- **Data truthfulness:** `data.json` now carries an explicit online flag; shutdown writes an offline snapshot and scrubs message/workbench/balance data. The board shows `DSH 离线 · 数据为 X 分钟前` / `数据已过期` and dims stale cards instead of pretending to be online. `live.json` updates its heartbeat every 3 seconds; footers show data time, not local check time.
- **Startup feedback:** the VBS launcher waits for PowerShell, writes failure diagnostics to `board.log` and `board.ack.json`, and shows an error dialog; the host waits for the startup ACK (6 s) and reports the log path on failure. `spawn` errors are handled; `autoOpen` timer is disposed with the plugin.
- **Activity semantics:** one 15-minute window across overview, conversations and summary; unmatched `turn/start` older than 15 minutes is labeled `可能中断` (interrupted) instead of running. Empty sessions cannot enter active mode or take slots; `active_count` is the real count; the old 4-candidate cap is removed.
- **Counter accuracy:** `sessions_total` excludes `self-test`, hidden directories and missing transcripts; workspace total is reported separately from the top 6; tasks are sorted and archived/failed/cancelled are not counted as open/done; plugins split local / official (`@deepseek-ai/` only) / community and bundle config count is labeled separately; balance keeps `updated_at`; `prettyWorkspace` preserves `~002d` hyphens.
- **Workbench safety:** empty `workbenchRoot` no longer throws in PowerShell 5.1 (`Test-Path -LiteralPath ''`); unconfigured workbench shows guidance and stays quiet on the 5-minute timer.
- **Transcript decoding:** zstd frames are walked by frame/block headers instead of naive magic splitting; tail misses do not advance size/mtime; cache is LRU/evicted; missing zstd support warns explicitly.
- **Performance:** adaptive tail reads (96 KB cold, 512 KB fallback, 128 KB header), 15-second pump reuses the 3-second snapshot, atomic replace uses same-directory tmp + rename, and tick time is recorded in `diagnostics`.
- **Privacy:** `GET /status` returns only the minimal counters/titles; `data.json`/`live.json` no longer contain cwd, pid, DSH home, redundant `last_text` or full workbench payloads; workbench tool paths move to local-only `runtime.json`; messages kept to displayed 3.
- **Security:** POST routes require `x-dsh-floating-board: 1` and reject cross-site/foreign-origin requests.
- **Window/UX:** default is the mini bar; mini bar always shows active/recent conversation count plus today's focus or todo; expanded height follows content (tasks empty 404 DIP, no scrollbar overlap), right edge anchored when switching/folding; drag limited to header/mini body; double-click mini expands; `Ctrl+Alt+B` global hotkey brings forward/toggles collapse; `Esc` collapses; close asks for confirmation; pin/close separated; buttons focusable with 32 px hit targets; check-in confirms and runs asynchronously; toasts report real data age; per-display work-area clamping; idle opacity fade; exam-less state shows `未设置` instead of a large dash; fonts floor raised to 10 DIP and theme muted/faint colors brightened.
- **Sidebar client:** sends the CSRF header, uses `AbortController` and pauses polling while the tab is hidden, and shows consistent `未连接 / 未设考试 / 已连接 / 数据过期` states.

### Added
- Automated fixture tests for zstd framing, transcript parsing, active/interrupted rules, counting, status minimization, offline cleanup and workbench compaction.
- GitHub Actions CI (Node tests + PowerShell syntax parse).
- `CHANGELOG.md`, English README intro/install section, `os: ["win32"]`, top-level `engines.node`/`engines.dsh`, keywords, and npm `files` without `docs` screenshots.

### Notes
- The five pages are kept for interface compatibility; the subtraction is achieved through the default mini bar, fixed mini content, content-sized windows and bottom-anchored action buttons.
- 1.0.2 was the last version published to npm; 1.0.3/1.0.4 existed only on GitHub. 1.1.0 supersedes all of them.
- npm publishing and third-party marketplace submission may require account credentials/approval outside CI.

## [1.0.2] - 2026-12-04

- First public npm release: WPF floating board with overview / conversations / workbench / tasks / plugins pages.