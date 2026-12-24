\set ON_ERROR_STOP on

CREATE SCHEMA IF NOT EXISTS raw;
CREATE SCHEMA IF NOT EXISTS core;
CREATE SCHEMA IF NOT EXISTS sim;
CREATE SCHEMA IF NOT EXISTS analytics;
CREATE SCHEMA IF NOT EXISTS knowledge;

COMMENT ON SCHEMA raw IS '原始数据接入、文件清单与短期暂存层';
COMMENT ON SCHEMA core IS '可信维表、真实样本与全量衍生聚合层';
COMMENT ON SCHEMA sim IS '明确标注为合成的运营实体、事件与实验层';
COMMENT ON SCHEMA analytics IS '异常与数据质量结果层';
COMMENT ON SCHEMA knowledge IS '后续 pgvector + BM25 混合检索预留层';

