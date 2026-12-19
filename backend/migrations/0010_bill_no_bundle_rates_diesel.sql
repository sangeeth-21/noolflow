-- Bill number, per-bundle rates (transport, loading, commission) and diesel.
-- Totals (transport_paise, loading_paise, commission_paise) are still stored, so
-- reports and older orders keep working; the rates record how they were worked out.
ALTER TABLE orders ADD COLUMN bill_no TEXT;
ALTER TABLE orders ADD COLUMN transport_rate_paise INTEGER CHECK (transport_rate_paise >= 0);   -- per bundle
ALTER TABLE orders ADD COLUMN loading_rate_paise INTEGER CHECK (loading_rate_paise >= 0);       -- per bundle
ALTER TABLE orders ADD COLUMN commission_bundle_paise INTEGER CHECK (commission_bundle_paise >= 0); -- per bundle
ALTER TABLE orders ADD COLUMN diesel_paise INTEGER NOT NULL DEFAULT 0 CHECK (diesel_paise >= 0);
CREATE INDEX idx_orders_user_bill ON orders(user_id, bill_no);
