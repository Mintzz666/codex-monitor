'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { DatabaseSync } = require('node:sqlite');
const test = require('node:test');
const { ThreadTokenReader, refreshThreadTokens } = require('../Resources/CodexUsageBadge/agent.cjs');

const first = '00000000-0000-4000-8000-000000000001';
const second = '00000000-0000-4000-8000-000000000002';

test('token reader reuses an unchanged SQLite revision, then sees a WAL commit and a newer database', t => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'badge-token-fixtures-'));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const old = new DatabaseSync(path.join(home, 'state_1.sqlite'));
  try {
    old.exec('PRAGMA journal_mode=WAL; CREATE TABLE threads(id TEXT, tokens_used INTEGER)');
    old.prepare('INSERT INTO threads VALUES (?, ?)').run(first, 0);
    const reader = new ThreadTokenReader({ home });
    const before = reader.read([first, second]);
    assert.equal(before.ok, true);
    assert.equal(before.totals[first], 0);
    assert.equal(Object.hasOwn(before.totals, second), false);
    assert.equal(reader.read([second, first]).totals, before.totals);
    const subset = reader.read([first]);
    assert.notEqual(subset.totals, before.totals);
    old.prepare('UPDATE threads SET tokens_used = ? WHERE id = ?').run(125, first);
    const changed = reader.read([first]);
    assert.equal(changed.totals[first], 125);
    assert.notEqual(changed.totals, subset.totals);
    const newer = new DatabaseSync(path.join(home, 'state_2.sqlite'));
    try {
      newer.exec('CREATE TABLE threads(id TEXT, tokens_used INTEGER)');
      newer.prepare('INSERT INTO threads VALUES (?, ?)').run(second, 5);
      const latest = reader.read([first, second]);
      assert.deepEqual({ ...latest.totals }, { [second]: 5 });
    } finally {
      newer.close();
    }
  } finally {
    old.close();
  }
});

test('unchanged token data only renews freshness in each renderer', async () => {
  function renderer(id) {
    const writes = [];
    return {
      writes,
      async evaluate(message) {
        if (message.includes('requestedIds')) return { result: { value: [id] } };
        writes.push(message);
      }
    };
  }
  const a = renderer(first);
  const b = renderer(second);
  const injector = { sessions: new Map([['a', a], ['b', b]]) };
  let checkedAt = 99;
  let totals = { [first]: 0, [second]: 10 };
  const reader = { read: () => ({ ok: true, totals, projectNames: {}, checkedAt: ++checkedAt }) };
  await refreshThreadTokens(injector, reader);
  assert.match(a.writes[0], /\.update\(/);
  assert.ok(a.writes[0].includes(first));
  assert.ok(!a.writes[0].includes(second));
  await refreshThreadTokens(injector, reader);
  assert.match(a.writes[1], /\.renew\(101\)/);
  assert.match(b.writes[1], /\.renew\(101\)/);
  totals = { ...totals, [second]: 11 };
  await refreshThreadTokens(injector, reader);
  assert.match(a.writes[2], /\.renew\(102\)/);
  assert.match(b.writes[2], /\.update\(/);
});

test('reordering the same threads only renews the snapshot', async () => {
  let ids = [first, second];
  let now = 100;
  const sent = [];
  const session = { evaluate: async text => {
    if (text.includes('requestedIds')) return { result: { value: ids } };
    sent.push(text);
  }};
  const injector = { sessions: new Map([['local', session]]) };
  const reader = { read: () => ({ ok: true, totals: { [first]: 7, [second]: 8 },
    projectNames: { [second]: 'fixture' }, checkedAt: ++now }) };
  await refreshThreadTokens(injector, reader);
  ids = [second, first, first];
  await refreshThreadTokens(injector, reader);
  assert.match(sent[0], /\.update\(/);
  assert.match(sent[1], /\.renew\(102\)/);
  ids = [first];
  await refreshThreadTokens(injector, reader);
  assert.match(sent[2], /\.update\(/);
});
