const base=import.meta.env.VITE_API_BASE_URL || 'http://127.0.0.1:3000/api'

export function queryString(filters={}) {
  const params=new URLSearchParams()
  for(const [key,value] of Object.entries(filters)) if(value!==''&&value!==null&&value!==undefined) params.set(key,value)
  return params.toString()?`?${params}`:''
}

export async function api(path,filters) {
  const response=await fetch(`${base}${path}${queryString(filters)}`)
  const body=await response.json().catch(()=>({}))
  if(!response.ok) throw new Error(body.error?.message || `请求失败 ${response.status}`)
  return body
}

export async function apiPost(path,payload={}) {
  const response=await fetch(`${base}${path}`,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(payload)})
  const body=await response.json().catch(()=>({}))
  if(!response.ok) throw new Error(body.error?.message || `请求失败 ${response.status}`)
  return body
}

export async function apiPatch(path,payload={}) {
  const response=await fetch(`${base}${path}`,{method:'PATCH',headers:{'content-type':'application/json'},body:JSON.stringify(payload)})
  const body=await response.json().catch(()=>({}))
  if(!response.ok) throw new Error(body.error?.message || `请求失败 ${response.status}`)
  return body
}

export { base }

