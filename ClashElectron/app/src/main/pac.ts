import http from 'node:http';

export function buildDefaultPacScript(port: number, bypass?: string): string {
  const rules = (bypass ?? '')
    .split(/[\r\n;,]+/)
    .map((s) => s.trim())
    .filter((s) => s && s !== '<local>');
  const hostChecks = rules.map((pattern) => {
    const escaped = pattern
      .replace(/[\r\n\t]/g, ' ')
      .replace(/\\/g, '\\\\')
      .replace(/"/g, '\\"');
    return `shExpMatch(host, "${escaped}")`;
  });
  const bypassExpr =
    hostChecks.length > 0
      ? `if (isPlainHostName(host) || ${hostChecks.join(' || ')}) return "DIRECT";`
      : 'if (isPlainHostName(host) || shExpMatch(host, "127.*") || shExpMatch(host, "192.168.*") || shExpMatch(host, "10.*") || shExpMatch(host, "localhost")) return "DIRECT";';
  return [
    'function FindProxyForURL(url, host) {',
    `  ${bypassExpr}`,
    `  return "PROXY 127.0.0.1:${port}; SOCKS5 127.0.0.1:${port}; DIRECT";`,
    '}',
  ].join('\n');
}

export class PacServer {
  private server: http.Server | null = null;
  private boundPort = 0;

  constructor(
    private readonly getConfig: () => {
      port: number;
      bypass?: string;
      pacScript?: string;
    },
  ) {}

  get url(): string {
    return this.boundPort > 0 ? `http://127.0.0.1:${this.boundPort}/proxy.pac` : '';
  }

  async start(): Promise<string> {
    if (this.server && this.boundPort > 0) return this.url;
    return new Promise((resolve, reject) => {
      const server = http.createServer((req, res) => {
        const cleanPath = (req.url || '').split('?', 1)[0];
        if (!cleanPath.endsWith('/proxy.pac') && !cleanPath.endsWith('/pac')) {
          res.writeHead(404);
          res.end('Not Found');
          return;
        }
        const cfg = this.getConfig();
        if (!cfg.port) {
          res.writeHead(404);
          res.end('Port not configured');
          return;
        }
        const custom = cfg.pacScript?.trim();
        const body = custom
          ? custom.replace(/%mixed-port%/g, String(cfg.port))
          : buildDefaultPacScript(cfg.port, cfg.bypass);
        res.writeHead(200, {
          'Content-Type': 'application/x-ns-proxy-autoconfig; charset=utf-8',
          'Cache-Control': 'no-store',
        });
        res.end(body);
      });
      server.once('error', reject);
      server.listen(0, '127.0.0.1', () => {
        const addr = server.address();
        if (addr && typeof addr === 'object') {
          this.boundPort = addr.port;
        }
        this.server = server;
        resolve(this.url);
      });
    });
  }

  stop(): void {
    if (this.server) {
      this.server.closeAllConnections?.();
      this.server.close();
      this.server = null;
      this.boundPort = 0;
    }
  }
}
