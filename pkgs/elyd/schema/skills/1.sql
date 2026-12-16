CREATE TABLE meta (key TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE skills (
  name TEXT NOT NULL,
  layer TEXT NOT NULL CHECK (layer IN ('user', 'evolved')),
  state TEXT NOT NULL CHECK (state IN ('trial', 'active', 'disabled')),
  version TEXT NOT NULL,
  nar_sha256 TEXT NOT NULL,
  permissions_sha256 TEXT NOT NULL,
  signer TEXT,
  first_run_confirmed INTEGER NOT NULL CHECK (first_run_confirmed IN (0, 1)),
  installed_at INTEGER NOT NULL,
  generation INTEGER NOT NULL,
  PRIMARY KEY (name, layer)
);
