import test from 'node:test'
import assert from 'node:assert/strict'
import { parseFilters, where } from '../src/filters.js'

test('valid filters become parameterized SQL', () => {
  const parsed=parseFilters({start:'2025-01-01',platform:'UBER',zoneId:'161'})
  const result=where(parsed)
  assert.match(result.sql,/\$1/); assert.equal(result.values.length,3); assert.ok(!result.sql.includes('UBER'))
})

test('invalid date range is rejected', () => {
  assert.throws(()=>parseFilters({start:'2025-02-01',end:'2025-01-01'}))
})

