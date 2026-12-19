-- Transport + yarn orders. Every order belongs to one user.
-- Money is stored in paise (INTEGER) so totals are exact; weight in kg (REAL).
-- Names are snapshotted so an order keeps its history if a party/vehicle is deleted.
CREATE TABLE orders (
  id                 TEXT PRIMARY KEY,
  user_id            TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  order_no           INTEGER NOT NULL,                       -- per-user running number: #1, #2, …
  order_date         TEXT NOT NULL,                          -- 'YYYY-MM-DD' (user's local date)
  mode               TEXT NOT NULL CHECK (mode IN ('one_way', 'two_way')),
  status             TEXT NOT NULL DEFAULT 'pending'
                       CHECK (status IN ('pending', 'in_transit', 'delivered', 'cancelled')),

  supplier_id        TEXT REFERENCES parties(id)  ON DELETE SET NULL,
  customer_id        TEXT REFERENCES parties(id)  ON DELETE SET NULL,
  vehicle_id         TEXT REFERENCES vehicles(id) ON DELETE SET NULL,
  driver_id          TEXT REFERENCES drivers(id)  ON DELETE SET NULL,
  supplier_name      TEXT NOT NULL,
  customer_name      TEXT NOT NULL,
  vehicle_number     TEXT NOT NULL,
  driver_name        TEXT NOT NULL,

  -- Inputs
  yarn_weight_kg     REAL    NOT NULL CHECK (yarn_weight_kg > 0),
  yarn_price_paise   INTEGER NOT NULL DEFAULT 0 CHECK (yarn_price_paise >= 0),     -- per kg, from supplier
  yarn_margin_paise  INTEGER NOT NULL DEFAULT 0 CHECK (yarn_margin_paise >= 0),    -- fixed profit per kg (two-way)
  transport_paise    INTEGER NOT NULL DEFAULT 0 CHECK (transport_paise >= 0),      -- transport charge
  driver_salary_paise INTEGER NOT NULL DEFAULT 0 CHECK (driver_salary_paise >= 0),
  other_exp_paise    INTEGER NOT NULL DEFAULT 0 CHECK (other_exp_paise >= 0),      -- diesel, toll, …

  -- Computed by the API on every save (kept here so reports are a simple SUM)
  yarn_cost_paise       INTEGER NOT NULL,   -- weight × price
  yarn_profit_paise     INTEGER NOT NULL,   -- weight × margin (two-way only, else 0)
  transport_profit_paise INTEGER NOT NULL,  -- transport − driver salary − other expenses
  profit_paise          INTEGER NOT NULL,   -- transport profit + yarn profit (negative = loss)
  customer_bill_paise   INTEGER NOT NULL,   -- what the customer pays

  notes              TEXT,
  created_at         INTEGER NOT NULL,
  updated_at         INTEGER NOT NULL,
  UNIQUE (user_id, order_no)
);
CREATE INDEX idx_orders_user_date   ON orders(user_id, order_date DESC, order_no DESC);
CREATE INDEX idx_orders_user_status ON orders(user_id, status);
CREATE INDEX idx_orders_supplier    ON orders(supplier_id);
CREATE INDEX idx_orders_customer    ON orders(customer_id);
CREATE INDEX idx_orders_vehicle     ON orders(vehicle_id);
CREATE INDEX idx_orders_driver      ON orders(driver_id);
