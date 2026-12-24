import pg from 'pg'
import { config } from 'dotenv'
import { fileURLToPath } from 'node:url'
import { dirname, resolve } from 'node:path'

const moduleDir=dirname(fileURLToPath(import.meta.url))
config({path:resolve(moduleDir,'..','..','.env')})

if (!process.env.DATABASE_URL) {
  throw new Error('缺少 DATABASE_URL，请复制根目录 .env.example 为 .env 并配置。')
}

export const pool = new pg.Pool({
  connectionString: process.env.DATABASE_URL,
  max: 10,
  idleTimeoutMillis: 30_000,
  statement_timeout: 30_000,
})

export async function query(text, values = []) {
  const result = await pool.query(text, values)
  return result.rows
}

