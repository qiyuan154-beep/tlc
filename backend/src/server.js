import { app } from './app.js'
import { pool } from './db.js'
import { initializeRuntime,startRuntimeTicker } from './runtime.js'
import { initLiveStrategyStorage } from './live-strategy.js'
import { readFile } from 'node:fs/promises'

const port = Number(process.env.API_PORT || 3000)
const interactiveSql=(await readFile(new URL('../../sql/14_interactive_market.sql',import.meta.url),'utf8'))
  .split('\n').filter(line=>!line.startsWith('\\')).join('\n')
await pool.query(interactiveSql)
await pool.query(await readFile(new URL('../../sql/16_live_strategy.sql',import.meta.url),'utf8'))
await pool.query(await readFile(new URL('../../sql/17_driver_reviews.sql',import.meta.url),'utf8'))
await pool.query(await readFile(new URL('../../sql/18_feedback_archive.sql',import.meta.url),'utf8'))
await pool.query(await readFile(new URL('../../sql/22_contextual_review_materials.sql',import.meta.url),'utf8'))
await initLiveStrategyStorage()
await initializeRuntime()
startRuntimeTicker()
const server = app.listen(port, '127.0.0.1', () => console.log(`TLC API: http://127.0.0.1:${port}`))

async function shutdown(signal) {
  console.log(`${signal}: 正在安全退出`)
  server.close(async () => { await pool.end(); process.exit(0) })
}
process.on('SIGINT', () => shutdown('SIGINT'))
process.on('SIGTERM', () => shutdown('SIGTERM'))

