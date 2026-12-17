CREATE TABLE entries_new (
  id INTEGER PRIMARY KEY,
  ts INTEGER NOT NULL,
  session TEXT NOT NULL,
  app TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('user', 'assistant', 'tool_call', 'tool_result', 'skill_run', 'terminal', 'signal', 'activity')),
  route TEXT CHECK (route IN ('local', 'cloud')),
  model TEXT,
  body TEXT NOT NULL
);
INSERT INTO entries_new SELECT id, ts, session, app, kind, route, model, body FROM entries;
DROP TABLE entries;
ALTER TABLE entries_new RENAME TO entries;
CREATE TRIGGER entries_append_only_u BEFORE UPDATE ON entries BEGIN SELECT RAISE(ABORT, 'journal is append-only'); END;
CREATE TRIGGER entries_append_only_d BEFORE DELETE ON entries BEGIN SELECT RAISE(ABORT, 'journal is append-only'); END;
