-- Warehouses (drop points the user manages), plus tax and per-kg commission on orders.

CREATE TABLE warehouses (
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
CREATE INDEX idx_warehouses_user_name ON warehouses(user_id, name COLLATE NOCASE);

-- Where the goods are dropped (optional). Name is snapshotted like other links.
ALTER TABLE orders ADD COLUMN warehouse_id TEXT REFERENCES warehouses(id) ON DELETE SET NULL;
ALTER TABLE orders ADD COLUMN warehouse_name TEXT;

-- Tax (GST %) charged on the customer's bill. Collected from the customer, so it
-- is not profit. customer_bill_paise stays the pre-tax bill; tax_paise is on top.
ALTER TABLE orders ADD COLUMN tax_rate REAL NOT NULL DEFAULT 0 CHECK (tax_rate >= 0 AND tax_rate <= 100);
ALTER TABLE orders ADD COLUMN tax_paise INTEGER NOT NULL DEFAULT 0 CHECK (tax_paise >= 0);

-- Optional commission per kg: 'earned' adds to profit, 'paid' reduces it.
ALTER TABLE orders ADD COLUMN commission_rate_paise INTEGER NOT NULL DEFAULT 0 CHECK (commission_rate_paise >= 0);
ALTER TABLE orders ADD COLUMN commission_type TEXT NOT NULL DEFAULT 'earned' CHECK (commission_type IN ('earned', 'paid'));
ALTER TABLE orders ADD COLUMN commission_paise INTEGER NOT NULL DEFAULT 0 CHECK (commission_paise >= 0);
