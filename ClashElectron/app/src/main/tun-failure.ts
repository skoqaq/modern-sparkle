export function isWindowsTunStartFailureLog(line: string): boolean {
  const lower = line.toLowerCase();
  if (lower.includes('start tun') && (lower.includes('error') || lower.includes('failed'))) {
    return true;
  }
  if (
    lower.includes('wintun') &&
    (lower.includes('not found') || lower.includes('cannot find') || lower.includes('failed'))
  ) {
    return true;
  }
  if (lower.includes('access is denied') && (lower.includes('tun') || lower.includes('wintun'))) {
    return true;
  }
  return false;
}

export interface TunFailureWatch {
  cancel(): void;
}

/** Scan log lines after enabling TUN; cancel before disabling or re-applying. */
export function scheduleTunFailureWatch(
  delayMs: number,
  readRecentLines: () => string[],
  onFailure: (sample: string) => void,
): TunFailureWatch {
  let cancelled = false;
  const timer = setTimeout(() => {
    if (cancelled) return;
    for (const line of readRecentLines()) {
      if (isWindowsTunStartFailureLog(line)) {
        onFailure(line);
        break;
      }
    }
  }, delayMs);
  return {
    cancel() {
      cancelled = true;
      clearTimeout(timer);
    },
  };
}