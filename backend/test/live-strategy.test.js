import test from 'node:test'
import assert from 'node:assert/strict'
import {detectSignals} from '../src/live-strategy.js'

test('runtime demand gap is labelled as synthetic observation',()=>{
  const signals=detectSignals({waiting_requests:5,available_drivers:1,finished:0,cancelled:0,incident_types:[]})
  assert.deepEqual(signals.find(x=>x[0]==='demand_gap'),['demand_gap',5,'OBSERVED_SYNTHETIC'])
})

test('injected supply metrics are labelled as scenario input',()=>{
  const signals=detectSignals({waiting_requests:5,available_drivers:1,incident_types:['demand_surge']})
  assert.equal(signals.find(x=>x[0]==='demand_gap')[2],'SCENARIO_INJECTED')
  assert.equal(signals.find(x=>x[0]==='incident_demand_surge')[2],'SCENARIO_INJECTED')
})

test('cancellation trigger requires enough completed observations',()=>{
  assert.equal(detectSignals({finished:4,cancelled:2}).some(x=>x[0]==='cancellation_spike'),false)
  assert.equal(detectSignals({finished:8,cancelled:2}).some(x=>x[0]==='cancellation_spike'),true)
})
