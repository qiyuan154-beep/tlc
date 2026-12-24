import test from 'node:test'
import assert from 'node:assert/strict'

// 预置规则卡片已移除，实时策略页只保留 AI 解读流。
// 此文件保留给后续快照/节流逻辑的无数据库单元测试。
test('AI live strategy module loads without side effects', async () => {
  const mod = await import('../src/live-strategy.js')
  assert.equal(typeof mod.noteRuntimeAdvanced, 'function')
  assert.equal(typeof mod.initLiveStrategyStorage, 'function')
})
