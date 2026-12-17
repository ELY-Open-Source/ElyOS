CREATE VIRTUAL TABLE chunks_vec USING vec0(embedding float[{dim}]);
DELETE FROM documents;
INSERT INTO chunks_fts (chunks_fts) VALUES ('delete-all');
