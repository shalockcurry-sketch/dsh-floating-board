// dsh-floating-board — host half.
//
// DSH-wide data pump for the desktop floating board. The board is a WPF window
// living in runtime/board; this plugin owns the data it reads and the command /
// sidebar entry that opens it.
//
//   data.json:    <DSH_HOME>/floating-board/data.json   (public snapshot for the board)
//   live.json:    <DSH_HOME>/floating-board/live.json   (3-second conversation snapshot)
//   runtime.json: <DSH_HOME>/floating-board/runtime.json (local script paths only)
//   board.ack.json / board.log                          (startup acknowledgement + diagnostics)
//
// The workbench is only one optional module. If it is not configured, the
// board still works and shows an honest "not connected" state.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
  ACTIVE_WINDOW_MS,
  createConversationReader,
  prettyWorkspace,
} from './conversations.js';

export const name = 'dsh-floating-board';
export const inject = ['commands'];

const HERE = path.dirname(fileURLToPath(import.meta.url));
const BOARD_DIR = path.join(HERE, 'runtime', 'board');
const DSH_HOME = process.env.DSH_HOME || path.join(os.homedir(), '.dsh');
const STATE_DIR = path.join(DSH_HOME, 'floating-board');
const DATA_FILE = path.join(STATE_DIR, 'data.json');
const LIVE_FILE = path.join(STATE_DIR, 'live.json');
const RUNTIME_FILE = path.join(STATE_DIR, 'runtime.json');
const ACK_FILE = path.join(STATE_DIR, 'board.ack.json');
const REQUEST_FILE = path.join(STATE_DIR, 'show.request');
const LOG_FILE = path.join(STATE_DIR, 'board.log');
const PROFILE = process.env.DSH_PROFILE || 'desktop';
const DEFAULT_WORKBENCH = '';
export const STALE_MS = 45000;
const ACK_TIMEOUT_MS = 6000;

const conversations = createConversationReader(DSH_HOME, {
  warn: (...args) => warn(...args),
});
let lastLive = null;
let lastLiveAt = 0;
let disposed = false;

function warn(...args) {
  try {
    // eslint-disable-next-line no-console
    console.warn('[dsh-floating-board]', ...args);
  } catch {
    /* best effort */
  }
}

function readJson(file, label = path.basename(file)) {
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (error) {
    if (error && error.code !== 'ENOENT') warn(`读取 ${label} 失败：${error.message}`);
    return null;
  }
  try {
    return JSON.parse(text);
  } catch (error) {
    warn(`解析 ${label} 失败：${error.message}`);
    return null;
  }
}

function statSafe(file, label = '') {
  try {
    return fs.statSync(file);
  } catch (error) {
    if (label && error && error.code !== 'ENOENT') warn(`stat ${label} 失败：${error.message}`);
    return null;
  }
}

function readDir(dir, label = '') {
  try {
    return fs.readdirSync(dir, { withFileTypes: true });
  } catch (error) {
    if (label && error && error.code !== 'ENOENT') warn(`读取目录 ${label} 失败：${error.message}`);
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

function isFresh(generatedAt, now = Date.now()) {
  const t = Date.parse(String(generatedAt || ''));
  return Number.isFinite(t) && now - t <= STALE_MS;
}

function collectSessions() {
  const root = path.join(DSH_HOME, 'sessions');
  const today = startOfToday();
  const weekEdge = today - 6 * 24 * 60 * 60 * 1000;
  const activeEdge = Date.now() - ACTIVE_WINDOW_MS;
  let total = 0;
  let todayCount = 0;
  let weekCount = 0;
  let activeCount = 0;
  const groups = [];

  for (const ws of readDir(root, 'sessions')) {
    if (!ws.isDirectory() || ws.name.startsWith('.') || /self-test/i.test(ws.name)) continue;
    const wsPath = path.join(root, ws.name);
    let latest = 0;
    let sessions = 0;
    for (const entry of readDir(wsPath, ws.name)) {
      if (!entry.isDirectory() || entry.name.startsWith('.')) continue;
      const dirPath = path.join(wsPath, entry.name);
      // 新版目录名可能是纯 UUID；以真实 transcript 文件为准，空目录不计入。
      const transcript = statSafe(path.join(dirPath, 'session.v4.jsonl.zstd'));
      if (!transcript || !transcript.isFile() || transcript.size <= 0) continue;
      sessions += 1;
      total += 1;
      latest = Math.max(latest, transcript.mtimeMs);
      if (transcript.mtimeMs >= today) todayCount += 1;
      if (transcript.mtimeMs >= weekEdge) weekCount += 1;
      if (transcript.mtimeMs >= activeEdge) activeCount += 1;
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
    workspaces_total: groups.length,
    workspaces: groups.slice(0, 6).map((g) => ({
      name: g.name,
      sessions: g.sessions,
      last: g.latest ? new Date(g.latest).toISOString() : null,
    })),
  };
}

function taskStatus(raw) {
  const status = String(raw || 'pending').toLowerCase();
  if (status === 'done' || status === 'completed' || status === 'complete') {
    return { kind: 'done', label: '已完成' };
  }
  if (status === 'running' || status === 'active' || status === 'in_progress') {
    return { kind: 'open', label: '进行中' };
  }
  if (status === 'failed') return { kind: 'closed', label: '失败' };
  if (status === 'cancelled' || status === 'canceled') return { kind: 'closed', label: '已取消' };
  if (status === 'archived') return { kind: 'closed', label: '已归档' };
  return { kind: 'open', label: '待办' };
}

function taskTime(row) {
  const raw = row && (row.updatedAt || row.updated_at || row.finishedAt || row.createdAt || row.created_at || row.time);
  if (typeof raw === 'number' && Number.isFinite(raw)) return raw;
  const parsed = Date.parse(String(raw || ''));
  return Number.isFinite(parsed) ? parsed : 0;
}

function collectTasks() {
  const ledger = readJson(path.join(DSH_HOME, 'task-board', 'ledger-v2.json')) || {};
  const rows = (Array.isArray(ledger.tasks) ? ledger.tasks : Array.isArray(ledger.items) ? ledger.items : [])
    .filter((row) => row && typeof row === 'object');

  let open = 0;
  let done = 0;
  let closed = 0;
  const normalized = rows.map((row) => {
    const state = taskStatus(row.status);
    if (state.kind === 'done') done += 1;
    else if (state.kind === 'closed') closed += 1;
    else open += 1;
    const rawTitle = String(row.title || row.name || row.subject || row.prompt || '未命名任务');
    const title = rawTitle.length > 42 ? `${rawTitle.slice(0, 42)}…` : rawTitle;
    return { name: title, meta: state.label, at: taskTime(row) };
  });

  normalized.sort((a, b) => b.at - a.at);
  return {
    total: rows.length,
    open,
    done,
    closed,
    items: normalized.slice(0, 8).map(({ name: taskName, meta }) => ({ name: taskName, meta })),
  };
}

function collectPlugins() {
  const profilePkg = readJson(path.join(DSH_HOME, 'profiles', PROFILE, 'package.json')) || {};
  const deps = profilePkg.dependencies && typeof profilePkg.dependencies === 'object' ? profilePkg.dependencies : {};
  const names = Object.keys(deps);
  const local = [];
  const official = [];
  const community = [];
  for (const n of names) {
    const spec = String(deps[n]);
    if (/^(link:|file:)/.test(spec) || path.isAbsolute(spec)) local.push(n);
    else if (/^@deepseek-ai\//.test(n)) official.push(n);
    else community.push(n);
  }
  const bundles = Array.isArray(profilePkg.dsh && profilePkg.dsh.profile && profilePkg.dsh.profile.bundles)
    ? profilePkg.dsh.profile.bundles
    : [];
  const order = [...local.sort((a, b) => a.localeCompare(b)), ...official.sort((a, b) => a.localeCompare(b)), ...community.sort((a, b) => a.localeCompare(b))];
  const metaOf = (n) => (local.includes(n) ? '本地' : official.includes(n) ? '官方' : '第三方');
  return {
    total: names.length,
    local: local.length,
    official: official.length,
    community: community.length,
    // 保持字段兼容；"enabled" 实际口径是 profile 里 dsh.profile.bundles 配置项数。
    enabled: bundles.length,
    bundles_count: bundles.length,
    items: order.slice(0, 8).map((n) => ({ name: n, meta: metaOf(n) })),
  };
}

function collectUsage() {
  const usageFile = path.join(DSH_HOME, '.dshw-usage.json');
  const usage = readJson(usageFile) || {};
  const history = usage.history && typeof usage.history === 'object' ? usage.history : {};
  const todayUsage = Number(usage.todayUsage ?? history[dayKey()] ?? 0);
  const balance = Number(usage.lastBalance);
  const st = statSafe(usageFile);
  let updatedAt = usage.updatedAt || usage.updated_at || null;
  if (!updatedAt && st) updatedAt = new Date(st.mtimeMs).toISOString();
  if (typeof updatedAt === 'number') updatedAt = new Date(updatedAt).toISOString();
  return {
    today: Number.isFinite(todayUsage) ? todayUsage : 0,
    balance: Number.isFinite(balance) ? balance : null,
    updated_at: updatedAt || null,
  };
}

function compactWorkbench(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const num = (v, fallback = 0) => {
    const n = Number(v);
    return Number.isFinite(n) ? n : fallback;
  };
  const exam = raw.exam && typeof raw.exam === 'object'
    ? {
        days: Number.isFinite(Number(raw.exam.days)) ? Number(raw.exam.days) : null,
        date: raw.exam.date || null,
      }
    : null;
  const phase = raw.phase && typeof raw.phase === 'object'
    ? {
        id: raw.phase.id || '',
        name: raw.phase.name || '',
        day: num(raw.phase.day),
        total: num(raw.phase.total),
        pct: num(raw.phase.pct),
        next: raw.phase.next && typeof raw.phase.next === 'object'
          ? { name: raw.phase.next.name || '', in_days: num(raw.phase.next.in_days) }
          : null,
      }
    : null;
  const c = raw.checkin && typeof raw.checkin === 'object' ? raw.checkin : {};
  const weeks = Array.isArray(c.weeks)
    ? c.weeks.slice(-2).map((week) => (Array.isArray(week) ? week : []).map((d) => ({
        date: d && d.date,
        level: num(d && d.level, -1),
        minutes: num(d && d.minutes),
      })))
    : [];
  const weakTop = raw.weak_points && Array.isArray(raw.weak_points.top)
    ? raw.weak_points.top.slice(0, 5).map((w) => ({
        name: String((w && w.name) || ''),
        status: String((w && w.status) || ''),
        score: num(w && w.score),
        action: String((w && w.action) || ''),
        rank: num(w && w.rank),
      }))
    : [];
  return {
    generated_at: raw.generated_at || null,
    date: raw.date || null,
    exam,
    phase,
    checkin: {
      streak: num(c.streak),
      done_today: Boolean(c.done_today),
      today_minutes: num(c.today_minutes),
      goal: num(c.goal, 60),
      weeks,
    },
    review: { due: num(raw.review && raw.review.due) },
    wrong: { due: num(raw.wrong && raw.wrong.due) },
    weak_points: { top: weakTop },
  };
}

function resolveWorkbench(config) {
  const configured = String((config && config.workbenchRoot) || process.env.DSH_WORKBENCH || DEFAULT_WORKBENCH || '').trim();
  if (!configured) return { configured: '', tools: '', boardJson: '', dataScript: '', checkinScript: '', cockpit: '' };
  const tools = path.join(configured, '05-工具');
  return {
    configured,
    tools,
    boardJson: path.join(tools, '看板数据.json'),
    dataScript: path.join(tools, '看板数据.py'),
    checkinScript: path.join(tools, '打卡.py'),
    cockpit: path.join(tools, '学习驾驶舱.html'),
  };
}

function collectWorkbench(config) {
  const paths = resolveWorkbench(config);
  if (!paths.tools) {
    return { available: false, configured: false, updated_at: null, data: null };
  }
  const raw = readJson(paths.boardJson, '看板数据.json');
  const st = statSafe(paths.boardJson);
  return {
    available: Boolean(raw && typeof raw === 'object'),
    configured: true,
    updated_at: st ? new Date(st.mtimeMs).toISOString() : null,
    data: compactWorkbench(raw),
  };
}

let lastRuntimeText = '';

function writeRuntimePaths(config) {
  const paths = resolveWorkbench(config);
  const value = {
    tools_dir: paths.tools || '',
    data_script: paths.dataScript || '',
    board_json: paths.boardJson || '',
    checkin_script: paths.checkinScript || '',
    cockpit: paths.cockpit || '',
  };
  // 路径只在配置变化时写盘：避免每 15 秒一次 fsync 拖慢宿主主线程（实测约省 50ms/轮）。
  const text = JSON.stringify(value);
  if (text === lastRuntimeText) return;
  writeJsonAtomic(RUNTIME_FILE, value, false);
  lastRuntimeText = text;
}

function moduleValue(fn) {
  try {
    return fn();
  } catch (error) {
    warn('采集模块失败：', error && error.message);
    return null;
  }
}

function getLive(force = false) {
  const now = Date.now();
  if (!force && lastLive && now - lastLiveAt < 2800) return lastLive;
  const live = conversations.collect();
  lastLive = live;
  lastLiveAt = now;
  return live;
}

function collect(config) {
  const sessions = moduleValue(collectSessions) || {
    total: 0, today: 0, week: 0, active: 0, workspaces_total: 0, workspaces: [],
  };
  const tasks = moduleValue(collectTasks) || { total: 0, open: 0, done: 0, closed: 0, items: [] };
  const plugins = moduleValue(collectPlugins) || {
    total: 0, local: 0, official: 0, community: 0, enabled: 0, bundles_count: 0, items: [],
  };
  const usage = moduleValue(collectUsage) || { today: 0, balance: null, updated_at: null };
  const workbench = moduleValue(() => collectWorkbench(config)) || {
    available: false, configured: false, updated_at: null, data: null,
  };
  const live = getLive();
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
        ? (workbench.data.exam && workbench.data.exam.days != null ? `${workbench.data.exam.days} 天` : '未设考试')
        : '未连接',
    },
    { id: 'tasks', label: '任务', value: `${tasks.open} 待办` },
    { id: 'plugins', label: '插件', value: `${plugins.total}` },
  ];

  return {
    schema: 2,
    generated_at: new Date().toISOString(),
    dsh: { online: true, profile: PROFILE },
    overview: {
      sessions_total: sessions.total,
      sessions_today: sessions.today,
      sessions_week: sessions.week,
      sessions_active: sessions.active,
      workspaces_total: sessions.workspaces_total,
      workspaces: sessions.workspaces,
      tasks_open: tasks.open,
      tasks_done: tasks.done,
      tasks_closed: tasks.closed,
      tasks_total: tasks.total,
      plugins_total: plugins.total,
      plugins_local: plugins.local,
      plugins_official: plugins.official,
      plugins_community: plugins.community,
      plugins_enabled: plugins.enabled,
      usage_today: usage.today,
      balance: usage.balance,
      balance_updated_at: usage.updated_at,
      usage_updated_at: usage.updated_at,
    },
    tasks: { items: tasks.items, open: tasks.open, done: tasks.done, closed: tasks.closed, total: tasks.total },
    plugins: {
      items: plugins.items,
      total: plugins.total,
      local: plugins.local,
      official: plugins.official,
      community: plugins.community,
      enabled: plugins.enabled,
      bundles_count: plugins.bundles_count,
    },
    workbench,
    conversations: live,
    modules,
    diagnostics: {
      last_tick_ms: lastTickMs,
      last_live_ms: lastLiveMs,
      active_window_sec: Math.round(ACTIVE_WINDOW_MS / 1000),
    },
  };
}

function writeJsonAtomic(file, value, pretty = true) {
  try {
    fs.mkdirSync(STATE_DIR, { recursive: true, mode: 0o700 });
    const tmp = `${file}.${process.pid}.tmp`;
    const text = JSON.stringify(value, null, pretty ? 2 : 0);
    const fd = fs.openSync(tmp, 'w');
    try {
      fs.writeFileSync(fd, text, 'utf8');
      try { fs.fsyncSync(fd); } catch { /* best effort */ }
    } finally {
      fs.closeSync(fd);
    }
    // Rename replaces the destination in one step; never delete the live file
    // first, otherwise the WPF board can briefly read a missing file.
    fs.renameSync(tmp, file);
    try { fs.chmodSync(file, 0o600); } catch { /* Windows ACL not mapped */ }
  } catch (error) {
    warn(`写入 ${path.basename(file)} 失败：`, error && error.message);
  }
}

let lastTickMs = 0;
let lastLiveMs = 0;

function publish(config) {
  const started = process.hrtime.bigint();
  writeRuntimePaths(config);
  const data = collect(config);
  lastTickMs = Math.round(Number(process.hrtime.bigint() - started) / 1e6);
  data.diagnostics.last_tick_ms = lastTickMs;
  writeJsonAtomic(DATA_FILE, data);
  if (lastTickMs > 50) warn(`数据泵单轮同步耗时 ${lastTickMs}ms（预算 50ms）`);
  return data;
}

function publishLive() {
  const started = process.hrtime.bigint();
  const live = conversations.collect();
  lastLive = live;
  lastLiveAt = Date.now();
  lastLiveMs = Math.round(Number(process.hrtime.bigint() - started) / 1e6);
  const payload = {
    schema: 2,
    generated_at: new Date().toISOString(),
    mode: live.mode,
    active_count: live.active_count,
    total: live.total,
    items: live.items,
    warnings: live.warnings || [],
    diagnostics: { last_live_ms: lastLiveMs, active_window_sec: Math.round(ACTIVE_WINDOW_MS / 1000) },
  };
  // 每次 tick 都写入最新 generated_at，去重的是内容而不是心跳。
  writeJsonAtomic(LIVE_FILE, payload);
  if (lastLiveMs > 50) warn(`实时对话单轮同步耗时 ${lastLiveMs}ms（预算 50ms）`);
  return payload;
}

function readPublished() {
  return readJson(DATA_FILE);
}

function pidAlive(pid) {
  const n = Number(pid);
  if (!Number.isFinite(n) || n <= 0) return false;
  try {
    process.kill(n, 0);
    return true;
  } catch {
    return false;
  }
}

function sleepSync(ms) {
  try {
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
  } catch {
    const until = Date.now() + ms;
    while (Date.now() < until) { /* fallback */ }
  }
}

function openBoard() {
  if (process.platform !== 'win32') throw new Error('桌面悬浮看板只支持 Windows');
  const vbs = path.join(BOARD_DIR, 'start-board.vbs');
  if (!fs.existsSync(vbs)) throw new Error(`找不到启动器：${vbs}（请重新安装插件）`);
  const existing = readJson(ACK_FILE);
  if (existing && existing.ok && pidAlive(existing.pid)) {
    try {
      fs.writeFileSync(REQUEST_FILE, JSON.stringify({ at: Date.now() }), 'utf8');
    } catch (error) {
      warn('写入展开请求失败：', error && error.message);
    }
    return { ok: true, existing: true, pid: existing.pid, message: '看板已在运行，已请求展开并前置' };
  }

  try { fs.rmSync(ACK_FILE, { force: true }); } catch { /* ignore */ }
  const wscript = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'wscript.exe');
  let spawnError = null;
  const child = spawn(wscript, [vbs], {
    cwd: BOARD_DIR,
    detached: true,
    stdio: 'ignore',
    windowsHide: true,
    env: {
      ...process.env,
      DSH_FLOATING_BOARD_DATA: DATA_FILE,
      DSH_FLOATING_BOARD_STATE: STATE_DIR,
      DSH_FLOATING_BOARD_ACK: ACK_FILE,
      DSH_FLOATING_BOARD_LOG: LOG_FILE,
    },
  });
  child.on('error', (error) => { spawnError = error; });
  child.unref();

  const deadline = Date.now() + ACK_TIMEOUT_MS;
  let ack = null;
  while (Date.now() < deadline) {
    if (spawnError) break;
    ack = readJson(ACK_FILE);
    if (ack && (ack.ok || ack.error)) break;
    sleepSync(120);
  }
  if (spawnError) {
    throw new Error(`启动器进程失败：${spawnError.message}；日志：${LOG_FILE}`);
  }
  if (!ack || ack.error || !ack.ok) {
    const reason = ack && ack.error ? ack.error : '等待看板启动确认超时（6 秒）';
    throw new Error(`${reason}；请查看日志：${LOG_FILE}`);
  }
  if (!pidAlive(ack.pid)) {
    throw new Error(`看板进程已退出（pid ${ack.pid}）；请查看日志：${LOG_FILE}`);
  }
  return {
    ok: true,
    pid: ack.pid,
    log: LOG_FILE,
    message: '已打开 DSH 桌面悬浮看板',
  };
}

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
      'x-content-type-options': 'nosniff',
    },
  });
}

function requestAllowed(request, requireToken) {
  try {
    const headers = request.headers;
    if (requireToken !== false && headers.get('x-dsh-floating-board') !== '1') return false;
    const site = String(headers.get('sec-fetch-site') || '').toLowerCase();
    if (site === 'cross-site') return false;
    const origin = headers.get('origin');
    if (origin) {
      const o = new URL(origin);
      const target = new URL(request.url);
      if ((o.protocol === 'http:' || o.protocol === 'https:') && o.host !== target.host) return false;
    }
    return true;
  } catch {
    return false;
  }
}

function minimalStatus(data) {
  const now = Date.now();
  const live = lastLive || readJson(LIVE_FILE) || data.conversations || { mode: 'empty', active_count: 0, total: 0, items: [] };
  const generatedAt = data.generated_at || null;
  return {
    generated_at: generatedAt,
    fresh: isFresh(generatedAt, now),
    stale_after_ms: STALE_MS,
    dsh: {
      online: Boolean(data.dsh && data.dsh.online),
      profile: (data.dsh && data.dsh.profile) || PROFILE,
    },
    overview: {
      sessions_today: data.overview ? data.overview.sessions_today : 0,
      tasks_open: data.overview ? data.overview.tasks_open : 0,
      plugins_total: data.overview ? data.overview.plugins_total : 0,
    },
    conversations: {
      mode: live.mode || 'empty',
      active_count: Number(live.active_count) || 0,
      total: Number(live.total) || 0,
      items: (Array.isArray(live.items) ? live.items : []).slice(0, 3).map((item) => ({
        title: item.title || '',
        status: item.status || '',
        status_label: item.status_label || '',
        updated_at: item.updated_at || null,
      })),
    },
    workbench: {
      available: Boolean(data.workbench && data.workbench.available),
      exam: data.workbench && data.workbench.data ? (data.workbench.data.exam || null) : null,
    },
  };
}

function publishOffline() {
  const now = new Date().toISOString();
  const data = readJson(DATA_FILE);
  if (data) {
    data.dsh = { ...(data.dsh || {}), online: false, offline_at: now };
    // 关闭后不把消息正文、工作台明细和余额无限期留在磁盘上，只保留最小离线快照。
    data.conversations = {
      generated_at: data.generated_at || now,
      mode: 'offline',
      active_count: 0,
      total: 0,
      items: [],
      warnings: [],
    };
    if (data.workbench) {
      data.workbench = { ...data.workbench, available: false, data: null, updated_at: data.workbench.updated_at || null };
    }
    if (data.overview) {
      data.overview.balance = null;
      data.overview.usage_today = 0;
    }
    writeJsonAtomic(DATA_FILE, data);
  }
  const live = readJson(LIVE_FILE);
  writeJsonAtomic(LIVE_FILE, {
    schema: 2,
    generated_at: (live && live.generated_at) || now,
    offline_at: now,
    mode: 'offline',
    active_count: 0,
    total: 0,
    items: [],
    warnings: [],
  });
}

export const testing = {
  collect,
  publish,
  publishLive,
  minimalStatus,
  publishOffline,
  compactWorkbenchData: compactWorkbench,
  collectSessions,
  collectTasks,
  collectPlugins,
  collectUsage,
};

export function apply(ctx, config) {
  const cfg = config || {};
  const stopFns = [];

  const stopPumps = () => {
    if (disposed) return;
    disposed = true;
    for (const stop of stopFns) {
      try { stop(); } catch { /* ignore */ }
    }
    publishOffline();
  };
  try {
    ctx.effect(() => {
      const tick = () => {
        if (disposed) return;
        try {
          publishLive();
        } catch (error) {
          warn('刷新实时对话失败：', error && error.message);
        }
      };
      tick();
      const timer = setInterval(tick, 3000);
      stopFns.push(() => clearInterval(timer));
      return () => clearInterval(timer);
    }, 'dsh-floating-board: conversation pump');
  } catch (error) {
    warn('启动实时对话泵失败：', error && error.message);
  }

  try {
    ctx.effect(() => {
      const tick = () => {
        if (disposed) return;
        try {
          publish(cfg);
        } catch (error) {
          warn('刷新 DSH 数据失败：', error && error.message);
        }
      };
      tick();
      const timer = setInterval(tick, 15000);
      stopFns.push(() => clearInterval(timer));
      return () => clearInterval(timer);
    }, 'dsh-floating-board: data pump');
  } catch (error) {
    warn('启动数据泵失败：', error && error.message);
  }

  try {
    ctx.effect(() => () => stopPumps(), 'dsh-floating-board: offline marker');
  } catch (error) {
    warn('注册离线标记失败：', error && error.message);
  }

  // Slash command in DSH. `/deskboard` is the primary name: `/board` is a
  // suffix of the unrelated `/univer-board` command, so autocomplete steals it.
  const commandHandler = () => {
    try {
      const result = openBoard();
      return { kind: 'success', text: result.message || '已打开 DSH 桌面悬浮看板' };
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

  // Host routes used by the right-sidebar panel. Handler-level origin/header
  // checks make cross-site simple POST/GET fail even if the transport does not
  // enforce same-origin by itself.
  try {
    ctx.inject(['connection'], (c) => {
      c.effect(() => {
        const disposeStatus = c.connection.fetch.register({
          path: '/api/dsh-floating-board/status',
          methods: ['GET'],
          requestBody: 'buffered',
          fetch: (request) => {
            if (!requestAllowed(request, false)) return jsonResponse({ error: 'forbidden' }, 403);
            const data = readPublished() || publish(cfg);
            return jsonResponse(minimalStatus(data));
          },
        });
        const disposeOpen = c.connection.fetch.register({
          path: '/api/dsh-floating-board/open',
          methods: ['POST'],
          requestBody: 'buffered',
          fetch: (request) => {
            if (!requestAllowed(request, true)) return jsonResponse({ ok: false, error: 'forbidden' }, 403);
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
          fetch: (request) => {
            if (!requestAllowed(request, true)) return jsonResponse({ ok: false, error: 'forbidden' }, 403);
            try {
              return jsonResponse({ ok: true, data: minimalStatus(publish(cfg)) });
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
    try {
      ctx.effect(() => {
        const timer = setTimeout(() => {
          try {
            openBoard();
          } catch (error) {
            warn('自动打开看板失败：', error && error.message);
          }
        }, 2500);
        if (typeof timer.unref === 'function') timer.unref();
        return () => clearTimeout(timer);
      }, 'dsh-floating-board: auto open');
    } catch (error) {
      warn('注册自动打开失败：', error && error.message);
    }
  }
}