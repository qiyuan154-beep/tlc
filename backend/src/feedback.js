import {Router} from 'express'
import {z} from 'zod'
import {query} from './db.js'

export const feedback=Router()
const wrap=fn=>(req,res,next)=>Promise.resolve(fn(req,res)).catch(next)

feedback.get('/',wrap(async(req,res)=>{
  const q=String(req.query.q||'').trim()
  if(q.length>80)return res.status(400).json({error:{code:'QUERY_TOO_LONG',message:'检索词最多 80 字'}})
  const rating=req.query.rating?z.coerce.number().int().min(1).max(5).parse(req.query.rating):null
  const page=z.coerce.number().int().min(1).max(10000).default(1).parse(req.query.page)
  const [summary,drivers,reviews,materials]=await Promise.all([
    query(`SELECT count(*) review_count,round(avg(rating),2) average_rating,
      count(*) FILTER(WHERE rating<=2) low_rating_count,
      count(DISTINCT (simulation_run_key,driver_code)) driver_count,
      coalesce(sum(replay_count-1),0) replay_count
      FROM feedback.driver_review`),
    query(`SELECT simulation_run_key,driver_code,review_count,average_rating,low_rating_count,
      first_trip_at,last_trip_at FROM feedback.v_driver_summary
      WHERE ($1::text='' OR driver_code ILIKE '%'||$1||'%')
      ORDER BY review_count DESC,last_trip_at DESC LIMIT 80`,[q]),
    query(`SELECT archive_review_id,simulation_run_key,order_code,driver_code,passenger_code,
      rating,review_text,trip_end_at,pickup_zone_id,dropoff_zone_id,replay_count,generation_method
      FROM feedback.driver_review
      WHERE ($1::text='' OR review_text ILIKE '%'||$1||'%' OR driver_code ILIKE '%'||$1||'%' OR order_code ILIKE '%'||$1||'%')
        AND ($2::smallint IS NULL OR rating=$2)
      ORDER BY trip_end_at DESC,archive_review_id DESC LIMIT 51 OFFSET $3`,[q,rating,(page-1)*50]),
    query(`SELECT count(*) total,count(DISTINCT review_text) unique_text,
      count(*) FILTER(WHERE rating=1) rating_1,count(*) FILTER(WHERE rating=2) rating_2,
      count(*) FILTER(WHERE rating=3) rating_3,count(*) FILTER(WHERE rating=4) rating_4,
      count(*) FILTER(WHERE rating=5) rating_5 FROM feedback.review_material`)
  ])
  res.json({data:{summary:summary[0],materials:materials[0],drivers,reviews:reviews.slice(0,50),page,hasMore:reviews.length>50},
    meta:{dataClass:'SYNTHETIC',source:'feedback.driver_review',notice:'持久归档；同一模拟批次订单重放只增加重放次数，不重复计入评分。'}})
}))
