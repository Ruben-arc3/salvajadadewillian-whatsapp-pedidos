ALTER TABLE ventas_historial
  ADD COLUMN estado TEXT NOT NULL DEFAULT 'CONFIRMADA'
  CHECK (estado IN ('CONFIRMADA', 'ANULADA'));

CREATE INDEX IF NOT EXISTS idx_ventas_historial_estado_vendido
  ON ventas_historial(estado, vendido_en DESC);
