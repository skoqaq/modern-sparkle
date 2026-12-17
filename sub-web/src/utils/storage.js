export function removeLocalStorageItem(key) {
  try {
    localStorage.removeItem(key)
  } catch {
    // 浏览器可能禁止存储，表单仍然可用。
  }
}

export function getLocalStorageItem(key) {
  try {
    const data = JSON.parse(localStorage.getItem(key))
    if (data && data.expire > Date.now() && typeof data.value === 'string') return data.value
  } catch {
    // 丢弃失效或无法读取的缓存。
  }
  removeLocalStorageItem(key)
  return ''
}

export function setLocalStorageItem(key, value, ttl) {
  const setTime = Date.now()
  try {
    localStorage.setItem(key, JSON.stringify({ setTime, ttl, expire: setTime + ttl * 1000, value }))
  } catch {
    // 隐私模式或存储空间不足时跳过缓存。
  }
}
