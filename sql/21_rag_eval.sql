-- =============================================================
-- 项目检索管道 · 第 3 步：三种检索 + 评估
-- =============================================================
-- 前提：已跑过 1_算向量.py（rag.chunk、rag.query 的 emb 都不为空）和 2_建BM25.sql。
-- 做法与 W12 上机 B1、B2 相同。可以反复重跑。
-- =============================================================

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM rag.chunk WHERE emb IS NULL) OR EXISTS (SELECT 1 FROM rag.query WHERE emb IS NULL) THEN
        RAISE EXCEPTION '还有段落或问题没有向量：先运行 1_算向量.py';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                   WHERE n.nspname = 'rag' AND p.proname = 'bm25') THEN
        RAISE EXCEPTION '还没有 BM25：先执行 2_建BM25.sql';
    END IF;
END $$;

DROP VIEW  IF EXISTS rag.first_hit, rag.eval;
DROP TABLE IF EXISTS rag.runs, rag.run_vec, rag.run_bm25, rag.run_hybrid;

-- ① 向量检索：每个问题对全部段落排序（<=> 是余弦距离）
CREATE TABLE rag.run_vec AS
SELECT q.query_id, c.chunk_id,
       row_number() OVER (PARTITION BY q.query_id ORDER BY c.emb <=> q.emb, c.chunk_id) AS rnk
FROM rag.query q CROSS JOIN rag.chunk c;

-- ② BM25：只有和问题至少共享一个词项的段落才有分
CREATE TABLE rag.run_bm25 AS
SELECT q.query_id, b.chunk_id,
       row_number() OVER (PARTITION BY q.query_id ORDER BY b.score DESC, b.chunk_id) AS rnk
FROM rag.query q CROSS JOIN LATERAL rag.bm25(q.question) AS b;

-- ③ RRF 混合：两路各取前 20 名，每段得 1 / (60 + 名次)，相加后重新排名（必须 UNION ALL）
CREATE TABLE rag.run_hybrid AS
SELECT query_id, chunk_id,
       row_number() OVER (PARTITION BY query_id ORDER BY rrf DESC, chunk_id) AS rnk
FROM (SELECT query_id, chunk_id, sum(1.0 / (60 + rnk)) AS rrf
      FROM (SELECT * FROM rag.run_vec  WHERE rnk <= 20
            UNION ALL
            SELECT * FROM rag.run_bm25 WHERE rnk <= 20) u
      GROUP BY query_id, chunk_id) x;

CREATE TABLE rag.runs AS
SELECT 'vector' AS method, * FROM rag.run_vec
UNION ALL SELECT 'bm25',   * FROM rag.run_bm25
UNION ALL SELECT 'hybrid', * FROM rag.run_hybrid;

-- ④ 评估：Recall@5、MRR@10、nDCG@5（都是先对每个问题算，再对全部问题求平均）
CREATE OR REPLACE VIEW rag.eval AS
SELECT m.method,
       count(*)                                        AS questions,
       round(avg(s.hit5 / s.nrel), 3)                  AS recall_at_5,
       round(avg(coalesce(1.0 / s.first_rel, 0)), 3)   AS mrr_at_10,
       round(avg(s.dcg5 / s.idcg5), 3)                 AS ndcg_at_5
FROM (SELECT DISTINCT method FROM rag.runs) m
CROSS JOIN LATERAL (
    SELECT q.query_id,
           (SELECT count(*) FROM rag.qrels g WHERE g.query_id = q.query_id)::numeric AS nrel,
           (SELECT count(*) FROM rag.runs r JOIN rag.qrels g USING (query_id, chunk_id)
             WHERE r.method = m.method AND r.query_id = q.query_id AND r.rnk <= 5)::numeric AS hit5,
           (SELECT min(r.rnk) FROM rag.runs r JOIN rag.qrels g USING (query_id, chunk_id)
             WHERE r.method = m.method AND r.query_id = q.query_id AND r.rnk <= 10) AS first_rel,
           (SELECT coalesce(sum(1 / log(2, r.rnk + 1)), 0) FROM rag.runs r JOIN rag.qrels g USING (query_id, chunk_id)
             WHERE r.method = m.method AND r.query_id = q.query_id AND r.rnk <= 5) AS dcg5,
           (SELECT sum(1 / log(2, i + 1))
              FROM generate_series(1, (SELECT least(count(*), 5) FROM rag.qrels g
                                        WHERE g.query_id = q.query_id)::int) AS i) AS idcg5
    FROM rag.query q
    WHERE EXISTS (SELECT 1 FROM rag.qrels g WHERE g.query_id = q.query_id)   -- 没标答案的问题不参与评估
) s
GROUP BY m.method;

SELECT * FROM rag.eval ORDER BY recall_at_5 DESC;

-- ⑤ 逐题看「第一个相关段」排第几——找失败案例用（空白 = 没找到）
CREATE OR REPLACE VIEW rag.first_hit AS
SELECT q.query_id, q.question,
       min(r.rnk) FILTER (WHERE r.method = 'vector')  AS vec,
       min(r.rnk) FILTER (WHERE r.method = 'bm25')    AS bm25,
       min(r.rnk) FILTER (WHERE r.method = 'hybrid')  AS hybrid,
       min(r.rnk) FILTER (WHERE r.method = 'rr')      AS reranked
FROM rag.query q
LEFT JOIN (rag.runs r JOIN rag.qrels g USING (query_id, chunk_id)) ON r.query_id = q.query_id
GROUP BY q.query_id, q.question;

SELECT * FROM rag.first_hit ORDER BY query_id;
