CREATE TABLE meta (key TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE generations (
  id INTEGER PRIMARY KEY,
  parent INTEGER REFERENCES generations(id),
  created_at INTEGER NOT NULL,
  summary TEXT NOT NULL,
  score REAL,
  state TEXT NOT NULL CHECK (state IN ('current', 'past', 'rolled_back'))
);
CREATE TABLE changes (
  id INTEGER PRIMARY KEY,
  generation INTEGER NOT NULL REFERENCES generations(id),
  layer TEXT NOT NULL CHECK (layer IN ('L1', 'L2', 'L3', 'L4')),
  target TEXT NOT NULL,
  before TEXT,
  after TEXT
);
CREATE TABLE proposals (
  id INTEGER PRIMARY KEY,
  created_at INTEGER NOT NULL,
  layer TEXT NOT NULL CHECK (layer IN ('L1', 'L2', 'L3', 'L4')),
  body TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('pending', 'accepted', 'discarded')),
  score REAL
);
CREATE TABLE eval_cases (
  id INTEGER PRIMARY KEY,
  source_ref TEXT NOT NULL,
  input TEXT NOT NULL,
  expected TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE TABLE eval_results (
  generation INTEGER NOT NULL REFERENCES generations(id),
  eval_case INTEGER NOT NULL REFERENCES eval_cases(id),
  score REAL NOT NULL,
  PRIMARY KEY (generation, eval_case)
);
CREATE TABLE proposal_evals (
  proposal INTEGER NOT NULL REFERENCES proposals(id),
  eval_case INTEGER NOT NULL REFERENCES eval_cases(id),
  score REAL NOT NULL,
  PRIMARY KEY (proposal, eval_case)
);
CREATE TABLE profile (
  key TEXT NOT NULL PRIMARY KEY,
  value TEXT NOT NULL,
  generation INTEGER NOT NULL
);
CREATE TABLE layers (
  layer TEXT NOT NULL PRIMARY KEY CHECK (layer IN ('L1', 'L2', 'L3', 'L4')),
  enabled INTEGER NOT NULL CHECK (enabled IN (0, 1))
);
CREATE TABLE config_proposals (
  id INTEGER PRIMARY KEY,
  created_at INTEGER NOT NULL,
  app TEXT NOT NULL,
  reason TEXT NOT NULL,
  patch TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('pending', 'applied', 'rejected', 'failed'))
);
CREATE UNIQUE INDEX generations_one_current ON generations (state) WHERE state = 'current';
INSERT INTO generations (id, parent, created_at, summary, score, state) VALUES (1, NULL, CAST(unixepoch('subsec') * 1000 AS INTEGER), '', NULL, 'current');
