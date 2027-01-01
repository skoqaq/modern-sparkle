# Binary policy provenance and verification model

Status: phase-2 hardening of the phase-1 signing policy gate (`tools/binary-policy.json`,
`ClashElectron/sign-policy.ps1`, `tools/verify-binary-policy.ps1`)
Date: 2027-01-02

## What the manifest now guarantees

`tools/binary-policy.json` (schema 2) is the single fail-closed allowlist for every PE,
catalog and script file that may enter a signed or published output. Classification
(`Get-CfwBinaryDecision`) resolves in this order:

1. **third-party** — matched by file name AND exact SHA-256. `signature: preserve`
   entries additionally require a valid, timestamped upstream Authenticode signature from
   a pinned signer thumbprint; `signature: hash-only` entries require only the pinned
   hash. A hash mismatch is a hard failure, never a downgrade.
2. **project-derived** (`mihomo.exe`) — requires identity evidence, never just the name:
   - a pre-branding hash equal to a pinned `upstreamHashes` entry (per architecture,
     each carrying the source URL and the whole-archive SHA-256), or
   - a `mihomo.exe.provenance.json` record written by `brand-core.ps1` whose
     `preBrandSha256` is a pinned upstream hash and whose `postBrandSha256` equals the
     file on disk.
   Size bounds (`minBytes`/`maxBytes`) must hold in both cases.
3. **first-party** — a `firstPartyPatterns` match, where each PE pattern carries
   `minBytes`/`maxBytes` size bounds and, for staged trees, `expectedRelPaths` placement
   rules. A tiny file with a trusted name is refused.

## Branding provenance flow (mihomo)

`brand-core.ps1` refuses to run `rcedit` until the staged core's hash is verified:

- `prepare.ps1` extracts the pinned mihomo archive (already SHA-256-checked against the
  manifest), computes the inner EXE hash, compares it to the manifest's
  `upstreamHashes[arch]`, and passes it as `-ExpectedUpstreamSha256`.
- `ClashElectron/maintenance.ps1` (in-app core update) passes the hash of the candidate
  it extracted from a release zip whose whole-archive digest was verified against GitHub
  release metadata (`-UpstreamSource` records the URL).
- `ClashModern/tools/package-windows.ps1` brands via the same script, which falls back to
  the manifest's pinned upstream hashes when no explicit hash is passed.
- After branding, a `<binary>.provenance.json` record (pre/post hash, upstream source,
  publisher, UTC time) is written next to the binary; `Get-CfwBinaryDecision` trusts a
  branded core only through that chain.

## Verification-time evidence (TOCTOU)

`Invoke-CfwSignFile` never lets signtool touch the file that was classified. It copies the
file to a sibling staging file, re-checks the copy's SHA-256 against the hash the policy
decision was made on (`-ExpectedSha256`, threaded through `ClashElectron/sign.ps1`,
`ClashNative/tools/sign.ps1` and `sign-bundle.ps1`), signs the copy, verifies the
signature, and atomically `File.Replace`s it back. A file swapped between classification
and signing therefore signs the vetted bytes. Batch signing via `win-sign-helper` cannot
use the staging trick; it is mitigated by post-sign re-verification in
`sign-runtime.ps1` / `sign-bundle.ps1` (a swapped-in file would carry an unapproved or
absent signature and fail the final loop).

## Bypass records

Every path that can produce output without the full policy signature set writes a
machine-readable `SIGNING-BYPASS.json` (schema 1: reason, UTC time, host, per-file SHA-256)
next to the output:

| Entry point | Bypass trigger | Record location |
| --- | --- | --- |
| `ClashElectron/prepare.ps1 -SkipSign` | explicit flag | `.build/packages/SIGNING-BYPASS.json` |
| `sign-runtime.ps1` under `CFW_SIGN_BACKEND=ssign` | `.ps1` files ssign cannot sign | stage root |
| `ClashElectron/sign.ps1` / `ClashNative/tools/sign.ps1` under ssign | non-PE (`.ps1`/`.cat`) | next to the file |
| `ClashNative/tools/sign-bundle.ps1` under ssign | `.ps1` files | bundle root |
| `ClashModern/tools/package-windows.ps1` with `-SkipSign` or no certificate | unsigned installer/zip | bundle root (ships inside the package) |
| maintenance core update without a signing certificate | `sign.ps1` skipped | not yet recorded (end-user machine; candidate is staged, not published) |

`tools/verify-binary-policy.ps1 -Authenticode -RequireBypassRecords` fails when any
unsigned first-party PE lacks a covering record.

## Dry-run Authenticode audit

`tools/verify-binary-policy.ps1 -Authenticode` performs signature verification only
(`Get-AuthenticodeSignature`): it fails on invalid/unapproved/SHA-1 signatures and
missing timestamps, accepts `NotSigned` first-party files (builds sign later), and never
signs anything. `-PlacementAudit` additionally enforces `expectedRelPaths` on staged
trees. `-Exclude` documents transitive pins (e.g. the legacy `common/tun2socks` payload
pinned transitively by the verified `cfw-0.20.21-base.zip` digest in `release.yml`).

## Provenance sources (summary)

See `sourceProvenance` in `tools/binary-policy.json`. Upstream-verified on 2027-01-02:
Electron 45.8.3 win32 x64/arm64 zips (GitHub releases), Flutter 3.50.4 engine artifacts
for windows-x64 and windows-arm64 (`flutter_infra_release`, engine
`9cd60c2018612c4602571f959abc20236181c996`), mihomo 1.19.36 amd64/arm64 archives (inner
EXE hashes pinned in `projectDerived`), and cross-checks against existing pins (flutter
x64 hash matched exactly; mihomo zip hashes matched `prepare.ps1`/`release.yml` pins).

Partial provenance (explicitly flagged in the manifest): the MSVC CRT x64 DLLs. The
`vc_redist.x64.exe` burn bundle cannot be extracted offline, so their hashes were taken
from the Microsoft-distributed VC Redist payload and verified via embedded, timestamped
Microsoft Authenticode signatures. They are marked
`verified-from-microsoft-catalog-signature`, not `verified-from-upstream`; the manifest
records the refresh procedure for a CI job with extraction capability. Windows ARM64 CRT
entries are deliberately absent (marked `not-required`) because no ARM64 bundle currently
redistributes them — the manifest warns that this must be pinned before that changes.

## Residual weaknesses (documented honestly)

- First-party identification rests on name + size bounds (+ placement when a staging
  context exists). Size bounds are coarse sanity checks, not identity: a purpose-built
  PE of plausible size placed at an expected relative path would still classify as
  first-party and could be signed. The practical mitigation is that every real first-party
  file is produced inside the pipeline immediately before signing, and the CI jobs pin the
  toolchains and lockfiles that produce them. Stronger identity (build-tool attestation)
  is future work.
- `firstPartyPatterns` still contains wildcard patterns (`ModernSparkle*.exe`,
  `cfw-*.exe`, `unins*`); wildcard entries inherit the same size-bound evidence rules.
- The Electron ARM64 CRT category is intentionally not pinned (`not-required`); adding
  ARM64 CRT redistribution without pinning it first will fail the gate loudly instead of
  silently.
- Legacy `common/tun2socks` i386 binaries and `tap-windows-installer.exe` have no
  individual upstream pins (the 9.24-era tap-windows6 builds are no longer downloadable);
  they are pinned transitively via the verified base-zip digest and excluded from the
  release gate explicitly.
