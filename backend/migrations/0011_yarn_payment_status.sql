-- One-way orders: the party pays the mill for the yarn directly. We only track
-- whether that payment has been made (Pending / Paid); it's not in our accounts.
ALTER TABLE orders ADD COLUMN yarn_paid INTEGER NOT NULL DEFAULT 0 CHECK (yarn_paid IN (0, 1));
ALTER TABLE orders ADD COLUMN yarn_paid_at INTEGER;
