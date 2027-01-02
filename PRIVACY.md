# Privacy Policy and Outbound Network Inventory

This document describes what data Clash for Windows (`2027.01.001` family: `ClashElectron/`, `ClashNative/`, `ClashModern/`, and `sub-web/`) accesses locally and which external endpoints it contacts.

## Local-First Principle

All profiles, subscription catalogs, settings, logs, and runtime state stay on your device under the product's home directory and the shared legacy catalog (`~/.config/clash/profiles`). The repository and its official builds do not operate any central user telemetry server.

## Outbound Network Endpoints

| Purpose | Endpoint | Products | Trigger |
| --- | --- | --- | --- |
| Mihomo core update check / download | `https://api.github.com/repos/MetaCubeX/mihomo/releases/latest`, `https://github.com/MetaCubeX/mihomo/releases/latest/download/version.txt`, and `https://github.com/MetaCubeX/mihomo/releases/download/...` | `ClashElectron`, `ClashModern` | User-initiated core update check or download (`ClashModern` verifies SHA-256 digests before unpacking) |
| GeoIP database update (`Country.mmdb`) | `https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/country.mmdb` (MetaCubeX / MaxMind-format `GeoLite2-Country.mmdb` compatible) | `ClashNative`, `ClashModern` (bundled/updated in `ClashElectron`) | User-initiated GeoIP update or missing database fetch |
| Proxy delay / latency check | `https://www.gstatic.com/generate_204` (configurable via `latencyUrl`) | `ClashElectron`, `ClashNative`, `ClashModern` | Manual or periodic proxy latency test |
| Subscription & rule-provider fetches | User-configured HTTP(S) subscription/provider URLs | `ClashElectron`, `ClashNative`, `ClashModern` | User import, manual refresh, or scheduled auto-update |
| External web dashboards | Operator- or user-configured dashboard URL (e.g. Metacubexd / Yacd) | `ClashElectron`, `ClashNative`, `ClashModern` | User opens an external dashboard; third-party web pages may make their own requests and are outside our control |
| Remote ACL4SSR config presets (`sub-web`) | `https://cdn.jsdelivr.net/gh/ACL4SSR/ACL4SSR@master/...` | `sub-web` (separate static frontend) | Only when the user selects a remote preset in `sub-web` and generates/submits a conversion request |
| Optional crash reporting (Sentry) | Configured Sentry DSN | `ClashNative` only (`ClashModern` omits Sentry) | Disabled by default: `defaultSentryDSN` in `ClashNative/bridge/sentry.go` is empty (`""`) in the repository and CI builds; when a fork supplies a DSN, outbound events pass through string scrubbing (`scrubSentryString`) |

## Backups and Encryption

Exported backup archives contain profile YAML, subscription URLs, and client settings. Currently, built-in client backup archives are written in plaintext (unencrypted ZIP/archive) rather than encrypted by default.

- Treat exported backup files as sensitive credentials.
- Before storing backups in cloud drives or sharing them across devices, encrypt them with an external tool such as [`age`](https://age-encryption.org/) v1 (optional passphrase or recipient-key encryption).

## Disabling Background Networking

To minimize or stop automatic outbound requests:

- **Disable subscription auto-update** in each profile's update settings (set update interval to manual / `0`).
- **Avoid automatic latency checks** or switch `latencyUrl` to a self-hosted HTTP(S) endpoint you control.
- **Do not trigger core or GeoIP updates** unless you want to contact GitHub release endpoints; bundled `Country.mmdb` works offline.
- **Do not pass a Sentry DSN** when building or running `ClashNative` (official/CI builds already ship with `defaultSentryDSN = ""`).
- **Avoid opening external dashboards** if you do not want a browser/webview contacting third-party origins; prefer the built-in client UI.
