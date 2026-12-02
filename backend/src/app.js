const express = require('express');
const logger = require('./logger');

// The app takes a "repo" object so tests can run without a real database.
function createApp(repo) {
  const app = express();
  app.use(express.json());

  // Request logging -> CloudWatch Logs
  app.use((req, res, next) => {
    const start = Date.now();
    res.on('finish', () => {
      logger.info('request', {
        method: req.method,
        path: req.path,
        status: res.statusCode,
        duration_ms: Date.now() - start,
      });
    });
    next();
  });

  // ALB target group health check
  app.get('/api/health', async (req, res) => {
    try {
      await repo.ping();
      res.json({ status: 'ok', db: 'up' });
    } catch (err) {
      res.status(503).json({ status: 'degraded', db: 'down' });
    }
  });

  app.get('/api/tasks', async (req, res, next) => {
    try { res.json(await repo.list()); } catch (e) { next(e); }
  });

  // LAB: search tasks by title
  app.get('/api/tasks/search', async (req, res, next) => {
    const q = String(req.query.q || '');
    if (q.length > 100) return res.status(400).json({ error: 'search too long' });
    try { res.json(await repo.search(q)); } catch (e) { next(e); }
  });

  app.post('/api/tasks', async (req, res, next) => {
    const title = (req.body && req.body.title || '').trim();
    if (!title) return res.status(400).json({ error: 'title is required' });
    if (title.length > 255) return res.status(400).json({ error: 'title too long' });
    try { res.status(201).json(await repo.create(title)); } catch (e) { next(e); }
  });

  app.patch('/api/tasks/:id', async (req, res, next) => {
    const id = Number(req.params.id);
    if (!Number.isInteger(id)) return res.status(400).json({ error: 'bad id' });
    try {
      const task = await repo.toggle(id);
      if (!task) return res.status(404).json({ error: 'not found' });
      res.json(task);
    } catch (e) { next(e); }
  });

  app.delete('/api/tasks/:id', async (req, res, next) => {
    const id = Number(req.params.id);
    if (!Number.isInteger(id)) return res.status(400).json({ error: 'bad id' });
    try {
      const removed = await repo.remove(id);
      if (!removed) return res.status(404).json({ error: 'not found' });
      res.status(204).end();
    } catch (e) { next(e); }
  });

  // eslint-disable-next-line no-unused-vars
  app.use((err, req, res, next) => {
    logger.error('unhandled error', { error: err.message, path: req.path });
    res.status(500).json({ error: 'internal error' });
  });

  return app;
}

// MySQL-backed repository
function mysqlRepo(pool) {
  return {
    ping: () => pool.query('SELECT 1'),
    list: async () => {
      const [rows] = await pool.query('SELECT id, title, done, created_at FROM tasks ORDER BY id DESC');
      return rows.map((r) => ({ ...r, done: Boolean(r.done) }));
    },
    create: async (title) => {
      const [result] = await pool.query('INSERT INTO tasks (title) VALUES (?)', [title]);
      return { id: result.insertId, title, done: false };
    },
    toggle: async (id) => {
      const [result] = await pool.query('UPDATE tasks SET done = NOT done WHERE id = ?', [id]);
      if (result.affectedRows === 0) return null;
      const [rows] = await pool.query('SELECT id, title, done FROM tasks WHERE id = ?', [id]);
      return { ...rows[0], done: Boolean(rows[0].done) };
    },
    remove: async (id) => {
      const [result] = await pool.query('DELETE FROM tasks WHERE id = ?', [id]);
      return result.affectedRows > 0;
    },
    // FIXED: parameterized query - the input is sent separately as data
    search: async (q) => {
      const [rows] = await pool.query(
        'SELECT id, title, done FROM tasks WHERE title LIKE ?',
        [`%${q}%`]
      );
      return rows;
    },
  };
}

module.exports = { createApp, mysqlRepo };
