import type { ProfileItem } from '@shared/types';
import { CronSchedule } from './profile-cron';

export function parseProfileCron(rule: string): CronSchedule | undefined {
  const trimmed = rule.trim();
  if (!trimmed) return undefined;
  try {
    return CronSchedule.parse(trimmed);
  } catch {
    return undefined;
  }
}

/** Native/Modern parity: interval hours since mtime, optional UNIX cron on local clock. */
export function profileRefreshDue(
  item: ProfileItem,
  mtimeMs: number,
  now: Date = new Date(),
): boolean {
  if (item.interval && item.interval > 0) {
    const hours = (now.getTime() - mtimeMs) / (3600 * 1000);
    if (hours >= item.interval) return true;
  }
  const rule = typeof item.cron === 'string' ? item.cron.trim() : '';
  if (!rule) return false;
  const schedule = parseProfileCron(rule);
  if (!schedule) return false;
  const minute = new Date(now);
  minute.setSeconds(0, 0);
  return schedule.matches(minute);
}