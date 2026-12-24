const zone='America/New_York'
const parts=(value,options={})=>Object.fromEntries(new Intl.DateTimeFormat('en-CA',{timeZone:zone,hour12:false,...options}).formatToParts(new Date(value)).filter(x=>x.type!=='literal').map(x=>[x.type,x.value]))

export function nyLabel(value,withDate=true){
  if(!value)return '—'
  return new Intl.DateTimeFormat('zh-CN',{timeZone:zone,hour12:false,...(withDate?{month:'2-digit',day:'2-digit'}:{}),hour:'2-digit',minute:'2-digit'}).format(new Date(value))
}

export function nyClockLabel(value){
  if(!value)return '—'
  return new Intl.DateTimeFormat('zh-CN',{timeZone:zone,hour12:false,year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',second:'2-digit'}).format(new Date(value))
}

export function toNyInput(value){
  if(!value)return ''
  const p=parts(value,{year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit'})
  return `${p.year}-${p.month}-${p.day}T${p.hour==='24'?'00':p.hour}:${p.minute}`
}

export function shiftWallTime(value,hours){
  if(!value)return ''
  const d=new Date(`${value}:00Z`);d.setUTCHours(d.getUTCHours()+hours)
  return d.toISOString().slice(0,16)
}

export function focusHour(filters,instant){
  const start=toNyInput(instant)
  filters.start=start;filters.end=shiftWallTime(start,1)
}

export {zone as nyTimeZone}

