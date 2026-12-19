-- Transport ledger: every row belongs to one user and is only visible to them.

-- Customers and suppliers share one table (same fields), split by kind.
CREATE TABLE parties (
  id          TEXT PRIMARY KEY,
  user_id     TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  kind        TEXT NOT NULL CHECK (kind IN ('customer', 'supplier')),
  name        TEXT NOT NULL,
  phone       TEXT NOT NULL,
  address     TEXT,
  notes       TEXT,
  created_at  INTEGER NOT NULL,
  updated_at  INTEGER NOT NULL,
  UNIQUE (user_id, kind, phone)
);
CREATE INDEX idx_parties_user_kind_name ON parties(user_id, kind, name COLLATE NOCASE);

CREATE TABLE drivers (
  id          TEXT PRIMARY KEY,
  user_id     TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  name        TEXT NOT NULL,
  phone       TEXT NOT NULL,
  license_no  TEXT,
  address     TEXT,
  notes       TEXT,
  created_at  INTEGER NOT NULL,
  updated_at  INTEGER NOT NULL,
  UNIQUE (user_id, phone)
);
CREATE INDEX idx_drivers_user_name ON drivers(user_id, name COLLATE NOCASE);

CREATE TABLE vehicles (
  id          TEXT PRIMARY KEY,
  user_id     TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  number      TEXT NOT NULL,                 -- registration, e.g. TN 01 AB 1234
  type        TEXT,                          -- truck, lorry, tempo, …
  capacity    TEXT,                          -- e.g. "10 tons"
  driver_id   TEXT REFERENCES drivers(id) ON DELETE SET NULL,
  notes       TEXT,
  created_at  INTEGER NOT NULL,
  updated_at  INTEGER NOT NULL,
  UNIQUE (user_id, number)
);
CREATE INDEX idx_vehicles_user_number ON vehicles(user_id, number);
CREATE INDEX idx_vehicles_driver ON vehicles(driver_id);
