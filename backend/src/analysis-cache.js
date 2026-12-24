// Process-local cache: a backend restart creates an empty cache.
const entries = new Map()
const MAX_ENTRIES = 160
const MAX_BYTES = 64 * 1024 * 1024
const MAX_ITEM_BYTES = 8 * 1024 * 1024
const HISTORICAL_TTL_MS = 30 * 60 * 1000
const DYNAMIC_TTL_MS = 10 * 60 * 1000
let totalBytes = 0
let dynamicGeneration = 0

const historicalPaths = new Set([
  '/api/meta/filters', '/api/overview', '/api/zones/metrics',
  '/api/zones/geojson', '/api/od', '/api/trips',
  '/api/service/funnel', '/api/service/cancellations',
  '/api/diagnostics', '/api/experiments', '/api/strategies',
  '/api/realtime/snapshot', '/api/data/catalog'
])

function category(path) {
  if (path.startsWith('/api/live/') || path.startsWith('/api/dynamic/') ||
      path === '/api/interactive/state' || path === '/api/interactive/identities') return 'dynamic'
  if (historicalPaths.has(path) || /^\/api\/zones\/\d+\/timeline$/.test(path) ||
      /^\/api\/drivers\/[^/]+\/timeline$/.test(path)) return 'historical'
  return null
}

function remove(key) {
  const old = entries.get(key)
  if (old) totalBytes -= old.bytes
  entries.delete(key)
}

export function invalidateDynamicCache() {
  dynamicGeneration += 1
  for (const [key, entry] of entries) if (entry.category === 'dynamic') remove(key)
}

export function invalidateAllAnalysisCache() {
  dynamicGeneration += 1
  entries.clear()
  totalBytes = 0
}

export function analysisCache(req, res, next) {
  if (req.method !== 'GET') {
    if (req.method === 'POST' && req.path.startsWith('/api/interactive/')) {
      res.once('finish', () => { if (res.statusCode >= 200 && res.statusCode < 300) invalidateDynamicCache() })
    }
    return next()
  }

  const kind = category(req.path)
  if (!kind) return next()
  const key = `${kind}:${req.originalUrl}`
  const hit = entries.get(key)
  if (hit && hit.expiresAt > Date.now()) {
    entries.delete(key)
    entries.set(key, hit)
    res.setHeader('X-TLC-Cache', 'HIT')
    return res.json(hit.body)
  }
  if (hit) remove(key)

  res.setHeader('X-TLC-Cache', 'MISS')
  const generation = dynamicGeneration
  const sendJson = res.json.bind(res)
  res.json = body => {
    if (res.statusCode >= 200 && res.statusCode < 300 &&
        (kind !== 'dynamic' || generation === dynamicGeneration)) {
      const bytes = Buffer.byteLength(JSON.stringify(body))
      if (bytes <= MAX_ITEM_BYTES) {
        remove(key)
        entries.set(key, { body, bytes, category: kind,
          expiresAt: Date.now() + (kind === 'dynamic' ? DYNAMIC_TTL_MS : HISTORICAL_TTL_MS) })
        totalBytes += bytes
        while (entries.size > MAX_ENTRIES || totalBytes > MAX_BYTES) remove(entries.keys().next().value)
      }
    }
    return sendJson(body)
  }
  next()
}
