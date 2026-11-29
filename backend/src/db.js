const mysql = require('mysql2/promise');
const logger = require('./logger');

// Connection settings come from environment variables.
// Locally: docker-compose sets them. On AWS: the ECS task definition injects
// DB_HOST/DB_NAME as plain env vars and DB_USER/DB_PASSWORD from Secrets Manager.
function createPool() {
  const pool = mysql.createPool({
    host: process.env.DB_HOST || 'localhost',
    port: Number(process.env.DB_PORT || 3306),
    user: process.env.DB_USER || 'app',
    password: process.env.DB_PASSWORD || 'app',
    database: process.env.DB_NAME || 'appdb',
    waitForConnections: true,
    connectionLimit: 10,
    ssl: process.env.DB_SSL === 'true' ? { rejectUnauthorized: false } : undefined,
  });
  return pool;
}

async function migrate(pool, retries = 10) {
  for (let attempt = 1; attempt <= retries; attempt++) {
    try {
      await pool.query(`
        CREATE TABLE IF NOT EXISTS tasks (
          id INT AUTO_INCREMENT PRIMARY KEY,
          title VARCHAR(255) NOT NULL,
          done BOOLEAN NOT NULL DEFAULT FALSE,
          created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
        )`);
      logger.info('database ready', { attempt });
      return;
    } catch (err) {
      logger.warn('database not ready, retrying', { attempt, error: err.message });
      await new Promise((r) => setTimeout(r, 3000));
    }
  }
  throw new Error('database unavailable after retries');
}

module.exports = { createPool, migrate };
