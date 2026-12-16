CREATE TABLE meta (key TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE models (
  sha256 TEXT NOT NULL PRIMARY KEY,
  file TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('chat', 'embedding', 'lora')),
  name TEXT NOT NULL,
  base TEXT REFERENCES models(sha256),
  bytes INTEGER NOT NULL,
  license TEXT NOT NULL,
  added_at INTEGER NOT NULL,
  generation INTEGER NOT NULL
);
CREATE TABLE active (
  role TEXT NOT NULL PRIMARY KEY CHECK (role IN ('chat', 'embedding', 'lora')),
  sha256 TEXT NOT NULL REFERENCES models(sha256)
);
