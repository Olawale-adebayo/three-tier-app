-- Data tier seed for local development (docker-compose runs this once
-- when the MySQL volume is first created). On AWS, the backend creates the
-- table itself on startup, so RDS needs no manual SQL.
CREATE TABLE IF NOT EXISTS tasks (
  id INT AUTO_INCREMENT PRIMARY KEY,
  title VARCHAR(255) NOT NULL,
  done BOOLEAN NOT NULL DEFAULT FALSE,
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

INSERT INTO tasks (title, done) VALUES
  ('Build the Docker images', TRUE),
  ('Run terraform plan', FALSE),
  ('Check the CloudWatch dashboard', FALSE);
