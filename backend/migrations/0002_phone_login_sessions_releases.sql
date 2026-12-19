-- Switch login from email to mobile number, track devices per session,
-- and add app releases for in-app auto-update.
-- Note: drops existing users/sessions (only test accounts existed when this ran).

DROP TABLE IF EXISTS sessions;
DROP TABLE IF EXISTS users;

CREATE TABLE users (
  id                  TEXT PRIMARY KEY,
  phone               TEXT NOT NULL UNIQUE,          -- E.164, e.g. +919876543210
  name                TEXT NOT NULL,
  password_hash       TEXT NOT NULL,
  is_active           INTEGER NOT NULL DEFAULT 1,
  failed_logins       INTEGER NOT NULL DEFAULT 0,
  locked_until        INTEGER,
  password_changed_at INTEGER,
  created_at          INTEGER NOT NULL,
  updated_at          INTEGER NOT NULL
);

-- One row per signed-in device. The refresh token rotates inside the same row,
-- so a session keeps its id for its whole life.
CREATE TABLE sessions (
  id            TEXT PRIMARY KEY,
  user_id       TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  token_hash    TEXT NOT NULL UNIQUE,
  device_name   TEXT,
  platform      TEXT,
  app_version   TEXT,
  ip            TEXT,
  location      TEXT,
  created_at    INTEGER NOT NULL,
  last_used_at  INTEGER NOT NULL,
  expires_at    INTEGER NOT NULL
);
CREATE INDEX idx_sessions_user ON sessions(user_id);
CREATE INDEX idx_sessions_expires ON sessions(expires_at);

CREATE TABLE app_releases (
  id          TEXT PRIMARY KEY,
  platform    TEXT NOT NULL,                 -- 'android'
  version     TEXT NOT NULL,                 -- e.g. 1.0.1
  build       INTEGER NOT NULL,              -- versionCode, must increase
  notes       TEXT NOT NULL DEFAULT '',
  mandatory   INTEGER NOT NULL DEFAULT 0,
  object_key  TEXT NOT NULL,                 -- R2 key of the APK
  size        INTEGER NOT NULL,
  sha256      TEXT NOT NULL,
  is_active   INTEGER NOT NULL DEFAULT 1,
  created_at  INTEGER NOT NULL,
  UNIQUE (platform, build)
);
CREATE INDEX idx_releases_platform_build ON app_releases(platform, build);
