export function canEnableTun(opts: {
  isolatedHome: boolean;
  mode: string;
  serviceState: string;
}): boolean {
  if (opts.isolatedHome) return true;
  return opts.mode === 'service' && opts.serviceState === 'running';
}
