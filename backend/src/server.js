const { createApp, mysqlRepo } = require('./app');
const { createPool, migrate } = require('./db');
const logger = require('./logger');

const PORT = Number(process.env.PORT || 3000);

async function main() {
  const pool = createPool();
  await migrate(pool);
  const app = createApp(mysqlRepo(pool));

  const server = app.listen(PORT, () => logger.info('backend listening', { port: PORT }));

  // ECS sends SIGTERM before stopping a task: drain connections cleanly.
  const shutdown = (signal) => {
    logger.info('shutting down', { signal });
    server.close(async () => {
      await pool.end();
      process.exit(0);
    });
    setTimeout(() => process.exit(1), 10000).unref();
  };
  process.on('SIGTERM', () => shutdown('SIGTERM'));
  process.on('SIGINT', () => shutdown('SIGINT'));
}

main().catch((err) => {
  logger.error('fatal startup error', { error: err.message });
  process.exit(1);
});
