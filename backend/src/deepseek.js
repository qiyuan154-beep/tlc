// DeepSeek（OpenAI 兼容协议）共享调用模块。
// 支持 .env 覆盖：DEEPSEEK_API_KEY / DEEPSEEK_BASE_URL / DEEPSEEK_MODEL。
// 也兼容其他 OpenAI 兼容平台（如硅基流动、OpenRouter），只需改 BASE_URL 与 MODEL。
import { z } from 'zod'

export function aiConfigured () {
  return Boolean(process.env.DEEPSEEK_API_KEY)
}

export function aiModel () {
  return process.env.DEEPSEEK_MODEL || 'deepseek-chat'
}

const findingSchema = z.object({
  dimension: z.string().max(60),
  finding: z.string().max(600),
  evidence: z.string().max(400)
})
const actionSchema = z.object({
  priority: z.coerce.number().int().min(1).max(5),
  target: z.string().max(160),
  action: z.string().max(600),
  review_after: z.string().max(100)
})
const outputSchema = z.object({
  summary: z.string().max(3000),
  window_analysis: z.array(findingSchema).max(8).default([]),
  current_analysis: z.array(findingSchema).max(8).default([]),
  // 兼容已保存的旧版文字建议；新生成结果使用结构化行动项。
  key_findings: z.array(z.string().max(500)).max(8).default([]),
  actions: z.array(z.union([z.string().max(500), actionSchema])).max(8).default([]),
  caveats: z.array(z.string().max(500)).max(8).default([])
})

/**
 * 调用 DeepSeek 并校验 JSON 输出。
 * systemPrompt 必须要求输出 JSON（json_object 模式的硬性要求）。
 */
export async function callDeepSeek ({ systemPrompt, userPayload, maxTokens = 1600, timeoutMs = 60000 }) {
  if (!aiConfigured()) {
    const err = new Error('未配置 AI：请在 .env 设置 DEEPSEEK_API_KEY 后重启后端')
    err.status = 503
    throw err
  }
  const controller = new AbortController()
  const timeout = setTimeout(() => controller.abort(), timeoutMs)
  try {
    const response = await fetch(`${process.env.DEEPSEEK_BASE_URL || 'https://api.deepseek.com'}/chat/completions`, {
      method: 'POST',
      signal: controller.signal,
      headers: { Authorization: `Bearer ${process.env.DEEPSEEK_API_KEY}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model: aiModel(),
        temperature: 0.2,
        max_tokens: maxTokens,
        response_format: { type: 'json_object' },
        messages: [
          { role: 'system', content: systemPrompt },
          { role: 'user', content: typeof userPayload === 'string' ? userPayload : JSON.stringify(userPayload) }
        ]
      })
    })
    if (!response.ok) {
      const detail = await response.text().catch(() => '')
      const err = new Error(`AI 接口 HTTP ${response.status}：${detail.slice(0, 300)}`)
      err.status = 502
      throw err
    }
    const raw = await response.json()
    const message = raw.choices?.[0]?.message
    // 兼容 reasoning 模型：内容可能在 content 为空时仅有 reasoning_content，提示调大 max_tokens。
    const content = message?.content
    if (!content?.trim()) {
      const err = new Error(`AI 返回空内容（finish_reason=${raw.choices?.[0]?.finish_reason || '未知'}）。若使用 reasoning 模型，请调大 max_tokens 或改用 deepseek-chat`)
      err.status = 502
      throw err
    }
    return outputSchema.parse(JSON.parse(content))
  } finally {
    clearTimeout(timeout)
  }
}
