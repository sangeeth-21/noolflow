-- One-way orders: a party's yarn payment to the mill can be paid in parts.
-- Every part is logged with its date, amount, method and note. The drop is "paid" once the parts
-- cover what the party owes (yarn + GST); order_drops.yarn_paid / yarn_paid_at stay as a summary
-- of this log (kept in sync by the server) so lists and filters don't need to add it up.
CREATE TABLE yarn_payments (
  id            TEXT PRIMARY KEY,
  user_id       TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  order_id      TEXT NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  drop_id       TEXT NOT NULL,
  amount_paise  INTEGER NOT NULL CHECK (amount_paise > 0),
  payment_date  TEXT NOT NULL,                       -- YYYY-MM-DD, when the party paid
  method        TEXT NOT NULL DEFAULT 'cash' CHECK (method IN ('cash', 'upi', 'bank', 'cheque', 'other')),
  note          TEXT,
  created_at    INTEGER NOT NULL,
  deleted_at    INTEGER                              -- "delete" only hides it
);
CREATE INDEX idx_yarn_payments_drop ON yarn_payments(drop_id);
CREATE INDEX idx_yarn_payments_order ON yarn_payments(order_id);

-- Drops already marked paid become one payment of the full amount, dated the day they were marked.
INSERT INTO yarn_payments (id, user_id, order_id, drop_id, amount_paise, payment_date, method, note, created_at)
SELECT lower(hex(randomblob(16))), d.user_id, d.order_id, d.id, d.yarn_cost_paise + d.tax_paise,
       date(COALESCE(d.yarn_paid_at, o.updated_at), 'unixepoch', '+5 hours', '+30 minutes'),
       'other', 'Marked paid', COALESCE(d.yarn_paid_at, o.updated_at)
  FROM order_drops d JOIN orders o ON o.id = d.order_id
 WHERE d.yarn_paid = 1 AND o.mode = 'one_way' AND d.yarn_cost_paise + d.tax_paise > 0;
