// Tests for public status shape, offline cleanup and workbench compaction.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

async function loadWithHome(home) {
  process.env.DSH_HOME = home;
  const url = pathToFileURL(path.resolve('index.js')).href + `?test=${Date.now()}-${Math.random()}`;
  return import(url);
}

test('minimalStatus strips transcript text, cwd and host details', async () => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-board-index-'));
  try {
    const state = path.join(home, 'floating-board');
    fs.mkdirSync(state, { recursive: true });
    const now = new Date().toISOString();
    const data = {
      schema: 2,
      generated_at: now,
      dsh: { online: true, profile: 'desktop', home: 'C:\\Users\\secret', pid: 1234 },
      overview: { sessions_today: 2, tasks_open: 1, plugins_total: 7, balance: 5.77, workspaces_total: 9 },
      conversations: { generated_at: now, mode: 'active', active_count: 1, total: 4, items: [] },
      workbench: { available: true, configured: true, updated_at: now, data: { exam: { days: 10, date: '2027-01-01' }, secret: 'do-not-leak' } },
    };
    fs.writeFileSync(path.join(state, 'data.json'), JSON.stringify(data), 'utf8');
    fs.writeFileSync(path.join(state, 'live.json'), JSON.stringify({
      schema: 2,
      generated_at: now,
      mode: 'active',
      active_count: 1,
      total: 4,
      items: [{
        id: 's1',
        session: 'session-s1',
        workspace: 'C:\\Users\\secret\\project',
        title: 'Demo chat',
        status: 'running',
        status_label: '进行中',
        updated_at: now,
        messages: [{ role: 'user', text: 'private transcript text' }],
      }],
    }), 'utf8');
    const mod = await loadWithHome(home);
    const status = mod.testing.minimalStatus(data);
    const serialized = JSON.stringify(status);
    assert.ok(!serialized.includes('private transcript text'));
    assert.ok(!serialized.includes('secret'));
    assert.ok(!serialized.includes('1234'));
    assert.equal(status.dsh.online, true);
    assert.equal(status.conversations.active_count, 1);
    assert.deepEqual(Object.keys(status.conversations.items[0]).sort(), ['status', 'status_label', 'title', 'updated_at']);
    assert.equal(status.workbench.available, true);
    assert.deepEqual(status.workbench.exam, { days: 10, date: '2027-01-01' });
  } finally {
    fs.rmSync(home, { recursive: true, force: true });
  }
});

test('publishOffline marks offline and removes message/workbench/balance data', async () => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-board-offline-'));
  try {
    const state = path.join(home, 'floating-board');
    fs.mkdirSync(state, { recursive: true });
    const now = new Date().toISOString();
    fs.writeFileSync(path.join(state, 'data.json'), JSON.stringify({
      schema: 2,
      generated_at: now,
      dsh: { online: true, profile: 'desktop' },
      overview: { balance: 99.5, usage_today: 3.2, sessions_total: 5 },
      conversations: { mode: 'active', active_count: 2, total: 5, items: [{ title: 'private', messages: [{ text: 'private' }] }] },
      workbench: { available: true, configured: true, updated_at: now, data: { exam: { days: 3, date: '2027-01-01' }, checkin: { today_minutes: 30 } } },
    }), 'utf8');
    fs.writeFileSync(path.join(state, 'live.json'), JSON.stringify({
      schema: 2, generated_at: now, mode: 'active', active_count: 2, total: 5,
      items: [{ title: 'private', messages: [{ text: 'private' }] }],
    }), 'utf8');
    const mod = await loadWithHome(home);
    mod.testing.publishOffline();
    const data = JSON.parse(fs.readFileSync(path.join(state, 'data.json'), 'utf8'));
    const live = JSON.parse(fs.readFileSync(path.join(state, 'live.json'), 'utf8'));
    assert.equal(data.dsh.online, false);
    assert.ok(data.dsh.offline_at);
    assert.equal(data.conversations.mode, 'offline');
    assert.equal(data.conversations.items.length, 0);
    assert.equal(data.workbench.available, false);
    assert.equal(data.workbench.data, null);
    assert.equal(data.overview.balance, null);
    assert.equal(data.overview.usage_today, 0);
    assert.ok(!JSON.stringify(data).includes('private'));
    assert.equal(live.mode, 'offline');
    assert.equal(live.items.length, 0);
    assert.ok(!JSON.stringify(live).includes('private'));
  } finally {
    fs.rmSync(home, { recursive: true, force: true });
  }
});

test('compactWorkbench drops unknown and local-path fields', async () => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'dsh-board-wb-'));
  try {
    const mod = await loadWithHome(home);
    const compact = mod.testing.compactWorkbenchData({
      generated_at: new Date().toISOString(),
      date: '2026-12-23',
      tools_dir: 'C:\\Users\\secret\\tools',
      exam: { days: 12, date: '2027-01-04', extra: 'drop' },
      phase: { id: 'p1', name: '基础', day: 2, total: 10, pct: 20, next: { name: '强化', in_days: 3 } },
      checkin: { streak: 4, done_today: true, today_minutes: 30, goal: 60, weeks: [[{ date: '2026-12-22', level: 2, minutes: 60 }]] },
      review: { due: 3 },
      wrong: { due: 2 },
      weak_points: { top: [{ name: '极限', status: '未学', score: 0, action: '看教材', rank: 1, path: 'C:\\secret' }] },
    });
    const text = JSON.stringify(compact);
    assert.ok(!text.includes('secret'));
    assert.ok(!text.includes('tools_dir'));
    assert.equal(compact.exam.days, 12);
    assert.equal(compact.phase.name, '基础');
    assert.equal(compact.checkin.today_minutes, 30);
    assert.equal(compact.weak_points.top.length, 1);
    assert.equal(compact.weak_points.top[0].name, '极限');
  } finally {
    fs.rmSync(home, { recursive: true, force: true });
  }
});