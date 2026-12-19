-- 1) One order, several drops: each drop delivers part of the yarn to one party.
--    The order row keeps the shared trip details and the totals of its drops;
--    its customer_* / bill_no / drop columns mirror drop 1 (older reports and search).
CREATE TABLE order_drops (
  id                   TEXT PRIMARY KEY,
  order_id             TEXT NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  user_id              TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  seq                  INTEGER NOT NULL,              -- 1, 2, … in the order they were entered
  customer_id          TEXT REFERENCES parties(id) ON DELETE SET NULL,
  customer_name        TEXT NOT NULL,                 -- snapshot
  bundles              INTEGER,
  kg_per_bundle        REAL,
  weight_kg            REAL NOT NULL,
  drop_area            TEXT,
  warehouse_id         TEXT REFERENCES warehouses(id) ON DELETE SET NULL,
  warehouse_name       TEXT,
  bill_no              TEXT,
  transport_rate_paise INTEGER CHECK (transport_rate_paise >= 0),   -- per bundle
  transport_paise      INTEGER NOT NULL CHECK (transport_paise >= 0),
  yarn_cost_paise      INTEGER NOT NULL,
  yarn_profit_paise    INTEGER NOT NULL,
  bill_paise           INTEGER NOT NULL,   -- what we bill this party, before tax
  -- GST on the yarn only (never transport). Two-way: on our bill.
  -- One-way: on the yarn the party pays the mill (not in our accounts).
  tax_paise            INTEGER NOT NULL DEFAULT 0 CHECK (tax_paise >= 0),
  yarn_paid            INTEGER NOT NULL DEFAULT 0 CHECK (yarn_paid IN (0, 1)),
  yarn_paid_at         INTEGER,
  UNIQUE (order_id, seq)
);
CREATE INDEX idx_drops_order ON order_drops(order_id);
CREATE INDEX idx_drops_user_customer ON order_drops(user_id, customer_id);

-- Every existing order becomes an order with one drop.
INSERT INTO order_drops (id, order_id, user_id, seq, customer_id, customer_name, bundles, kg_per_bundle, weight_kg,
                         drop_area, warehouse_id, warehouse_name, bill_no, transport_rate_paise, transport_paise,
                         yarn_cost_paise, yarn_profit_paise, bill_paise, tax_paise, yarn_paid, yarn_paid_at)
SELECT lower(hex(randomblob(16))), id, user_id, 1, customer_id, customer_name, bundles, kg_per_bundle, yarn_weight_kg,
       drop_area, warehouse_id, warehouse_name, bill_no, transport_rate_paise, transport_paise,
       yarn_cost_paise, yarn_profit_paise, customer_bill_paise, tax_paise, yarn_paid, yarn_paid_at
  FROM orders;

-- 2) Driver salary per day: one day's salary for each day a driver has at least
--    one order, however many trips. The rate is copied when the day is first used.
ALTER TABLE drivers ADD COLUMN daily_salary_paise INTEGER NOT NULL DEFAULT 0 CHECK (daily_salary_paise >= 0);
CREATE TABLE driver_days (
  user_id       TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  driver_id     TEXT NOT NULL REFERENCES drivers(id) ON DELETE CASCADE,
  day           TEXT NOT NULL,          -- 'YYYY-MM-DD'
  salary_paise  INTEGER NOT NULL CHECK (salary_paise >= 0),
  PRIMARY KEY (driver_id, day)
);
CREATE INDEX idx_driver_days_user_day ON driver_days(user_id, day);

-- 3) Fuel: filled daily/weekly at petrol bunks, on credit to the bunk.
CREATE TABLE bunks (
  id          TEXT PRIMARY KEY,
  user_id     TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  name        TEXT NOT NULL,
  phone       TEXT,
  address     TEXT,
  notes       TEXT,
  created_at  INTEGER NOT NULL,
  updated_at  INTEGER NOT NULL,
  UNIQUE (user_id, name)
);
CREATE INDEX idx_bunks_user_name ON bunks(user_id, name COLLATE NOCASE);

CREATE TABLE fuel_entries (
  id             TEXT PRIMARY KEY,
  user_id        TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  fill_date      TEXT NOT NULL,                                       -- 'YYYY-MM-DD'
  vehicle_id     TEXT REFERENCES vehicles(id) ON DELETE SET NULL,
  vehicle_number TEXT NOT NULL,                                       -- snapshot
  bunk_id        TEXT REFERENCES bunks(id) ON DELETE SET NULL,
  bunk_name      TEXT NOT NULL,                                       -- snapshot
  litres         REAL CHECK (litres IS NULL OR litres > 0),
  amount_paise   INTEGER NOT NULL CHECK (amount_paise > 0),
  bill_no        TEXT,
  notes          TEXT,
  created_at     INTEGER NOT NULL,
  updated_at     INTEGER NOT NULL
);
CREATE INDEX idx_fuel_user_date ON fuel_entries(user_id, fill_date);
CREATE INDEX idx_fuel_bunk ON fuel_entries(user_id, bunk_id);

-- 4) Payments can now be made to petrol bunks too (rebuild: SQLite can't change a CHECK).
CREATE TABLE payments_new (
  id            TEXT PRIMARY KEY,
  user_id       TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  party_kind    TEXT NOT NULL CHECK (party_kind IN ('customer', 'supplier', 'driver', 'bunk')),
  party_id      TEXT NOT NULL,
  party_name    TEXT NOT NULL,
  payment_date  TEXT NOT NULL,
  amount_paise  INTEGER NOT NULL CHECK (amount_paise > 0),
  method        TEXT NOT NULL DEFAULT 'cash' CHECK (method IN ('cash', 'upi', 'bank', 'cheque', 'other')),
  note          TEXT,
  created_at    INTEGER NOT NULL,
  updated_at    INTEGER NOT NULL,
  side          TEXT NOT NULL DEFAULT 'debit' CHECK (side IN ('debit', 'credit')),
  entry_type    TEXT NOT NULL DEFAULT 'payment' CHECK (entry_type IN ('payment', 'adjustment'))
);
INSERT INTO payments_new (id, user_id, party_kind, party_id, party_name, payment_date, amount_paise, method, note,
                          created_at, updated_at, side, entry_type)
SELECT id, user_id, party_kind, party_id, party_name, payment_date, amount_paise, method, note,
       created_at, updated_at, side, entry_type
  FROM payments;
DROP TABLE payments;
ALTER TABLE payments_new RENAME TO payments;
CREATE INDEX idx_payments_party ON payments(user_id, party_kind, party_id, payment_date);
CREATE INDEX idx_payments_user_date ON payments(user_id, payment_date);
