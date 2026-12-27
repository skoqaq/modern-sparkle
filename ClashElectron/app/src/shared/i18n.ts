import zhCN from '../../../zh-CN.json';
import type { Locale } from './types';

const dict: Record<string, string> = zhCN;

export function translate(key: string, locale: Locale): string {
  if (locale === 'zh-CN') {
    return dict[key] ?? key;
  }
  return key;
}
