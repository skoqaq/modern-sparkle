import YAML from 'yaml';
import { sanitizeYamlText } from '@shared/yaml-sanitize';
import { runJsSandbox } from './js-sandbox';

interface ParserYamlSpec {
  'prepend-rules'?: unknown[];
  'append-rules'?: unknown[];
  'prepend-proxies'?: unknown[];
  'append-proxies'?: unknown[];
  'prepend-proxy-groups'?: unknown[];
  'append-proxy-groups'?: unknown[];
  'mix-object'?: Record<string, unknown>;
}

interface ParserEntry {
  reg?: string;
  url?: string;
  yaml?: ParserYamlSpec;
  code?: string;
}

function deepMerge(
  target: Record<string, unknown>,
  patch: Record<string, unknown>,
): Record<string, unknown> {
  const out: Record<string, unknown> = { ...target };
  for (const [k, v] of Object.entries(patch)) {
    if (k === '__proto__' || k === 'constructor' || k === 'prototype') {
      continue;
    }
    const existing = Object.prototype.hasOwnProperty.call(out, k) ? out[k] : undefined;
    if (
      v &&
      typeof v === 'object' &&
      !Array.isArray(v) &&
      existing &&
      typeof existing === 'object' &&
      !Array.isArray(existing)
    ) {
      out[k] = deepMerge(
        existing as Record<string, unknown>,
        v as Record<string, unknown>,
      );
    } else {
      out[k] = v;
    }
  }
  return out;
}

function matchesParser(entry: ParserEntry, url: string): boolean {
  if (entry.url && entry.url === url) return true;
  if (entry.reg) {
    try {
      return new RegExp(entry.reg).test(url);
    } catch {
      return false;
    }
  }
  return false;
}

function runCodeParser(code: string, raw: string, url: string): string {
  try {
    const outcome = runJsSandbox({ kind: 'parser', code, raw, url });
    if (outcome.ok && typeof outcome.result === 'string' && outcome.result.trim()) {
      return outcome.result;
    }
  } catch {
    // ignore broken user parser script and keep original content
  }
  return raw;
}

export function applyParsers(url: string, content: string, parsersYaml?: string): string {
  const rawParsers = sanitizeYamlText(parsersYaml ?? '').trim();
  if (!rawParsers) return content;

  let parsedParsers: unknown;
  try {
    parsedParsers = YAML.parse(rawParsers);
  } catch {
    return content;
  }

  const list = Array.isArray((parsedParsers as { parsers?: unknown })?.parsers)
    ? ((parsedParsers as { parsers: ParserEntry[] }).parsers)
    : Array.isArray(parsedParsers)
      ? (parsedParsers as ParserEntry[])
      : [];

  const matched = list.filter(
    (e) => e && typeof e === 'object' && (e.yaml || e.code) && matchesParser(e, url),
  );
  if (matched.length === 0) return content;

  let current = sanitizeYamlText(content);
  for (const entry of matched) {
    if (entry.yaml) {
      let doc: unknown;
      try {
        doc = YAML.parse(current);
      } catch {
        continue;
      }
      if (!doc || typeof doc !== 'object' || Array.isArray(doc)) continue;
      let out = doc as Record<string, unknown>;
      const spec = entry.yaml;
      if (Array.isArray(spec['prepend-rules'])) {
        const cur = Array.isArray(out.rules) ? out.rules : [];
        out.rules = [...spec['prepend-rules'], ...cur];
      }
      if (Array.isArray(spec['append-rules'])) {
        const cur = Array.isArray(out.rules) ? out.rules : [];
        out.rules = [...cur, ...spec['append-rules']];
      }
      if (Array.isArray(spec['prepend-proxies'])) {
        const cur = Array.isArray(out.proxies) ? out.proxies : [];
        out.proxies = [...spec['prepend-proxies'], ...cur];
      }
      if (Array.isArray(spec['append-proxies'])) {
        const cur = Array.isArray(out.proxies) ? out.proxies : [];
        out.proxies = [...cur, ...spec['append-proxies']];
      }
      if (Array.isArray(spec['prepend-proxy-groups'])) {
        const cur = Array.isArray(out['proxy-groups']) ? out['proxy-groups'] : [];
        out['proxy-groups'] = [...spec['prepend-proxy-groups'], ...cur];
      }
      if (Array.isArray(spec['append-proxy-groups'])) {
        const cur = Array.isArray(out['proxy-groups']) ? out['proxy-groups'] : [];
        out['proxy-groups'] = [...cur, ...spec['append-proxy-groups']];
      }
      if (
        spec['mix-object'] &&
        typeof spec['mix-object'] === 'object' &&
        !Array.isArray(spec['mix-object'])
      ) {
        out = deepMerge(out, spec['mix-object']);
      }
      current = YAML.stringify(out);
    }
    if (typeof entry.code === 'string' && entry.code.trim()) {
      current = runCodeParser(entry.code, current, url);
    }
  }

  return current;
}
