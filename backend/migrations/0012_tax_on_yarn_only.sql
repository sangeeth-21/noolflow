-- Tax (GST) is charged on the yarn (nool) value only, never on transport.
-- Recalculate existing orders: two-way → % of (yarn cost + yarn profit); one-way → no tax.
UPDATE orders
   SET tax_paise = CASE WHEN mode = 'two_way'
                        THEN CAST(ROUND((yarn_cost_paise + yarn_profit_paise) * tax_rate / 100.0) AS INTEGER)
                        ELSE 0 END,
       tax_rate  = CASE WHEN mode = 'two_way' THEN tax_rate ELSE 0 END;
