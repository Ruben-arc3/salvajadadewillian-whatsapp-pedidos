-- Kept for compatibility with deployments that applied this migration while
-- the inventory shortage behavior was being adjusted. The current app does not
-- use this field to carry shortages into future purchases.
ALTER TABLE insumos
ADD COLUMN cantidad_pendiente REAL NOT NULL DEFAULT 0
CHECK (cantidad_pendiente >= 0);
