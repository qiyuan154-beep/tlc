import { z } from 'zod'

export const filterSchema = z.object({
  start: z.string().regex(/^\d{4}-\d{2}-\d{2}(T\d{2}:\d{2})?$/).optional(),
  end: z.string().regex(/^\d{4}-\d{2}-\d{2}(T\d{2}:\d{2})?$/).optional(),
  platform: z.enum(['UBER', 'LYFT', 'JUNO', 'VIA']).optional(),
  zoneId: z.coerce.number().int().min(1).max(265).optional(),
}).refine(v => !v.start || !v.end || v.start <= v.end, { message: 'start 不能晚于 end' })

export function parseFilters(input) {
  return filterSchema.parse(input)
}

export function where(filters, alias = 'h', dateColumn = 'bucket_at') {
  const clauses = []
  const values = []
  const add = (sql, value) => { values.push(value); clauses.push(sql.replace('?', `$${values.length}`)) }
  if (filters.start) add(`${alias}.${dateColumn} >= (?::timestamp AT TIME ZONE 'America/New_York')`, filters.start)
  if (filters.end) add(`${alias}.${dateColumn} <= (?::timestamp AT TIME ZONE 'America/New_York')`, filters.end)
  if (filters.platform) add('p.platform_code = ?', filters.platform)
  if (filters.zoneId) add(`${alias}.pickup_zone_id = ?`, filters.zoneId)
  return { sql: clauses.length ? ` WHERE ${clauses.join(' AND ')}` : '', values }
}

