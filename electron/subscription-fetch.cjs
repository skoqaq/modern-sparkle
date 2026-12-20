const fs = require('node:fs');
const http = require('node:http');
const https = require('node:https');
const net = require('node:net');
const path = require('node:path');
const axios = require('axios');

function isLoopbackHost(hostname) {
  const clean = String(hostname || '').replace(/^\[|\]$/g, '').toLowerCase();
  if (!clean || clean === 'localhost') return true;
  if (net.isIP(clean)) {
    return clean === '127.0.0.1' || clean.startsWith('127.') || clean === '::1';
  }
  return false;
}

function parseHeaderLines(raw) {
  const out = {};
  for (const line of String(raw || '').split(/\r?\n/)) {
    const idx = line.indexOf(':');
    if (idx <= 0) continue;
    const key = line.slice(0, idx).trim();
    const val = line.slice(idx + 1).trim();
    if (key) out[key] = val;
  }
  return out;
}

function mergeHeadersCaseInsensitive(...maps) {
  const byLower = new Map();
  for (const map of maps) {
    if (!map || typeof map !== 'object') continue;
    for (const [k, v] of Object.entries(map)) {
      const key = String(k || '').trim();
      if (!key || v === undefined || v === null) continue;
      byLower.set(key.toLowerCase(), [key, String(v).trim()]);
    }
  }
  let forceDirect = false;
  const headers = {};
  for (const [lower, [key, val]] of byLower.entries()) {
    if (lower === 'x-cfw-proxy') {
      if (val.toLowerCase() === 'direct') forceDirect = true;
      continue;
    }
    headers[key] = val;
  }
  return { headers, forceDirect };
}

function sanitizeText(raw) {
  let text = Buffer.isBuffer(raw) ? raw.toString('utf8') : String(raw ?? '');
  if (text.charCodeAt(0) === 0xFEFF) text = text.slice(1);
  return text;
}

function isUnsafeAllowed(rawUrl, settings, yamlLib) {
  const raw = settings?.unsafeURLsText;
  if (!raw || !yamlLib) return false;
  try {
    const parsed = yamlLib.parse(raw);
    const urls = Array.isArray(parsed?.urls) ? parsed.urls : [];
    return urls.includes(rawUrl);
  } catch {
    return false;
  }
}

function extractFilename(disposition, fallback) {
  if (!disposition) return fallback;
  const raw = String(disposition);
  const star = /filename\*=(?:UTF-8''|utf-8'')?([^;\r\n]+)/i.exec(raw);
  if (star?.[1]) {
    try {
      const decoded = decodeURIComponent(star[1].trim().replace(/^["']|["']$/g, ''));
      if (decoded) return path.basename(decoded);
    } catch {}
  }
  const plain = /filename="?([^";\r\n]+)"?/i.exec(raw);
  if (plain?.[1]?.trim()) {
    return path.basename(plain[1].trim());
  }
  return fallback;
}

function clampInterval(raw) {
  const n = parseInt(raw, 10);
  if (!Number.isFinite(n) || n < 0) return 0;
  return Math.min(n, 8760);
}

function validateYaml(raw, yamlLib) {
  const text = sanitizeText(raw);
  if (!text.trim()) throw Error('Subscription returned an empty configuration.');
  if (yamlLib && typeof yamlLib.parse === 'function') {
    const doc = yamlLib.parse(text, { prettyErrors: true, strict: false });
    if (!doc || typeof doc !== 'object' || Array.isArray(doc)) {
      throw Error('This profile could not be parsed as a valid YAML mapping.');
    }
  }
  return text;
}

function resolveLocalProxyPort(portOrPath, yamlLib) {
  if (typeof portOrPath === 'number' && portOrPath > 0 && portOrPath <= 65535) return portOrPath;
  if (typeof portOrPath === 'string' && portOrPath && yamlLib) {
    try {
      const cfg = yamlLib.parse(fs.readFileSync(path.join(portOrPath, 'config.yaml'), 'utf8'));
      const p = Number(cfg?.['mixed-port'] || cfg?.port || 0);
      if (p > 0 && p <= 65535) return p;
    } catch {}
  }
  return 0;
}

async function fetch(rawUrl, reqOptions = {}, profileHeadersStr = '', settings = {}, yamlLib = null, proxyHint = 0) {
  const localProxyPort = resolveLocalProxyPort(proxyHint, yamlLib);
  let parsedUrl;
  try {
    parsedUrl = new URL(rawUrl);
  } catch {
    throw Error('Enter a valid HTTP or HTTPS subscription URL.');
  }
  if (parsedUrl.protocol !== 'http:' && parsedUrl.protocol !== 'https:') {
    throw Error('Enter an HTTP or HTTPS subscription URL.');
  }

  let globalHeaders = {};
  if (settings?.headersText && yamlLib) {
    try {
      const parsed = yamlLib.parse(settings.headersText);
      if (parsed?.headers && typeof parsed.headers === 'object') globalHeaders = parsed.headers;
    } catch {}
  }
  const profileHeaders = parseHeaderLines(profileHeadersStr);
  const { headers, forceDirect } = mergeHeadersCaseInsensitive(
    { 'User-Agent': 'clash.meta', Pragma: 'no-cache' },
    globalHeaders,
    profileHeaders
  );

  const allowInsecure = isUnsafeAllowed(rawUrl, settings, yamlLib);
  const directOnly = forceDirect || isLoopbackHost(parsedUrl.hostname);

  const runRequest = async (useLocalProxy) => {
    const config = {
      ...reqOptions,
      adapter: 'http',
      headers,
      timeout: 35000,
      maxContentLength: 32 * 1024 * 1024,
      maxBodyLength: 32 * 1024 * 1024,
      responseType: 'text',
      validateStatus: () => true,
      transformResponse: [(d) => d]
    };
    if (useLocalProxy && localProxyPort > 0) {
      config.proxy = { protocol: 'http', host: '127.0.0.1', port: Number(localProxyPort) };
    } else {
      config.proxy = false;
      config.httpAgent = new http.Agent({ keepAlive: true });
      config.httpsAgent = new https.Agent({ keepAlive: true, rejectUnauthorized: !allowInsecure });
    }
    const res = await axios.get(rawUrl, config);
    const body = sanitizeText(res.data);
    if (res.status < 200 || res.status >= 300) {
      const err = Error(`HTTP Response Status Code(${res.status})`);
      err.status = res.status;
      throw err;
    }
    if (!body.trim()) {
      throw Error('Subscription returned an empty response (0 bytes).');
    }
    return { status: res.status, headers: res.headers || {}, data: body };
  };

  try {
    return await runRequest(false);
  } catch (directError) {
    if (!directOnly && localProxyPort > 0 && localProxyPort <= 65535) {
      try {
        return await runRequest(true);
      } catch {
        throw directError;
      }
    }
    throw directError;
  }
}

module.exports = { fetch, validateYaml, extractFilename, clampInterval };
