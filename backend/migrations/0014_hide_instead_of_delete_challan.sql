-- 1) "Delete" now only hides a record: deleted_at is set and every list, total and
--    ledger leaves it out. Nothing is removed from the database.
ALTER TABLE orders       ADD COLUMN deleted_at INTEGER;
ALTER TABLE payments     ADD COLUMN deleted_at INTEGER;
ALTER TABLE fuel_entries ADD COLUMN deleted_at INTEGER;
ALTER TABLE parties      ADD COLUMN deleted_at INTEGER;
ALTER TABLE drivers      ADD COLUMN deleted_at INTEGER;
ALTER TABLE vehicles     ADD COLUMN deleted_at INTEGER;
ALTER TABLE warehouses   ADD COLUMN deleted_at INTEGER;
ALTER TABLE bunks        ADD COLUMN deleted_at INTEGER;

-- 2) Delivery challan number, one per party delivery (drop).
ALTER TABLE order_drops ADD COLUMN challan_no TEXT;
