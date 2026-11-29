// All API calls use relative /api paths. Locally Nginx proxies them to the
// backend container; on AWS the ALB routes /api/* to the backend service.
const list = document.getElementById('tasks');
const form = document.getElementById('task-form');
const input = document.getElementById('title');
const errorBox = document.getElementById('error');
const health = document.getElementById('health');

function showError(msg) {
  errorBox.textContent = msg;
  errorBox.hidden = !msg;
}

async function api(path, options = {}) {
  const res = await fetch(`/api${path}`, {
    headers: { 'Content-Type': 'application/json' },
    ...options,
  });
  if (!res.ok && res.status !== 204) {
    const body = await res.json().catch(() => ({}));
    throw new Error(body.error || `Request failed (${res.status})`);
  }
  return res.status === 204 ? null : res.json();
}

function render(tasks) {
  list.innerHTML = '';
  if (tasks.length === 0) {
    list.innerHTML = '<li class="empty">No tasks yet.</li>';
    return;
  }
  for (const task of tasks) {
    const li = document.createElement('li');
    li.className = task.done ? 'done' : '';

    const label = document.createElement('span');
    label.textContent = task.title;
    label.addEventListener('click', () => toggle(task.id));

    const del = document.createElement('button');
    del.textContent = '✕';
    del.className = 'delete';
    del.setAttribute('aria-label', 'Delete task');
    del.addEventListener('click', () => remove(task.id));

    li.append(label, del);
    list.appendChild(li);
  }
}

async function load() {
  try {
    render(await api('/tasks'));
    showError('');
  } catch (e) {
    showError(e.message);
  }
}

async function toggle(id) {
  try { await api(`/tasks/${id}`, { method: 'PATCH' }); load(); } catch (e) { showError(e.message); }
}

async function remove(id) {
  try { await api(`/tasks/${id}`, { method: 'DELETE' }); load(); } catch (e) { showError(e.message); }
}

form.addEventListener('submit', async (event) => {
  event.preventDefault();
  try {
    await api('/tasks', { method: 'POST', body: JSON.stringify({ title: input.value }) });
    input.value = '';
    load();
  } catch (e) {
    showError(e.message);
  }
});

async function checkHealth() {
  try {
    const h = await api('/health');
    health.textContent = `API ${h.status} · DB ${h.db}`;
    health.className = 'badge ok';
  } catch {
    health.textContent = 'API unreachable';
    health.className = 'badge bad';
  }
}

checkHealth();
load();
