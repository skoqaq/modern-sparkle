import { processSubUrl } from './formatters'

export function validateSubUrl(source) {
  const normalized = typeof source === 'string' ? processSubUrl(source) : ''
  if (!normalized) return { valid: false, message: '请输入订阅链接' }
  const items = normalized.split('|')
  for (const [index, item] of items.entries()) {
    // 具体节点协议由转换后端决定，同时允许已有的 Base64 订阅。
    const scheme = /^[a-z][a-z0-9+.-]*:\/\/\S+$/i.test(item)
    let valid = scheme || /^[a-z0-9+/=_-]+$/i.test(item)
    if (/^https?:/i.test(item)) {
      try { valid = scheme && !!new URL(item).hostname } catch { valid = false }
    }
    if (!valid) return { valid: false, message: `第 ${index + 1} 项格式不正确` }
  }
  return { valid: true }
}

export function validateForm(form) {
  return validateSubUrl(form.sourceSubUrl).valid &&
    typeof form.clientType === 'string' && form.clientType.trim() !== ''
}
