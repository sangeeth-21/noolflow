-- Firebase Cloud Messaging device tokens (for notifications while the app is closed).
-- session_id is set while someone is signed in on that device, so personal
-- notifications stop the moment that session is signed out (row -> NULL).
CREATE TABLE push_tokens (
  token        TEXT PRIMARY KEY,
  session_id   TEXT REFERENCES sessions(id) ON DELETE SET NULL,
  platform     TEXT NOT NULL,
  app_version  TEXT,
  created_at   INTEGER NOT NULL,
  updated_at   INTEGER NOT NULL
);
CREATE INDEX idx_push_tokens_session ON push_tokens(session_id);
