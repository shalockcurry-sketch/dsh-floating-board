// dsh-floating-board — host half.
//
// DSH-wide data pump for the desktop floating board. The board is a WPF window
// living in runtime/board; this plugin owns the data it reads and the command /
// sidebar entry that opens it.
//
//   data.json:  <DSH_HOME>/floating-board/data.json
//   state:      <DSH_HOME>/floating-board/配置.json
//
// The workbench is only one module. Everything below is optional: if the
// task board is empty or the workbench directory is missing, the board shows
// an empty state instead of failing to load.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { createConversationReader } from './conversations.js';

export const name = 'dsh-floating-board';
export const inject = ['commands'];

const HERE = path.dirname(fileURLToPath(import.meta.url));
const BOARD_DIR = path.join(HERE, 'runtime', 'board');
const DSH_HOME = process.env.DSH_HOME || path.join(os.homedir(), '.dsh');
const STATE_DIR = path.join(DSH_HOME, 'floating-board');
const DATA_FILE = path.join(STATE_DIR, 'data.json');
const LIVE_FILE = path.join(STATE_DIR, 'live.json');
const PROFILE = process.env.DSH_PROFILE || 'desktop';
const DEFAULT_WORKBENCH = process.env.DSH_WORKBENCH || '';
const conversations = createConversationReader(DSH_HOME);
let lastLiveKey = '';

function warn(...args) {
  try {
    // eslint-disable-next-line no-console
    console.warn('[dsh-floating-board]', ...args);
  } catch {
    /* best effort */
  }
}

function readJson(file) {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch {
    return null;
  }
}

function statSafe(file) {
  try {
    return fs.statSync(file);
  } catch {
    return null;
  }
}

function isDirectory(file) {
  try {
    return fs.statSync(file).isDirectory();
  } catch {
    return false;
  }
}

function readDir(dir) {
  try {
    return fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return [];
  }
}

function startOfToday() {
  const d = new Date();
  d.setHours(0, 0, 0, 0);
  return d.getTime();
}

function dayKey(d = new Date()) {
  const pad = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}

function prettyWorkspace(raw) {
  let s = String(raw || '');
  s = s.replace(/^--/, '').replace(/--$/, '');
  s = s.replace(/~([0-9a-fA-F]{4})/g, (_, hex) => String.fromCharCode(parseInt(hex, 16)));
  s = s.replace(/~([0-9a-fA-F]{2})/g, (_, hex) => String.fromCharCode(parseInt(hex, 16)));
  s = s.replace(/-/g, '\\');
  const parts = s.split(/[\\/]/).filter(Boolean);
  return parts.length ? parts[parts.length - 1] : raw;
}

function collectSessions() {
  const root = path.join(DSH_HOME, 'sessions');
  const today = startOfToday();
  const weekEdge = today - 6 * 24 * 60 * 60 * 1000;
  const activeEdge = Date.now() - 30 * 60 * 1000;
  let total = 0;
  let todayCount = 0;
  let weekCount = 0;
  let activeCount = 0;
  const groups = [];

  for (const ws of readDir(root)) {
    if (!ws.isDirectory()) continue;
    const wsPath = path.join(root, ws.name);
    let latest = 0;
    let sessions = 0;
    for (const entry of readDir(wsPath)) {
      if (!entry.isDirectory()) continue;
      const dirPath = path.join(wsPath, entry.name);
      // 会话目录名在新版里可能是纯 UUID，不再以 session- 开头；
      // 以 transcript 文件为准，活跃时间也取文件的 mtime（目录 mtime 不会随写入更新）。
      const transcript = statSafe(path.join(dirPath, 'session.v4.jsonl.zstd'));
      const st = transcript || statSafe(dirPath);
      if (!st) continue;
      sessions += 1;
      total += 1;
      latest = Math.max(latest, st.mtimeMs);
      if (st.mtimeMs >= today) todayCount += 1;
      if (st.mtimeMs >= weekEdge) weekCount += 1;
      if (st.mtimeMs >= activeEdge) activeCount += 1;
    }
    if (sessions > 0) {
      groups.push({
        raw: ws.name,
        name: prettyWorkspace(ws.name),
        sessions,
        latest,
      });
    }
  }

  groups.sort((a, b) => b.latest - a.latest);
  return {
    total,
    today: todayCount,
    week: weekCount,
    active: activeCount,
    workspaces: groups.slice(0, 6).map((g) => ({
      name: g.name,
      sessions: g.sessions,
      last: g.latest ? new Date(g.latest).toISOString() : null,
    })),
  };
}

function collectTasks() {
  const ledger = readJson(path.join(DSH_HOME, 'task-board', 'ledger-v2.json')) || {};
  const rows = Array.isArray(ledger.tasks) ? ledger.tasks : Array.isArray(ledger.items) ? ledger.items : [];
  const doneStatus = new Set(['done', 'completed', 'complete', 'cancelled', 'canceled', 'failed', 'archived']);
  let done = 0;
  for (const row of rows) {
    if (doneStatus.has(String(row && row.status || '').toLowerCase())) done += 1;
  }
  const items = rows.slice(0, 8).map((row) => {
    const title = String(row.title || row.name || row.subject || row.prompt || '未命名任务');
    const status = String(row.status || 'pending').toLowerCase();
    const label =
      status === 'done' || status === 'completed' || status === 'complete'
        ? '已完成'
        : status === 'running' || status === 'active'
          ? '进行中'
          : status === 'failed'
            ? '失败'
            : status === 'cancelled' || status === 'canceled'
              ? '已取消'
              : '待办';
    return {
      name: title.length > 42 ? `${title.slice(0, 42)}…` : title,
      meta: label,
    };
  });
  return { total: rows.length, open: rows.length - done, done, items };
}

function collectPlugins() {
  const profilePkg = readJson(path.join(DSH_HOME, 'profiles', PROFILE, 'package.json')) || {};
  const deps = profilePkg.dependencies && typeof profilePkg.dependencies === 'object' ? profilePkg.dependencies : {};
  const names = Object.keys(deps);
  const local = names.filter((n) => /^(link:|file:)/.test(String(deps[n])) || path.isAbsolute(String(deps[n])));
  const bundles = Array.isArray(profilePkg.dsh && profilePkg.dsh.profile && profilePkg.dsh.profile.bundles)
    ? profilePkg.dsh.profile.bundles
    : [];
  const items = names
    .slice()
    .sort((a, b) => {
      const al = local.includes(a) ? 0 : 1;
      const bl = local.includes(b) ? 0 : 1;
      return al - bl || a.localeCompare(b);
    })
    .slice(0, 8)
    .map((n) => ({ name: n, meta: local.includes(n) ? '本地' : '官方' }));
  return {
    total: names.length,
    local: local.length,
    enabled: bundles.length,
    items,
    bundles,
  };
}

function collectUsage() {
  const usage = readJson(path.join(DSH_HOME, '.dshw-usage.json')) || {};
  const history = usage.history && typeof usage.history === 'object' ? usage.history : {};
  const todayUsage = Number(usage.todayUsage ?? history[dayKey()] ?? 0);
  const balance = Number(usage.lastBalance);
  return {
    today: Number.isFinite(todayUsage) ? todayUsage : 0,
    balance: Number.isFinite(balance) ? balance : null,
    updated_at: usage.updatedAt || usage.updated_at || null,
  };
}

function collectWorkbench(config) {
  const root = String((config && config.workbenchRoot) || process.env.DSH_WORKBENCH || DEFAULT_WORKBENCH || '').trim();
  const tools = root ? path.join(root, '05-工具') : '';
  const boardJson = tools ? path.join(tools, '看板数据.json') : '';
  const data = boardJson ? readJson(boardJson) : null;
  const st = boardJson ? statSafe(boardJson) : null;
  return {
    available: Boolean(data),
    root,
    tools_dir: tools,
    data_script: tools ? path.join(tools, '看板数据.py') : '',
    checkin_script: tools ? path.join(tools, '打卡.py') : '',
    cockpit: tools ? path.join(tools, '学习驾驶舱.html') : '',
    updated_at: st ? new Date(st.mtimeMs).toISOString() : null,
    data: data || null,
  };
}

function collect(config) {
  const sessions = collectSessions();
  const tasks = collectTasks();
  const plugins = collectPlugins();
  const usage = collectUsage();
  const workbench = collectWorkbench(config);
  const live = conversations.collect();
  const modules = [
    { id: 'overview', label: '总览', value: `${sessions.today} 会话` },
    {
      id: 'conversations',
      label: '对话',
      value: live.mode === 'active' ? `${live.active_count} 进行中` : `${live.items.length} 最近`,
    },
    {
      id: 'workbench',
      label: '工作台',
      value: workbench.data
        ? (workbench.data.exam ? `${workbench.data.exam.days} 天` : '未设考试')
        : '未连接',
    },
    { id: 'tasks', label: '任务', value: `${tasks.open} 待办` },
    { id: 'plugins', label: '插件', value: `${plugins.total}` },
  ];

  return {
    schema: 1,
    generated_at: new Date().toISOString(),
    dsh: {
      online: true,
      profile: PROFILE,
      home: DSH_HOME,
      pid: process.pid,
    },
    overview: {
      sessions_total: sessions.total,
      sessions_today: sessions.today,
      sessions_week: sessions.week,
      sessions_active: sessions.active,
      tasks_open: tasks.open,
      tasks_done: tasks.done,
      tasks_total: tasks.total,
      plugins_total: plugins.total,
      plugins_local: plugins.local,
      plugins_enabled: plugins.enabled,
      usage_today: usage.today,
      balance: usage.balance,
      workspaces: sessions.workspaces,
    },
    tasks: { items: tasks.items, open: tasks.open, done: tasks.done, total: tasks.total },
    plugins: {
      items: plugins.items,
      total: plugins.total,
      local: plugins.local,
      enabled: plugins.enabled,
    },
    workbench,
    conversations: live,
    modules,
  };
}

function writeJsonAtomic(file, value) {
  fs.mkdirSync(STATE_DIR, { recursive: true });
  const tmp = `${file}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(value, null, 2), 'utf8');
  try {
    fs.rmSync(file, { force: true });
    fs.renameSync(tmp, file);
  } catch {
    try {
      fs.copyFileSync(tmp, file);
      fs.rmSync(tmp, { force: true });
    } catch (error) {
      warn(`写入 ${path.basename(file)} 失败：`, error && error.message);
    }
  }
}

function publish(config) {
  const data = collect(config);
  writeJsonAtomic(DATA_FILE, data);
  return data;
}

function publishLive() {
  const live = conversations.collect();
  const payload = {
    schema: 1,
    generated_at: live.generated_at,
    mode: live.mode,
    active_count: live.active_count,
    total: live.total,
    items: live.items,
  };
  // generated_at changes every tick; exclude it from change detection so an
  // idle board does not rewrite live.json every 3 seconds.
  const key = JSON.stringify({
    schema: payload.schema,
    mode: payload.mode,
    active_count: payload.active_count,
    total: payload.total,
    items: payload.items,
  });
  if (key === lastLiveKey) return payload;
  writeJsonAtomic(LIVE_FILE, payload);
  lastLiveKey = key;
  return payload;
}

function readPublished() {
  return readJson(DATA_FILE);
}

function openBoard() {
  if (process.platform !== 'win32') throw new Error('桌面悬浮看板只支持 Windows');
  const vbs = path.join(BOARD_DIR, 'start-board.vbs');
  if (!fs.existsSync(vbs)) throw new Error(`找不到启动器：${vbs}`);
  const wscript = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'wscript.exe');
  const child = spawn(wscript, [vbs], {
    cwd: BOARD_DIR,
    detached: true,
    stdio: 'ignore',
    windowsHide: true,
    env: {
      ...process.env,
      DSH_FLOATING_BOARD_DATA: DATA_FILE,
      DSH_FLOATING_BOARD_STATE: STATE_DIR,
    },
  });
  child.unref();
  return { ok: true, data: DATA_FILE, board: BOARD_DIR };
}

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
    },
  });
}

export function apply(ctx, config) {
  const cfg = config || {};

  // Data pump: write once now, then every 15 seconds. Keeping this outside the
  // client means the board still has fresh data when DSH is minimized.
  try {
    ctx.effect(() => {
      const tick = () => {
        try {
          publish(cfg);
        } catch (error) {
          warn('刷新 DSH 数据失败：', error && error.message);
        }
      };
      tick();
      const timer = setInterval(tick, 15000);
      return () => clearInterval(timer);
    }, 'dsh-floating-board: data pump');
  } catch (error) {
    warn('启动数据泵失败：', error && error.message);
  }

  // Conversation pump: live.json only carries the active conversations and is
  // written only when the parsed content changes. The WPF board polls this at
  // 3 seconds; data.json stays on its 15-second cadence for the heavy modules.
  try {
    ctx.effect(() => {
      const tick = () => {
        try {
          publishLive();
        } catch (error) {
          warn('刷新实时对话失败：', error && error.message);
        }
      };
      tick();
      const timer = setInterval(tick, 3000);
      return () => clearInterval(timer);
    }, 'dsh-floating-board: conversation pump');
  } catch (error) {
    warn('启动实时对话泵失败：', error && error.message);
  }

  // Slash command in DSH. `/deskboard` is the primary name: `/board` is a
  // suffix of the unrelated `/univer-board` command, so autocomplete steals it.
  const commandHandler = () => {
    try {
      openBoard();
      return { kind: 'success', text: '已打开 DSH 桌面悬浮看板' };
    } catch (error) {
      return { kind: 'error', text: `打开看板失败：${error && error.message}` };
    }
  };
  for (const commandName of ['deskboard', 'board']) {
    try {
      ctx.commands.register({
        name: commandName,
        description: '打开 DSH 桌面悬浮看板（总览 / 对话 / 工作台 / 任务 / 插件）',
        handler: commandHandler,
      });
    } catch (error) {
      warn(`注册 /${commandName} 失败：`, error && error.message);
    }
  }

  // Host routes used by the right-sidebar panel.
  try {
    ctx.inject(['connection'], (c) => {
      c.effect(() => {
        const disposeStatus = c.connection.fetch.register({
          path: '/api/dsh-floating-board/status',
          methods: ['GET'],
          requestBody: 'buffered',
          fetch: () => {
            const data = readPublished() || publish(cfg);
            const live = readJson(LIVE_FILE);
            if (live) data.conversations = live;
            return jsonResponse(data);
          },
        });
        const disposeOpen = c.connection.fetch.register({
          path: '/api/dsh-floating-board/open',
          methods: ['POST'],
          requestBody: 'buffered',
          fetch: () => {
            try {
              return jsonResponse(openBoard());
            } catch (error) {
              return jsonResponse({ ok: false, error: error && error.message }, 500);
            }
          },
        });
        const disposeRefresh = c.connection.fetch.register({
          path: '/api/dsh-floating-board/refresh',
          methods: ['POST'],
          requestBody: 'buffered',
          fetch: () => {
            try {
              return jsonResponse({ ok: true, data: publish(cfg) });
            } catch (error) {
              return jsonResponse({ ok: false, error: error && error.message }, 500);
            }
          },
        });
        return () => {
          try { disposeStatus(); } catch { /* ignore */ }
          try { disposeOpen(); } catch { /* ignore */ }
          try { disposeRefresh(); } catch { /* ignore */ }
        };
      }, 'dsh-floating-board: routes');
    });
  } catch (error) {
    warn('注册路由失败：', error && error.message);
  }

  if (cfg.autoOpen) {
    const timer = setTimeout(() => {
      try {
        openBoard();
      } catch (error) {
        warn('自动打开看板失败：', error && error.message);
      }
    }, 2500);
    if (typeof timer.unref === 'function') timer.unref();
  }
}
