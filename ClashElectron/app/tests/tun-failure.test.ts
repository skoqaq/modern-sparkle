import { describe, expect, it, vi } from 'vitest';
import {
  isWindowsTunStartFailureLog,
  scheduleTunFailureWatch,
} from '../src/main/tun-failure';

describe('windows tun failure logs', () => {
  it('detects common startup failures', () => {
    expect(isWindowsTunStartFailureLog('level=error msg="Start TUN listening error: access is denied"')).toBe(
      true,
    );
    expect(isWindowsTunStartFailureLog('wintun.dll not found')).toBe(true);
    expect(isWindowsTunStartFailureLog('level=info msg="tun enabled"')).toBe(false);
  });

  it('cancels scheduled watch without firing', () => {
    vi.useFakeTimers();
    const onFailure = vi.fn();
    const watch = scheduleTunFailureWatch(
      5000,
      () => ['level=error msg="Start TUN listening error: boom"'],
      onFailure,
    );
    watch.cancel();
    vi.advanceTimersByTime(6000);
    expect(onFailure).not.toHaveBeenCalled();
    vi.useRealTimers();
  });
});