-- In-app / pop-up notifications. user_id NULL = broadcast to every device.
CREATE TABLE notifications (
  id          TEXT PRIMARY KEY,
  user_id     TEXT REFERENCES users(id) ON DELETE CASCADE,
  type        TEXT NOT NULL DEFAULT 'info',   -- info | update | alert
  title       TEXT NOT NULL,
  body        TEXT NOT NULL,
  data        TEXT,                           -- optional JSON payload
  created_at  INTEGER NOT NULL
);
CREATE INDEX idx_notifications_broadcast ON notifications(created_at) WHERE user_id IS NULL;
CREATE INDEX idx_notifications_user ON notifications(user_id, created_at);
