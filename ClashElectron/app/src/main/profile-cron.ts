/** 5-field cron (robfig/cron standard); mirrors ClashModern `cronx.rs`. */

const MONTH_NAMES: ReadonlyArray<readonly [number, string]> = [
  [1, 'jan'],
  [2, 'feb'],
  [3, 'mar'],
  [4, 'apr'],
  [5, 'may'],
  [6, 'jun'],
  [7, 'jul'],
  [8, 'aug'],
  [9, 'sep'],
  [10, 'oct'],
  [11, 'nov'],
  [12, 'dec'],
];

const DOW_NAMES: ReadonlyArray<readonly [number, string]> = [
  [0, 'sun'],
  [1, 'mon'],
  [2, 'tue'],
  [3, 'wed'],
  [4, 'thu'],
  [5, 'fri'],
  [6, 'sat'],
];

function parseValue(token: string, names: ReadonlyArray<readonly [number, string]>): number {
  const lower = token.trim().toLowerCase();
  for (const [value, name] of names) {
    if (name === lower) return value;
  }
  const n = Number(lower);
  if (!Number.isInteger(n)) throw new Error(`invalid cron value ${token}`);
  return n;
}

function parseField(
  spec: string,
  min: number,
  max: number,
  names: ReadonlyArray<readonly [number, string]>,
): number[] {
  const values: number[] = [];
  for (const part of spec.split(',')) {
    const trimmed = part.trim();
    if (!trimmed) throw new Error(`empty cron field entry in ${spec}`);
    const slash = trimmed.indexOf('/');
    const step = slash >= 0 ? Number(trimmed.slice(slash + 1)) : 1;
    if (!Number.isInteger(step) || step <= 0) throw new Error(`invalid step in ${spec}`);
    const range = slash >= 0 ? trimmed.slice(0, slash) : trimmed;
    let lo: number;
    let hi: number;
    if (range === '*') {
      lo = min;
      hi = max;
    } else if (range.includes('-')) {
      const dash = range.indexOf('-');
      lo = parseValue(range.slice(0, dash), names);
      hi = parseValue(range.slice(dash + 1), names);
      if (lo > hi) throw new Error(`descending range ${range} in ${spec}`);
    } else {
      const v = parseValue(range, names);
      lo = v;
      // robfig/cron semantics (Native + Modern agree): a single value with a
      // step ("0/30", "5 2/6") expands from that value through the field max.
      hi = slash >= 0 ? max : v;
    }
    let v = lo;
    while (v <= hi) {
      if (v < min || v > max) throw new Error(`value ${v} out of range in ${spec}`);
      if (!values.includes(v)) values.push(v);
      const next = v + step;
      if (next > max) break;
      v = next;
    }
  }
  values.sort((a, b) => a - b);
  return values;
}

export class CronSchedule {
  private constructor(
    private readonly minute: number[],
    private readonly hour: number[],
    private readonly dom: number[],
    private readonly month: number[],
    private readonly dow: number[],
    private readonly domWildcard: boolean,
    private readonly dowWildcard: boolean,
  ) {}

  static parse(spec: string): CronSchedule {
    const fields = spec.trim().split(/\s+/);
    if (fields.length !== 5) {
      throw new Error(
        `expected 5 fields (minute hour day month weekday), got ${fields.length}`,
      );
    }
    const minute = parseField(fields[0], 0, 59, []);
    const hour = parseField(fields[1], 0, 23, []);
    const dom = parseField(fields[2], 1, 31, []);
    const month = parseField(fields[3], 1, 12, MONTH_NAMES);
    const dow = parseField(fields[4], 0, 6, DOW_NAMES);
    return new CronSchedule(
      minute,
      hour,
      dom,
      month,
      dow,
      fields[2] === '*',
      fields[4] === '*',
    );
  }

  /** Match local civil clock at minute precision (seconds cleared). */
  matches(local: Date): boolean {
    const minute = local.getMinutes();
    const hour = local.getHours();
    const dom = local.getDate();
    const month = local.getMonth() + 1;
    const dow = local.getDay();
    const monthOk = this.month.includes(month);
    let dayOk: boolean;
    if (this.domWildcard && this.dowWildcard) {
      dayOk = true;
    } else if (this.domWildcard) {
      dayOk = this.dow.includes(dow);
    } else if (this.dowWildcard) {
      dayOk = this.dom.includes(dom);
    } else {
      dayOk = this.dom.includes(dom) || this.dow.includes(dow);
    }
    return this.minute.includes(minute) && this.hour.includes(hour) && monthOk && dayOk;
  }
}