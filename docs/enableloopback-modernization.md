# EnableLoopback.exe modernization decision packet

Status: decision document (no code change to the shipped binary in this phase)
Date: 2027-01-02
Affected file: `EnableLoopback.exe`, pinned in `tools/binary-policy.json` (id `enable-loopback`)

## What the binary is

`EnableLoopback.exe` is Eric Lawrence's "Enable Loopback Utility", the command-line/GUI tool
that ships with Fiddler as the `WinConfig` helper. It enumerates Windows AppContainer
packages and grants or removes their network loopback exemptions by calling
`FirewallAPI.dll` (`NetworkIsolation*` APIs — the same surface `CheckNetIsolation.exe
LoopbackExempt` uses). Clash for Windows 0.20.21 bundled it so UWP/Microsoft Store clients
could reach a local proxy on 127.0.0.1; our products inherited that payload.

Evidence gathered on 2027-01-02:

- The upstream binary has **no maintained official source repository**. It was distributed
  from `fiddler2.com` (now telerik.com) as `EnableLoopbackUtility.exe` / part of Fiddler.
  Eric Lawrence never published its source. The GitHub repositories found for this exact
  name (e.g. `github.com/typpos/EnableLoopback`) are community re-hosts of the *binary*,
  not authoritative sources, and were **not** used to derive any hash here.
- The copy we ship is Authenticode signed by `CN=Eric Lawrence`
  (thumbprint `ADB80FB221CCDBBFBCF6C284CE68EE4BE694716F`, COMODO chain, validity ended
  2018 — the signature timestamps it before expiry, so it still validates as Authenticode
  "Valid" today via timestamping, but the certificate itself is long expired).
- The embedded signature uses a **SHA-1 digest** (legacy signing; our own
  `sign-runtime.ps1` refuses SHA-1 project signatures for exactly this reason).
- Known upstream issue: Telerik feedback #1428787 (2019) documents a DLL-sideloading
  privilege-escalation report against this tool; Eric Lawrence's response acknowledges the
  tool is safe only in non-user-writable locations. Our install target
  (`%ProgramFiles%\ModernSparkle…`) satisfies that, but portable/zipped deployments do not.
- Both third-party taps of the pinned binary must keep the exact pinned hash
  `3eeb10d58eb1d42a3933b5d5ce66301789761c0e88769e7691d4a4564610a844`; the gate
  (`Assert-CfwThirdPartySignature`) requires the Eric Lawrence thumbprint above to stay
  valid on the file.

## Options

### A. Keep the pinned original (status quo)

- Pros: zero engineering cost; behavior identical to CFW 0.20.21 (UI reference parity);
  hash + signer pinned in the manifest; gate verifies the signature on every build.
- Cons: unsigned-forensics liability — expired 2015 certificate, SHA-1 signature, no
  source, no updates, known sideloading report; we redistribute a black-box EXE that our
  own signing policy would reject if we had built it.

### B. Replace with a first-party loopback-exemption implementation

Implement the same feature with the documented Windows APIs instead of redistributing the
binary:

- Enumerate AppContainers via `NetworkIsolationEnumAppContainers`
  (`firewallapi.dll`), and add/remove exemptions via
  `NetworkIsolationSetAppContainerConfig` / `NetworkIsolationRegisterForMonitors`…
  in practice the supported pairing used by every open tool is
  `NetworkIsolationEnumAppContainers` + `CheckNetIsolation.exe LoopbackExempt -a/-d/-s`
  (subprocess, no signature concerns) **or** direct P/Invoke of
  `NetworkIsolationSetAppContainerConfig` with the SID list returned by
  `NetworkIsolationGetAppContainerConfig`.
- Reference open-source implementations (for API usage only):
  `tiagonmas/Windows-Loopback-Exemption-Manager` (C#, GPL — do not copy code unless we
  accept GPL for that component) and `libnyanpasu/enable-loopback` (Rust, MIT).
- Cost estimate: a small Rust helper inside `ClashModern/core` (or a Go helper in
  `ClashNative/bridge`): ~200–400 LOC, 1–2 days including GUI-less `-all` mode,
  plus golden-path tests; distribution cost is zero because it becomes a first-party
  binary built and signed in the existing pipeline (added to `firstPartyPatterns` with
  size bounds and `expectedRelPaths`).
- Risk: behavior drift vs. the original (e.g. handling of Windows store app SID edge
  cases reported as `0x57` errors on some AppContainers).

### C. Drop the feature

Remove `EnableLoopback.exe` from all stages and tell users to run
`CheckNetIsolation LoopbackExempt -a -n=<PackageFamilyName>` manually.

- Pros: smallest attack surface; nothing expired/SHA-1 ships.
- Cons: breaks CFW 0.20.21 parity — UWP proxy users lose one-click exemptions; support
  burden lands on issue reports instead.

## Recommendation

**B, phased.** Keep option A only as the interim state (it is what is pinned today; do not
re-sign or refresh the binary, per policy: no auto-re-signing of third-party files). Build
the first-party helper into ClashModern `core` and ClashNative `bridge` behind the existing
maintenance entry point, ship it alongside the pinned original for one release, switch the
UI/maintenance callers to the first-party helper, then drop `EnableLoopback.exe` from the
stage and from `thirdParty` in the manifest. Migration cost is dominated by the helper
itself (1–2 dev-days per platform backend, shared FFI/bridge plumbing already exists);
removal afterwards is a manifest + stage edit.

Until B lands: the pinned original signature stays in the manifest, verification remains
fail-closed, and no project certificate ever touches the file.
