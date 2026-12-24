import test from 'node:test'
import assert from 'node:assert/strict'
import express from 'express'
import {analysisCache,invalidateAllAnalysisCache,invalidateDynamicCache} from '../src/analysis-cache.js'

test('analysis cache reuses results and discards dynamic results after clock or interactive changes', async()=>{
  invalidateAllAnalysisCache()
  const app=express()
  app.use(analysisCache)
  let historicalReads=0,dynamicReads=0
  app.get('/api/overview',(_req,res)=>res.json({read:++historicalReads}))
  app.get('/api/live/overview',(_req,res)=>res.json({read:++dynamicReads}))
  app.post('/api/interactive/touch',(_req,res)=>res.json({ok:true}))
  const server=app.listen(0,'127.0.0.1')
  await new Promise(resolve=>server.once('listening',resolve))
  const base=`http://127.0.0.1:${server.address().port}`
  const get=async path=>{const response=await fetch(base+path);return {cache:response.headers.get('x-tlc-cache'),body:await response.json()}}
  try{
    assert.deepEqual(await get('/api/overview?start=2024-01-01'),{cache:'MISS',body:{read:1}})
    assert.deepEqual(await get('/api/overview?start=2024-01-01'),{cache:'HIT',body:{read:1}})
    assert.deepEqual(await get('/api/overview?start=2024-01-02'),{cache:'MISS',body:{read:2}})
    assert.deepEqual(await get('/api/live/overview'),{cache:'MISS',body:{read:1}})
    assert.deepEqual(await get('/api/live/overview'),{cache:'HIT',body:{read:1}})
    invalidateDynamicCache()
    assert.deepEqual(await get('/api/live/overview'),{cache:'MISS',body:{read:2}})
    await fetch(base+'/api/interactive/touch',{method:'POST'})
    assert.deepEqual(await get('/api/live/overview'),{cache:'MISS',body:{read:3}})
    assert.deepEqual(await get('/api/overview?start=2024-01-01'),{cache:'HIT',body:{read:1}})
  }finally{
    await new Promise(resolve=>server.close(resolve))
    invalidateAllAnalysisCache()
  }
})
