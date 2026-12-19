ALTER TABLE productos
  ADD COLUMN eliminado INTEGER NOT NULL DEFAULT 0 CHECK (eliminado IN (0, 1));
