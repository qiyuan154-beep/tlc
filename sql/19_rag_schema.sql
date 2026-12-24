-- Persistent W12 retrieval corpus; never drop this schema during a refresh.
CREATE EXTENSION IF NOT EXISTS vector;
CREATE SCHEMA IF NOT EXISTS rag;
CREATE TABLE IF NOT EXISTS rag.document (
  document_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  document_key text NOT NULL UNIQUE,
  title text NOT NULL,
  source_uri text NOT NULL,
  source_sha256 text NOT NULL,
  source_type text NOT NULL,
  page_count integer NOT NULL CHECK(page_count>0)
);
CREATE TABLE IF NOT EXISTS rag.chunk (
  chunk_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  chunk_key text NOT NULL UNIQUE,
  document_id bigint NOT NULL REFERENCES rag.document(document_id),
  page_number integer NOT NULL CHECK(page_number>0),
  body text NOT NULL CHECK(length(body) BETWEEN 1 AND 500),
  body_sha256 text NOT NULL,
  emb vector(512),
  embedding_model text,
  UNIQUE(document_id,page_number,chunk_key)
);
CREATE INDEX IF NOT EXISTS ix_rag_chunk_source ON rag.chunk(document_id,page_number);
CREATE INDEX IF NOT EXISTS ix_rag_chunk_vector ON rag.chunk USING hnsw(emb vector_cosine_ops);
CREATE TABLE IF NOT EXISTS rag.query (
  query_id integer PRIMARY KEY,
  question text NOT NULL,
  emb vector(512),
  embedding_model text
);
CREATE TABLE IF NOT EXISTS rag.qrels (
  query_id integer NOT NULL REFERENCES rag.query(query_id),
  chunk_id integer NOT NULL REFERENCES rag.chunk(chunk_id),
  PRIMARY KEY(query_id,chunk_id)
);
CREATE TABLE IF NOT EXISTS rag.rerank_score (
  model text NOT NULL,query_id integer NOT NULL REFERENCES rag.query(query_id),
  chunk_id integer NOT NULL REFERENCES rag.chunk(chunk_id),score float8 NOT NULL,
  PRIMARY KEY(model,query_id,chunk_id)
);
