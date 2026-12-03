// Runs with Node's built-in test runner: `npm test`
// Uses an in-memory repo, so no database is needed in CI.
const test = require('node:test');
const assert = require('node:assert');
const { createApp } = require('../src/app');

function memoryRepo() {
  let tasks = [];
  let nextId = 1;
  return {
    ping: async () => true,
    list: async () => [...tasks].reverse(),
    create: async (title) => { const t = { id: nextId++, title, done: false }; tasks.push(t); return t; },
    toggle: async (id) => { const t = tasks.find((x) => x.id === id); if (!t) return null; t.done = !t.done; return t; },
    remove: async (id) => { const n = tasks.length; tasks = tasks.filter((x) => x.id !== id); return tasks.length < n; },
    search: async (q) => tasks.filter((t) => t.title.toLowerCase().includes(q.toLowerCase())),
  };
}

async function withServer(fn) {
  const server = createApp(memoryRepo()).listen(0);
  const base = `http://127.0.0.1:${server.address().port}`;
  try { await fn(base); } finally { server.close(); }
}

test('health endpoint reports ok', () => withServer(async (base) => {
  const res = await fetch(`${base}/api/health`);
  assert.strictEqual(res.status, 200);
  assert.deepStrictEqual(await res.json(), { status: 'ok', db: 'up' });
}));

test('create, list, toggle and delete a task', () => withServer(async (base) => {
  const created = await fetch(`${base}/api/tasks`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ title: 'Write Terraform' }),
  });
  assert.strictEqual(created.status, 201);
  const task = await created.json();

  const list = await (await fetch(`${base}/api/tasks`)).json();
  assert.strictEqual(list.length, 1);

  const toggled = await (await fetch(`${base}/api/tasks/${task.id}`, { method: 'PATCH' })).json();
  assert.strictEqual(toggled.done, true);

  const del = await fetch(`${base}/api/tasks/${task.id}`, { method: 'DELETE' });
  assert.strictEqual(del.status, 204);
}));

test('rejects empty title', () => withServer(async (base) => {
  const res = await fetch(`${base}/api/tasks`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ title: '  ' }),
  });
  assert.strictEqual(res.status, 400);
}));

test('search finds matching tasks', () => withServer(async (base) => {
  await fetch(`${base}/api/tasks`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ title: 'Run terraform plan' }),
  });
  const res = await fetch(`${base}/api/tasks/search?q=terraform`);
  assert.strictEqual(res.status, 200);
  const results = await res.json();
  assert.strictEqual(results.length, 1);
}));

test('search rejects overly long input', () => withServer(async (base) => {
  const res = await fetch(`${base}/api/tasks/search?q=${'a'.repeat(101)}`);
  assert.strictEqual(res.status, 400);
}));
