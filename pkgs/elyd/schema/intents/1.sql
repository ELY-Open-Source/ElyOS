CREATE TABLE meta (key TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE intents (
  id INTEGER PRIMARY KEY,
  title TEXT NOT NULL,
  detail TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('open', 'doing', 'done', 'dropped')),
  due INTEGER,
  source_kind TEXT NOT NULL CHECK (source_kind IN ('conversation', 'terminal', 'calendar', 'user')),
  source_ref TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE TABLE edges (
  parent INTEGER NOT NULL REFERENCES intents(id) ON DELETE CASCADE,
  child INTEGER NOT NULL REFERENCES intents(id) ON DELETE CASCADE,
  PRIMARY KEY (parent, child)
);
CREATE TABLE current (
  only INTEGER PRIMARY KEY CHECK (only = 1),
  intent INTEGER REFERENCES intents(id) ON DELETE SET NULL
);
CREATE TABLE calendar (
  path TEXT NOT NULL,
  uid TEXT NOT NULL,
  ics TEXT NOT NULL,
  PRIMARY KEY (path, uid)
);
