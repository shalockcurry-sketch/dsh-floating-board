// Read DSH session transcripts without blocking the board.
//
// A session file is a sequence of concatenated zstd frames, each frame holding
// one or more JSONL records. zstdDecompressSync only decodes the first frame,
// so the frame magic is scanned and each frame is decoded on its own.
//
// Reading the whole 2.7 MB transcript every 3 seconds is wasteful. The board
// only needs the newest messages, so each refresh reads the last 512 KB and
// merges records by `seq`. The merge makes repeated tail reads idempotent.

import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';

const ZSTD_MAGIC = Buffer.from([0x28, 0xb5, 0x2f, 0xfd]);
const TAIL_BYTES = 512 * 1024;
const INITIAL_BYTES = 8 * 1024 * 1024;
const HEAD_BYTES = 512 * 1024;
const MAX_CACHE_MESSAGES = 400;
const LIVE_WINDOW_MS = 15 * 60 * 1000;
const RECENT_WINDOW_MS = 30 * 24 * 60 * 60 * 1000;
const MAX_ITEMS = 3;

function readDir(dir) {
  try {
    return fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return [];
  }
}

function statSafe(file) {
  try {
    return fs.statSync(file);
  } catch {
    return null;
  }
}

export function prettyWorkspace(raw) {
  let s = String(raw || '');
  s = s.replace(/^--/, '').replace(/--$/, '');
  s = s.replace(/~([0-9a-fA-F]{4})/g, (_, hex) => String.fromCharCode(parseInt(hex, 16)));
  s = s.replace(/~([0-9a-fA-F]{2})/g, (_, hex) => String.fromCharCode(parseInt(hex, 16)));
  s = s.replace(/-/g, '\\');
  const parts = s.split(/[\\/]/).filter(Boolean);
  return parts.length ? parts[parts.length - 1] : raw;
}

function decodeRecords(buf) {
  const offsets = [];
  let cursor = 0;
  while ((cursor = buf.indexOf(ZSTD_MAGIC, cursor)) !== -1) {
    offsets.push(cursor);
    cursor += ZSTD_MAGIC.length;
  }
  const records = [];
  for (let i = 0; i < offsets.length; i += 1) {
    const start = offsets[i];
    const end = i + 1 < offsets.length ? offsets[i + 1] : buf.length;
    if (end - start < 8) continue;
    let text;
    try {
      text = zlib.zstdDecompressSync(buf.subarray(start, end)).toString('utf8');
    } catch {
      continue;
    }
    for (const line of text.split(/\r?\n/)) {
      if (!line.trim()) continue;
      try {
        const record = JSON.parse(line);
        if (record && typeof record === 'object') records.push(record);
      } catch {
        /* partial or malformed line */
      }
    }
  }
  return records;
}

function readSlice(file, size, length) {
  const len = Math.min(size, length);
  if (len <= 0) return Buffer.alloc(0);
  const buf = Buffer.alloc(len);
  let fd;
  try {
    fd = fs.openSync(file, 'r');
    fs.readSync(fd, buf, 0, len, size - len);
    return buf;
  } catch {
    return Buffer.alloc(0);
  } finally {
    if (fd !== undefined) {
      try { fs.closeSync(fd); } catch { /* ignore */ }
    }
  }
}

function readLeading(file, size, length) {
  const len = Math.min(size, length);
  if (len <= 0) return Buffer.alloc(0);
  const buf = Buffer.alloc(len);
  let fd;
  try {
    fd = fs.openSync(file, 'r');
    fs.readSync(fd, buf, 0, len, 0);
    return buf;
  } catch {
    return Buffer.alloc(0);
  } finally {
    if (fd !== undefined) {
      try { fs.closeSync(fd); } catch { /* ignore */ }
    }
  }
}

function readSessionHeader(file, size) {
  const buf = readLeading(file, size, HEAD_BYTES);
  if (!buf.length) return {};
  const records = decodeRecords(buf);
  const header = records.find((r) => r.type === 'session');
  if (!header) return {};
  return {
    cwd: typeof header.cwd === 'string' ? header.cwd : '',
    sessionId: typeof header.id === 'string' ? header.id : '',
  };
}

function contentText(content) {
  if (typeof content === 'string') return content;
  if (!Array.isArray(content)) return '';
  return content
    .filter((block) => block && block.type === 'text' && typeof block.text === 'string')
    .map((block) => block.text)
    .join('\n');
}

function cleanText(value) {
  let text = String(value || '').replace(/\r/g, '');
  text = text.replace(/<system-reminder>[\s\S]*?<\/system-reminder>/gi, '').trim();
  if (!text) return '';
  if (/^Current runtime context/i.test(text)) return '';
  if (/^Time sampled while preparing/i.test(text)) return '';
  if (/^\[meow-memory/i.test(text)) return '';
  if (/^<system-reminder>/i.test(text)) return '';
  text = text.replace(/\n{3,}/g, '\n\n').trim();
  if (text.length > 360) text = `${text.slice(0, 360).trimEnd()}…`;
  return text;
}

function messageRecord(record) {
  const data = record.data || {};
  if (record.type === 'user/message') {
    const kind = data.source && data.source.kind;
    if (kind && kind !== 'user') return null;
    const text = cleanText(contentText(data.content));
    return text ? { role: 'user', text } : null;
  }
  if (record.type === 'assistant/message') {
    const msg = data.message || {};
    const text = cleanText(contentText(msg.content));
    return text ? { role: 'assistant', text } : null;
  }
  return null;
}

function workspaceFrom(cwd, rawWorkspace) {
  if (cwd) {
    const base = path.basename(String(cwd).replace(/[\\/]+$/, ''));
    if (base) return base;
  }
  return prettyWorkspace(rawWorkspace);
}

function titleFallback(state, file) {
  const firstUser = state.messages.find((m) => m.role === 'user');
  if (firstUser) {
    const oneLine = firstUser.text.replace(/\s+/g, ' ').trim();
    if (oneLine) return oneLine.length > 30 ? `${oneLine.slice(0, 30)}…` : oneLine;
  }
  const id = path.basename(path.dirname(file));
  return id.replace(/^session-/, '').slice(0, 8) || 'DSH 对话';
}

function timeLabel(iso) {
  try {
    const d = new Date(iso);
    return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
  } catch {
    return '';
  }
}

export function createConversationReader(dshHome) {
  const root = path.join(dshHome, 'sessions');
  const cache = new Map();

  function readConversation(file, rawWorkspace, st) {
    let state = cache.get(file);
    let initial = false;
    if (!state || st.size < state.size) {
      const header = readSessionHeader(file, st.size);
      state = {
        size: 0,
        mtimeMs: 0,
        title: '',
        cwd: header.cwd || '',
        sessionId: header.sessionId || '',
        messages: [],
        running: false,
        lastStart: 0,
        lastEnd: 0,
        lastSeq: 0,
        lastTime: 0,
      };
      cache.set(file, state);
      initial = true;
    }

    // The first read needs the whole transcript (or a generous prefix) so the
    // board can show the user's prompt, not just the latest assistant status.
    // Later reads only parse the tail and merge by seq.
    if (st.size !== state.size || st.mtimeMs !== state.mtimeMs) {
      const tail = readSlice(file, st.size, initial ? Math.min(st.size, INITIAL_BYTES) : TAIL_BYTES);
      const records = decodeRecords(tail);
      const bySeq = new Map(state.messages.map((m) => [m.seq, m]));

      for (const record of records) {
        const seq = Number(record.seq) || 0;
        if (seq > state.lastSeq) state.lastSeq = seq;
        if (record.type === 'session') {
          if (typeof record.cwd === 'string') state.cwd = record.cwd;
          if (typeof record.id === 'string') state.sessionId = record.id;
        } else if (record.type === 'session/title' && record.data && record.data.title) {
          state.title = String(record.data.title);
        } else if (record.type === 'turn/start') {
          state.lastStart = Math.max(state.lastStart, seq);
        } else if (record.type === 'turn/end') {
          state.lastEnd = Math.max(state.lastEnd, seq);
        } else {
          const message = messageRecord(record);
          if (message && seq > 0) {
            const at = record.time ? new Date(record.time).toISOString() : new Date(st.mtimeMs).toISOString();
            bySeq.set(seq, { seq, role: message.role, text: message.text, at });
            state.lastTime = Math.max(state.lastTime, Number(record.time) || 0);
          }
        }
      }

      state.messages = [...bySeq.values()]
        .sort((a, b) => a.seq - b.seq)
        .slice(-MAX_CACHE_MESSAGES);
      state.running = state.lastStart > state.lastEnd;
      state.size = st.size;
      state.mtimeMs = st.mtimeMs;
    }

    return state;
  }

  function listFiles() {
    const files = [];
    for (const ws of readDir(root)) {
      if (!ws.isDirectory()) continue;
      const wsPath = path.join(root, ws.name);
      for (const entry of readDir(wsPath)) {
        // 新版 DSH 的会话目录可能是纯 UUID，不一定以 session- 开头，只按文件是否存在来筛选。
        if (!entry.isDirectory() || entry.name.startsWith('.')) continue;
        const file = path.join(wsPath, entry.name, 'session.v4.jsonl.zstd');
        const st = statSafe(file);
        if (!st || !st.isFile() || st.size <= 0) continue;
        files.push({ file, workspace: ws.name, size: st.size, mtimeMs: st.mtimeMs });
      }
    }
    files.sort((a, b) => b.mtimeMs - a.mtimeMs);
    return files;
  }

  function selectMessages(messages) {
    if (!messages.length) return [];

    // A single DSH turn can contain many assistant status messages, so "last
    // 8" can otherwise hide the user's prompt. Build a small five-message
    // window: previous prompt/answer, current prompt, and the newest answers.
    const userIndexes = [];
    messages.forEach((message, index) => {
      if (message.role === 'user') userIndexes.push(index);
    });
    const picked = new Set();
    const lastAssistantBetween = (from, to) => {
      for (let index = to - 1; index > from; index -= 1) {
        if (messages[index].role === 'assistant') return index;
      }
      return -1;
    };

    const lastUser = userIndexes.length ? userIndexes[userIndexes.length - 1] : -1;
    const prevUser = userIndexes.length > 1 ? userIndexes[userIndexes.length - 2] : -1;
    if (prevUser >= 0) {
      picked.add(prevUser);
      const prevAssistant = lastAssistantBetween(prevUser, lastUser);
      if (prevAssistant >= 0) picked.add(prevAssistant);
    }
    if (lastUser >= 0) {
      picked.add(lastUser);
      let added = 0;
      for (let index = messages.length - 1; index > lastUser && added < 2; index -= 1) {
        if (messages[index].role === 'assistant') {
          picked.add(index);
          added += 1;
        }
      }
      if (added === 0) {
        const previousAnswer = lastAssistantBetween(-1, lastUser);
        if (previousAnswer >= 0) picked.add(previousAnswer);
      }
    } else {
      let added = 0;
      for (let index = messages.length - 1; index >= 0 && added < 4; index -= 1) {
        if (messages[index].role === 'assistant') {
          picked.add(index);
          added += 1;
        }
      }
    }

    return [...picked]
      .sort((a, b) => a - b)
      .map((index) => messages[index])
      .slice(-5);
  }

  function toItem(file, rawWorkspace, st, state, now) {
    const updated = Math.max(st.mtimeMs, state.lastTime || 0);
    const age = Math.max(0, Math.floor((now - updated) / 1000));
    const running = Boolean(state.running);
    const active = running || age <= LIVE_WINDOW_MS / 1000;
    let status = 'recent';
    let statusLabel = '最近';
    if (running) {
      status = 'running';
      statusLabel = '进行中';
    } else if (age <= 120) {
      status = 'just';
      statusLabel = '刚刚';
    } else if (active) {
      status = 'live';
      statusLabel = age < 3600 ? `${Math.max(1, Math.floor(age / 60))} 分钟前` : `${Math.floor(age / 3600)} 小时前`;
    }

    const title = state.title || titleFallback(state, file);
    const messages = selectMessages(state.messages).map((m) => ({
      role: m.role,
      text: m.text,
      at: m.at,
      time: timeLabel(m.at),
    }));
    const last = messages[messages.length - 1] || null;

    return {
      id: state.sessionId || path.basename(path.dirname(file)),
      session: path.basename(path.dirname(file)),
      workspace: workspaceFrom(state.cwd, rawWorkspace),
      cwd: state.cwd || '',
      title,
      status,
      status_label: statusLabel,
      running,
      active,
      updated_at: new Date(updated).toISOString(),
      messages,
      last_role: last ? last.role : '',
      last_text: last ? last.text : '',
    };
  }

  function collect() {
    const now = Date.now();
    const files = listFiles().filter((f) => !/self-test/i.test(f.workspace));
    const activeFiles = files.filter((f) => now - f.mtimeMs <= LIVE_WINDOW_MS);
    let mode = activeFiles.length ? 'active' : 'recent';

    const collectFrom = (candidates, limit) => {
      const out = [];
      for (const f of candidates) {
        if (out.length >= limit) break;
        const state = readConversation(f.file, f.workspace, { size: f.size, mtimeMs: f.mtimeMs });
        // 只有会话头的空会话跳过，不占用名额。
        if (!state.messages.length && !state.title) continue;
        out.push(toItem(f.file, f.workspace, f, state, now));
      }
      return out;
    };

    let items = mode === 'active' ? collectFrom(activeFiles.slice(0, 4), 4) : [];

    // An active directory can exist before its first message (a fresh session
    // header). Do not show an empty live page when there are real recent chats.
    if (!items.length) {
      mode = 'recent';
      const recent = files.filter((f) => now - f.mtimeMs <= RECENT_WINDOW_MS);
      // 最近 30 天没有新会话时仍给出最近的几个，页面不至于空着。
      items = collectFrom(recent.length ? recent : files, MAX_ITEMS);
    }

    items.sort((a, b) => {
      if (a.running !== b.running) return a.running ? -1 : 1;
      return new Date(b.updated_at).getTime() - new Date(a.updated_at).getTime();
    });
    items = items.slice(0, MAX_ITEMS);

    return {
      generated_at: new Date(now).toISOString(),
      mode: items.length ? mode : 'empty',
      active_count: mode === 'active' ? items.filter((item) => item.active).length : 0,
      total: files.length,
      items,
    };
  }

  return { collect, readConversation, listFiles };
}
