CREATE TABLE IF NOT EXISTS categorias_producto (
  nombre TEXT PRIMARY KEY COLLATE NOCASE,
  activa INTEGER NOT NULL DEFAULT 1 CHECK (activa IN (0, 1)),
  creado_en TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);

INSERT OR IGNORE INTO categorias_producto (nombre)
SELECT DISTINCT TRIM(categoria)
FROM productos
WHERE TRIM(categoria) <> '';
