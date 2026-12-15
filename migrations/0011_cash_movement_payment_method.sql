ALTER TABLE movimientos_caja
  ADD COLUMN metodo_pago TEXT NOT NULL DEFAULT 'Efectivo'
  CHECK (metodo_pago IN ('Efectivo', 'Transferencia'));

ALTER TABLE movimientos_caja
  ADD COLUMN es_compra_inventario INTEGER NOT NULL DEFAULT 0
  CHECK (es_compra_inventario IN (0, 1));
