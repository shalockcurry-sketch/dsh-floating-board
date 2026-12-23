// Read DSH session transcripts without blocking the board.
//
// A session file is a sequence of concatenated zstd frames, each frame holding
// one or more JSONL records. zstdDecompressSync only decodes the first frame,
// so frames are walked using the zstd frame/block header layout and decoded one
// at a time. The board only needs the newest messages, so each refresh reads
// the last 512 KB and merges records by `seq`; the merge makes repeated tail
// reads idempotent.

import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';

const ZSTD_MAGIC = Buffer.from([0x28, 0xb5, 0x2f, 0xfd]);
const TAIL_BYTES = 512 * 1024;
const FIRST_TAIL_BYTES = 96 * 1024;
const HEAD_BYTES = 128 * 1024;
const MAX_CACHE_MESSAGES = 120;
const MAX_CACHE_FILES = 200;
const MAX_ITEMS = 3;
const MAX_MESSAGES = 3;

// One window shared with the overview counters in index.js.
export const ACTIVE_WINDOW_MS = 15 * 60 * 1000;
// An unmatched turn/start older than this is treated as an interrupted turn.
export const RUNNING_STALE_MS = ACTIVE_WINDOW_MS;
const RECENT_WINDOW_MS = 30 * 24 * 60 * 60 * 1000;
const SCAN_CACHE_MS = 1200;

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

function decodeEscaped(raw) {
  // DSH encodes a literal '-' as ~002d and non-ASCII as ~xxxx; path separators
  // stay as literal '-'. Protect encoded hyphens while replacing separators so
  // "my-project" does not collapse to "project".
  let s = String(raw || '');
  s = s.replace(/^--/, '').replace(/--$/, '');
  s = s.replace(/~002d/gi, '\u0000');
  s = s.replace(/~([0-9a-fA-F]{4})/g, (_, hex) => String.fromCharCode(parseInt(hex, 16)));
  s = s.replace(/~([0-9a-fA-F]{2})/g, (_, hex) => String.fromCharCode(parseInt(hex, 16)));
  s = s.replace(/-/g, '\\').replace(/\u0000/g, '-');
  return s;
}

export function prettyWorkspace(raw) {
  const s = decodeEscaped(raw);
  const parts = s.split(/[\\/]/).filter(Boolean);
  return parts.length ? parts[parts.length - 1] : raw;
}

// Return the end offset of a valid zstd frame starting at `start`, or -1.
function zstdFrameEnd(buf, start) {
  if (start + 5 > buf.length) return -1;
  if (!buf.subarray(start, start + 4).equals(ZSTD_MAGIC)) return -1;
  const fhd = buf[start + 4];
  // Reserved bit must be zero; magic numbers are only valid frame starts.
  if (fhd & 0x08) return -1;
  const singleSegment = (fhd >> 5) & 1;
  const fcsFlag = (fhd >> 6) & 3;
  const dictFlag = fhd & 3;
  const hasChecksum = Boolean((fhd >> 2) & 1);
  let pos = start + 5;
  if (!singleSegment) pos += 1; // window descriptor
  pos += [0, 1, 2, 4][dictFlag];
  pos += fcsFlag === 0 ? (singleSegment ? 1 : 0) : [0, 2, 4, 8][fcsFlag];
  if (pos > buf.length) return -1;
  for (let guard = 0; guard < 1_000_000; guard += 1) {
    if (pos + 3 > buf.length) return -1;
    const head = buf[pos] | (buf[pos + 1] << 8) | (buf[pos + 2] << 16);
    pos += 3;
    const last = head & 1;
    const type = (head >> 1) & 3;
    const size = head >> 3;
    if (type === 3) return -1; // reserved block type
    if (type === 0 || type === 2) pos += size;
    else if (type === 1) pos += 1; // RLE block: one byte payload
    if (pos > buf.length) return -1;
    if (last) break;
  }
  if (hasChecksum) pos += 4;
  if (pos > buf.length) return -1;
  return pos;
}

function splitFrames(buf) {
  const frames = [];
  let cursor = 0;
  let guard = 0;
  while (cursor < buf.length && guard < 100_000) {
    guard += 1;
    const magic = buf.indexOf(ZSTD_MAGIC, cursor);
    if (magic === -1) break;
    const end = zstdFrameEnd(buf, magic);
    if (end === -1) {
      cursor = magic + 1;
      continue;
    }
    frames.push(buf.subarray(magic, end));
    cursor = end;
  }
  return frames;
}

function decodeRecords(buf) {
  const records = [];
  if (typeof zlib.zstdDecompressSync !== 'function') return records;
  for (const frame of splitFrames(buf)) {
    let text;
    try {
      text = zlib.zstdDecompressSync(frame).toString('utf8');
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

function readRange(file, size, length, fromEnd) {
  const len = Math.min(size, length);
  if (len <= 0) return Buffer.alloc(0);
  const buf = Buffer.alloc(len);
  let fd;
  try {
    fd = fs.openSync(file, 'r');
    fs.readSync(fd, buf, 0, len, fromEnd ? size - len : 0);
    return buf;
  } catch {
    return null;
  } finally {
    if (fd !== undefined) {
      try { fs.closeSync(fd); } catch { /* ignore */ }
    }
  }
}

function readSessionHeader(file, size) {
  const buf = readRange(file, size, HEAD_BYTES, false);
  if (!buf || !buf.length || typeof zlib.zstdDecompressSync !== 'function') return {};
  let header = null;
  for (const frame of splitFrames(buf)) {
    try {
      const text = zlib.zstdDecompressSync(frame).toString('utf8');
      for (const line of text.split(/\r?\n/)) {
        if (!line.trim()) continue;
        const record = JSON.parse(line);
        if (record && record.type === 'session') { header = record; break; }
      }
    } catch { /* keep looking */ }
    if (header) break;
  }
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

export function createConversationReader(dshHome, options = {}) {
  const root = path.join(dshHome, 'sessions');
  const warn = typeof options.warn === 'function' ? options.warn : () => {};
  const cache = new Map();
  let scanCache = { at: 0, files: [] };
  let zstdWarned = false;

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

    if (st.size !== state.size || st.mtimeMs !== state.mtimeMs) {
      if (typeof zlib.zstdDecompressSync !== 'function') {
        if (!zstdWarned) {
          zstdWarned = true;
          warn('当前 Node 不支持 zstd（需要 Node 22.15+），无法解析会话 transcript');
        }
        return state;
      }
      const readTail = (limit) => readRange(file, st.size, Math.min(st.size, limit), true);
      let buf = readTail(initial ? FIRST_TAIL_BYTES : TAIL_BYTES);
      if (buf === null) {
        // A transient read failure must not advance size/mtime, otherwise the
        // skipped bytes would never be parsed on the next attempt.
        warn(`读取会话失败，稍后重试：${path.basename(path.dirname(file))}`);
        return state;
      }
      let records = decodeRecords(buf);
      let useful = records.some((r) => r && (r.type === 'user/message' || r.type === 'assistant/message' || r.type === 'turn/start' || r.type === 'turn/end' || r.type === 'session/title'));
      if (initial && !useful && st.size > FIRST_TAIL_BYTES) {
        // Cold-start fast path: 96 KB covers the newest frames for most
        // sessions; only very large trailing tool payloads pay for 512 KB.
        buf = readTail(TAIL_BYTES);
        if (buf !== null) records = decodeRecords(buf);
      }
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

  function listFiles(now = Date.now()) {
    if (now - scanCache.at < SCAN_CACHE_MS && scanCache.files.length >= 0) {
      return scanCache.files;
    }
    const files = [];
    for (const ws of readDir(root)) {
      if (!ws.isDirectory() || ws.name.startsWith('.')) continue;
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
    scanCache = { at: now, files };

    // Evict deleted sessions and cap the cache so it cannot grow forever.
    const alive = new Set(files.map((f) => f.file));
    for (const key of cache.keys()) {
      if (!alive.has(key)) cache.delete(key);
    }
    if (cache.size > MAX_CACHE_FILES) {
      for (const key of cache.keys()) {
        if (cache.size <= MAX_CACHE_FILES) break;
        cache.delete(key);
      }
    }
    return files;
  }

  function selectMessages(messages) {
    if (!messages.length) return [];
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
      for (let index = messages.length - 1; index >= 0 && added < MAX_MESSAGES; index -= 1) {
        if (messages[index].role === 'assistant') {
          picked.add(index);
          added += 1;
        }
      }
    }

    return [...picked]
      .sort((a, b) => a - b)
      .map((index) => messages[index])
      .slice(-MAX_MESSAGES);
  }

  function toItem(file, rawWorkspace, st, state, now) {
    const updated = Math.max(st.mtimeMs, state.lastTime || 0);
    const age = Math.max(0, Math.floor((now - updated) / 1000));
    const unmatchedTurn = Boolean(state.running);
    const interrupted = unmatchedTurn && age * 1000 > RUNNING_STALE_MS;
    const running = unmatchedTurn && !interrupted;
    const active = running || age * 1000 <= ACTIVE_WINDOW_MS;
    let status = 'recent';
    let statusLabel = '最近';
    if (running) {
      status = 'running';
      statusLabel = '进行中';
    } else if (interrupted) {
      status = 'interrupted';
      statusLabel = '可能中断';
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
      title,
      status,
      status_label: statusLabel,
      running,
      interrupted,
      active,
      updated_at: new Date(updated).toISOString(),
      messages,
      last_role: last ? last.role : '',
    };
  }

  function hasContent(state) {
    return Boolean(state.messages.length || state.title);
  }

  function collect() {
    const now = Date.now();
    const warnings = [];
    if (typeof zlib.zstdDecompressSync !== 'function') {
      warnings.push('当前 Node 不支持 zstd（需要 Node 22.15+），无法读取会话内容');
    }
    const allFiles = listFiles(now);
    const files = allFiles.filter((f) => !/self-test/i.test(f.workspace));

    // “活跃”只认有内容的会话；空会话既不能占展示名额，也不能把页面切到
    // active 模式。候选不设 4 个的硬上限，active_count 统计全部真实活跃数。
    const activeItems = [];
    for (const f of files) {
      if (now - f.mtimeMs > ACTIVE_WINDOW_MS) continue;
      const state = readConversation(f.file, f.workspace, { size: f.size, mtimeMs: f.mtimeMs });
      if (!hasContent(state)) continue;
      activeItems.push(toItem(f.file, f.workspace, f, state, now));
    }
    activeItems.sort((a, b) => {
      if (a.running !== b.running) return a.running ? -1 : 1;
      return new Date(b.updated_at).getTime() - new Date(a.updated_at).getTime();
    });

    let mode = activeItems.length ? 'active' : 'recent';
    let items = activeItems.slice(0, MAX_ITEMS);
    const activeCount = activeItems.length;

    if (!items.length) {
      const recent = files.filter((f) => now - f.mtimeMs <= RECENT_WINDOW_MS);
      const candidates = recent.length ? recent : files;
      for (const f of candidates) {
        if (items.length >= MAX_ITEMS) break;
        const state = readConversation(f.file, f.workspace, { size: f.size, mtimeMs: f.mtimeMs });
        if (!hasContent(state)) continue;
        items.push(toItem(f.file, f.workspace, f, state, now));
      }
      mode = items.length ? 'recent' : 'empty';
    }

    items.sort((a, b) => {
      if (a.running !== b.running) return a.running ? -1 : 1;
      return new Date(b.updated_at).getTime() - new Date(a.updated_at).getTime();
    });
    items = items.slice(0, MAX_ITEMS);

    return {
      generated_at: new Date(now).toISOString(),
      mode,
      active_count: activeCount,
      total: files.length,
      items,
      warnings,
    };
  }

  return { collect, readConversation, listFiles };
}

export const testing = { zstdFrameEnd, splitFrames, decodeRecords, prettyWorkspace };