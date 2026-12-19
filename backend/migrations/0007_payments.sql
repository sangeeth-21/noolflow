-- Payments received from customers, and paid to suppliers / drivers.
-- Together with orders they make up each party's credit/debit ledger.
CREATE TABLE payments (
  id            TEXT PRIMARY KEY,
  user_id       TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  party_kind    TEXT NOT NULL CHECK (party_kind IN ('customer', 'supplier', 'driver')),
  party_id      TEXT NOT NULL,                  -- parties.id or drivers.id (checked by the API)
  party_name    TEXT NOT NULL,                  -- snapshot, kept if the party is deleted
  payment_date  TEXT NOT NULL,                  -- 'YYYY-MM-DD'
  amount_paise  INTEGER NOT NULL CHECK (amount_paise > 0),
  method        TEXT NOT NULL DEFAULT 'cash' CHECK (method IN ('cash', 'upi', 'bank', 'cheque', 'other')),
  note          TEXT,
  created_at    INTEGER NOT NULL,
  updated_at    INTEGER NOT NULL
);
CREATE INDEX idx_payments_party ON payments(user_id, party_kind, party_id, payment_date);
CREATE INDEX idx_payments_user_date ON payments(user_id, payment_date);
