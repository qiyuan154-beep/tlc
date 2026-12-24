-- =============================================================
-- 项目检索管道 · 第 2 步：建关键词检索（BM25）
-- =============================================================
-- 与 W12 上机的 w12.bm25 完全相同：中文按「相邻两个字」切词，k1 = 1.2，b = 0.75。
-- 不需要安装任何扩展，Windows / macOS 都能跑。
-- rag.chunk 里的段落改过之后，要重跑本文件（词项表是按当时的段落算的）。
--
-- 用法：SELECT * FROM rag.bm25('退货要几天到账？') ORDER BY score DESC LIMIT 5;
-- =============================================================

DROP FUNCTION IF EXISTS rag.bm25(text, float8, float8);
DROP TABLE IF EXISTS rag.chunk_term, rag.chunk_len;
DROP FUNCTION IF EXISTS rag.bigrams(text);

-- 切词：去掉空白和标点，每相邻两个字算一个词项（「数据库」→「数据」「据库」）
CREATE FUNCTION rag.bigrams(t text) RETURNS SETOF text
LANGUAGE sql IMMUTABLE AS $$
    SELECT substr(s, i, 2)
    FROM (SELECT lower(regexp_replace(t, '[[:space:][:punct:]，。、；：？！「」（）《》…—·]', '', 'g')) AS s) x,
         generate_series(1, greatest(char_length(s) - 1, 0)) AS i
$$;

CREATE TABLE rag.chunk_term AS                         -- 每段里每个词项出现几次
SELECT c.chunk_id, t.term, count(*) AS tf
FROM rag.chunk c, LATERAL rag.bigrams(c.body) AS t(term)
GROUP BY c.chunk_id, t.term;

CREATE TABLE rag.chunk_len AS                          -- 每段一共多少个词项
SELECT c.chunk_id, count(*) AS len
FROM rag.chunk c, LATERAL rag.bigrams(c.body) AS t(term)
GROUP BY c.chunk_id;

CREATE INDEX ON rag.chunk_term (term);

-- 打分：出现次数（会饱和）× 稀有度，再按段落长度打折
CREATE FUNCTION rag.bm25(q text, k1 float8 DEFAULT 1.2, b float8 DEFAULT 0.75)
RETURNS TABLE (chunk_id integer, score float8)
LANGUAGE sql STABLE AS $$
    WITH qt AS (SELECT DISTINCT term FROM rag.bigrams(q) AS t(term)),
         st AS (SELECT count(*)::float8 AS n, avg(len)::float8 AS avgdl FROM rag.chunk_len),
         df AS (SELECT term, count(*)::float8 AS df FROM rag.chunk_term
                WHERE term IN (SELECT term FROM qt) GROUP BY term)
    SELECT ct.chunk_id,
           sum(ln(1 + (st.n - df.df + 0.5) / (df.df + 0.5))
               * ct.tf * (k1 + 1) / (ct.tf + k1 * (1 - b + b * cl.len / st.avgdl))) AS score
    FROM rag.chunk_term ct
    JOIN df USING (term)
    JOIN rag.chunk_len cl USING (chunk_id)
    CROSS JOIN st
    GROUP BY ct.chunk_id
$$;

SELECT (SELECT count(*) FROM rag.chunk_len) AS 有词项的段落,
       (SELECT count(DISTINCT term) FROM rag.chunk_term) AS 不同词项数;
