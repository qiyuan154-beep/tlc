import {Router} from 'express'
import {spawn} from 'node:child_process'
import {resolve} from 'node:path'
import {query} from './db.js'

export const rag=Router()
const wrap=fn=>(req,res,next)=>Promise.resolve(fn(req,res)).catch(next)
const root=resolve(import.meta.dirname,'../..')
const python=resolve(root,'.venv/Scripts/python.exe')
const encoder=resolve(root,'scripts/query_embed.py')

function embed(question){
  return new Promise((resolve,reject)=>{
    const child=spawn(python,[encoder,question],{cwd:root,windowsHide:true,env:process.env})
    let out='',err=''
    const timer=setTimeout(()=>child.kill(),60000)
    child.stdout.on('data',part=>{out+=part;if(out.length>20000)child.kill()})
    child.stderr.on('data',part=>{err+=part;if(err.length>2000)child.kill()})
    child.on('error',reject)
    child.on('close',code=>{clearTimeout(timer);if(code!==0)return reject(new Error('查询向量生成失败：'+err.slice(0,300)));try{resolve(JSON.parse(out))}catch{reject(new Error('查询向量格式错误'))}})
  })
}

rag.get('/status',wrap(async(_req,res)=>{
  const [counts]=await query(`SELECT (SELECT count(*) FROM rag.document) documents,
    (SELECT count(*) FROM rag.chunk) chunks,(SELECT count(*) FROM rag.chunk WHERE emb IS NOT NULL) embedded,
    (SELECT count(*) FROM rag.query) questions,(SELECT count(*) FROM rag.qrels) qrels`)
  const metrics=await query("SELECT * FROM rag.eval ORDER BY method").catch(()=>[])
  const failures=await query("SELECT * FROM rag.first_hit WHERE hybrid IS NULL OR hybrid>5 ORDER BY query_id LIMIT 30").catch(()=>[])
  res.json({data:{counts,metrics,failures},meta:{source:'rag',notice:'评测仅代表已标注问题集，不代表所有提问的准确率。'}})
}))

rag.get('/search',wrap(async(req,res)=>{
  const question=String(req.query.q||'').trim()
  if(!question||question.length>500)return res.status(400).json({error:{message:'请输入不超过 500 字的检索问题'}})
  const [{missing}]=await query('SELECT count(*) missing FROM rag.chunk WHERE emb IS NULL')
  if(Number(missing))return res.status(503).json({error:{message:'段落向量尚未计算完毕'}})
  const vector=await embed(question)
  const rows=await query(`WITH vec AS (
      SELECT chunk_id,row_number() OVER(ORDER BY emb <=> $1::vector,chunk_id) rnk
      FROM rag.chunk WHERE emb IS NOT NULL ORDER BY emb <=> $1::vector,chunk_id LIMIT 20),
    bm AS (SELECT chunk_id,row_number() OVER(ORDER BY score DESC,chunk_id) rnk
      FROM rag.bm25($2) ORDER BY score DESC,chunk_id LIMIT 20),
    fusion AS (SELECT chunk_id,sum(1.0/(60+rnk)) score FROM (
      SELECT * FROM vec UNION ALL SELECT * FROM bm) x GROUP BY chunk_id)
    SELECT c.chunk_id,c.body,c.page_number,d.title,d.source_uri,d.source_type,
      f.score,vec.rnk vector_rank,bm.rnk bm25_rank
    FROM fusion f JOIN rag.chunk c USING(chunk_id) JOIN rag.document d USING(document_id)
    LEFT JOIN vec USING(chunk_id) LEFT JOIN bm USING(chunk_id)
    ORDER BY f.score DESC,c.chunk_id LIMIT 10`,['['+vector.join(',')+']',question])
  res.json({data:rows,meta:{method:'RRF(vector,BM25)',model:'BAAI/bge-small-zh-v1.5',source:'NYC TLC official documents',notice:'结果仅是检索证据；政策适用日期仍需人工核对。'}})
}))
