-- Admin console sign-in with an authenticator app (TOTP, e.g. Authy).
-- Kept in D1 (strongly consistent) so a used code or a lockout applies on the very next request.

-- Signed-in admin console browsers. Only a SHA-256 of the token is stored.
CREATE TABLE admin_sessions (
  token_hash TEXT PRIMARY KEY,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  ip         TEXT,
  user_agent TEXT
);

-- Single row: last accepted 30-second step (a code can't be used twice) and wrong-code lockout.
CREATE TABLE admin_totp (
  id           INTEGER PRIMARY KEY CHECK (id = 1),
  last_step    INTEGER NOT NULL DEFAULT 0,
  fail_count   INTEGER NOT NULL DEFAULT 0,
  locked_until INTEGER NOT NULL DEFAULT 0
);
INSERT INTO admin_totp (id) VALUES (1);
