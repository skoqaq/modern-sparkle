import { describe, expect, it } from 'vitest';
import { CronSchedule } from '../src/main/profile-cron';
import { profileRefreshDue } from '../src/main/profile-refresh';
import { catalogIndexByTime } from '../src/main/profiles';
import type { ProfileItem } from '../src/shared/types';

function local(y: number, m: number, d: number, h: number, mi: number): Date {
  return new Date(y, m - 1, d, h, mi, 0, 0);
}

describe('profile download targeting', () => {
  it('resolves profile row by stable time after catalog reorder', () => {
    const a: ProfileItem = { time: '111.yml', name: 'A' };
    const b: ProfileItem = { time: '222.yml', name: 'B' };
    const before = { files: [a, b], index: 0 };
    const after = { files: [b, a], index: 1 };
    expect(catalogIndexByTime(before, '111.yml')).toBe(0);
    expect(catalogIndexByTime(after, '111.yml')).toBe(1);
    expect(catalogIndexByTime(after, '222.yml')).toBe(0);
  });
});

describe('profile refresh schedule', () => {
  it('interval uses mtime hours', () => {
    const item: ProfileItem = { time: 'a.yml', name: 'a', interval: 1 };
    const now = local(2026, 12, 1, 3, 0);
    const old = now.getTime() - 2 * 3600 * 1000;
    expect(profileRefreshDue(item, old, now)).toBe(true);
    expect(profileRefreshDue(item, now.getTime() - 30 * 60 * 1000, now)).toBe(false);
  });

  it('cron matches local civil clock', () => {
    const item: ProfileItem = { time: 'a.yml', name: 'a', cron: '0 9 * * *' };
    const old = 0;
    expect(profileRefreshDue(item, old, local(2026, 12, 1, 8, 0))).toBe(false);
    expect(profileRefreshDue(item, old, local(2026, 12, 1, 9, 0))).toBe(true);
    expect(profileRefreshDue(item, old, local(2026, 12, 1, 9, 30))).toBe(false);
  });

  it('rejects invalid minute in cron', () => {
    const item: ProfileItem = { time: 'a.yml', name: 'a', cron: '60 * * * *' };
    expect(profileRefreshDue(item, 0, local(2026, 12, 1, 9, 0))).toBe(false);
  });

  it('cron weekday names', () => {
    const s = CronSchedule.parse('*/15 9-17 * * mon-fri');
    expect(s.matches(local(2026, 12, 7, 9, 0))).toBe(true);
    expect(s.matches(local(2026, 12, 6, 9, 0))).toBe(false);
  });
});