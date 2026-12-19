CREATE TABLE IF NOT EXISTS productos_insumos_venta (
  insumo_id TEXT PRIMARY KEY REFERENCES insumos(id),
  producto_id TEXT NOT NULL UNIQUE REFERENCES productos(id),
  creado_en TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
