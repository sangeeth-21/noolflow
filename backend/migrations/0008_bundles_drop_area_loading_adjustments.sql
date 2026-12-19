-- Yarn by bundles, drop area per trip, loading charge (paid to the driver),
-- and manual debit/credit entries in party ledgers.

-- Orders: bundles × kg per bundle = yarn_weight_kg (older orders keep weight only).
ALTER TABLE orders ADD COLUMN bundles INTEGER;
ALTER TABLE orders ADD COLUMN kg_per_bundle REAL;
ALTER TABLE orders ADD COLUMN drop_area TEXT;
ALTER TABLE orders ADD COLUMN loading_paise INTEGER NOT NULL DEFAULT 0 CHECK (loading_paise >= 0);

-- Ledger entries: which side they hit, and whether they're a payment or a manual adjustment.
ALTER TABLE payments ADD COLUMN side TEXT NOT NULL DEFAULT 'debit' CHECK (side IN ('debit', 'credit'));
ALTER TABLE payments ADD COLUMN entry_type TEXT NOT NULL DEFAULT 'payment' CHECK (entry_type IN ('payment', 'adjustment'));
-- Existing payments: money received from customers is a credit; paid to suppliers/drivers is a debit.
UPDATE payments SET side = 'credit' WHERE party_kind = 'customer';
