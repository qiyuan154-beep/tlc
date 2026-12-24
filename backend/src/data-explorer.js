import {Router} from 'express'
import {z} from 'zod'
import {query} from './db.js'

export const dataExplorer=Router()
const wrap=fn=>(req,res,next)=>Promise.resolve(fn(req,res)).catch(next)
const schemas=['raw','core','sim','analytics','knowledge','feedback']
const safeName=z.string().regex(/^[a-z][a-z0-9_]*$/)
const quote=name=>`"${name}"`
const hidden=new Set(['password_hash'])
const numericTypes=new Set(['smallint','integer','bigint','numeric','real','double precision'])

async function catalog(){
  return query(`SELECT t.table_schema schema_name,t.table_name,
    coalesce((SELECT json_agg(c.column_name ORDER BY c.ordinal_position) FROM information_schema.columns c
      WHERE c.table_schema=t.table_schema AND c.table_name=t.table_name AND c.column_name<>'password_hash'),'[]'::json) columns
    FROM information_schema.tables t WHERE t.table_schema=ANY($1::text[]) AND t.table_type='BASE TABLE'
    ORDER BY array_position($1::text[],t.table_schema),t.table_name`,[schemas])
}

dataExplorer.get('/catalog',wrap(async(_req,res)=>{
  const tables=await catalog()
  res.json({data:tables,meta:{notice:'仅展示项目数据表；账号密码哈希不通过此接口输出。大表按页读取。'}})
}))

dataExplorer.get('/rows',wrap(async(req,res)=>{
  const schema=safeName.parse(req.query.schema),table=safeName.parse(req.query.table)
  const tables=await catalog(),entry=tables.find(x=>x.schema_name===schema&&x.table_name===table)
  if(!entry)return res.status(404).json({error:{code:'TABLE_NOT_FOUND',message:'数据表不在项目目录中'}})
  const columns=entry.columns.filter(x=>!hidden.has(x))
  const column=req.query.column?safeName.parse(req.query.column):null
  if(column&&!columns.includes(column))return res.status(400).json({error:{code:'COLUMN_NOT_FOUND',message:'请选择该表中的可检索字段'}})
  const search=String(req.query.q||'').trim()
  if(search.length>120)return res.status(400).json({error:{code:'SEARCH_TOO_LONG',message:'检索词最多 120 字'}})
  if(search&&!column)return res.status(400).json({error:{code:'COLUMN_REQUIRED',message:'检索时需要选择字段'}})
  const page=z.coerce.number().int().min(1).max(10000).default(1).parse(req.query.page)
  const limit=z.coerce.number().int().min(1).max(100).default(30).parse(req.query.limit)
  const values=[];let clause=''
  if(search){
    const [meta]=await query(`SELECT data_type FROM information_schema.columns
      WHERE table_schema=$1 AND table_name=$2 AND column_name=$3`,[schema,table,column])
    if(numericTypes.has(meta?.data_type)){
      const valid=/^-?\d+(?:\.\d+)?$/.test(search)
        && (!['smallint','integer','bigint'].includes(meta.data_type)||/^-?\d+$/.test(search))
      if(!valid)return res.status(400).json({error:{code:'INVALID_NUMBER',message:'这个字段需要输入有效数字'}})
      values.push(search)
      clause=`WHERE t.${quote(column)} = $1::${meta.data_type}`
    }else{
      values.push(`%${search}%`)
      clause=`WHERE t.${quote(column)}::text ILIKE $1`
    }
  }
  values.push(limit+1,(page-1)*limit)
  const rows=await query(`SELECT ${columns.map(c=>`t.${quote(c)}`).join(',')} FROM ${quote(schema)}.${quote(table)} t ${clause}
    LIMIT $${values.length-1} OFFSET $${values.length}`,values)
  res.json({data:{rows:rows.slice(0,limit),page,hasMore:rows.length>limit,columns},meta:{schema,table,notice:'只读分页检索；取消订单和合成记录按各自行的 source_label 解释。'}})
}))
