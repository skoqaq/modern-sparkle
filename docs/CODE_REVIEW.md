# Code Review — Release 2027.01.001

> Previous review archived at [docs/archive/CODE_REVIEW.md](file:///d:/gerenxiangmu/clashforwindows/docs/archive/CODE_REVIEW.md).

This review covers the `2027-01-01` release batch (`19b710c`, `b2c591b`, `a95e4a8`, `779c2be`, and `acb8195`) across ClashElectron, ClashModern, ClashNative, and shared packaging scripts. Commit `779c2be` ported ClashElectron to Vue 3 + TypeScript with isolated JS sandboxing, pinned build downloads, and dynamic `2027.01.001` versioning; `19b710c` migrated Windows services to `LocalSystem`, added clipboard/context-menu handling, and parameterized installer release versions; `b2c591b`/`a95e4a8` updated the bundled `Country.mmdb`; and `acb8195` fixed release asar lookup, async startup checks, lazy route/modal chunks, and Android release signing fail-closed behavior. The changes are well scoped, and items previously caught in `19b710c` (such as hardcoded `2026.12.0.0` installer `VersionInfoVersion`) are already resolved in HEAD via `version.ps1`. Ten actionable issues remain: 3 `high`, 5 `medium`, and 2 `low`, centered on a background service-state race in Electron, unchecked `sc.exe` failures during `LocalSystem` migration across installers/scripts, missing bounds and key guards in backup/parser utilities, synchronous child-process blocking in the JS sandbox, proxy-config validation, and overly broad Gradle release-task matching.

## File Summaries

- [.github/workflows/release.yml](file:///d:/gerenxiangmu/clashforwindows/.github/workflows/release.yml): Updated Electron asar lookup to deterministic `app-<edition>.asar`, passed `-Version` to Windows packagers, and passed `-AllowDebugSigning` to Android CI builds.
- [ClashElectron/app/index.html](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/index.html): Added a Content-Security-Policy meta tag restricting script, object, and base origins.
- [ClashElectron/app/src/main/index.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/index.ts): Added the Electron main process in Vue 3 rewrite and converted `seedDefaultMmdb` and `getSnapshot` service status checks to run asynchronously.
- [ClashElectron/app/src/main/service.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/service.ts): Added the TypeScript service controller and changed `needsUpdate()` to read `MihomoService.xml` and run `sc qc` asynchronously.
- [ClashElectron/app/src/main/backup.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/backup.ts): Added ZIP archive builder/reader and backup export/import logic for settings, catalog, and profiles.
- [ClashElectron/app/src/main/parsers.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/parsers.ts): Added YAML and sandboxed JavaScript subscription parser execution.
- [ClashElectron/app/src/main/js-sandbox.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/js-sandbox.ts): Added disposable child-process launcher for user mixin and parser JavaScript.
- [ClashElectron/app/src/main/sysproxy.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/sysproxy.ts): Added Windows registry system-proxy configuration, LAN IP enumeration, terminal launcher, and helper script wrappers.
- [ClashElectron/app/src/main/pac.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/pac.ts): Added local HTTP server and default script generator for PAC proxy mode.
- [ClashElectron/app/src/renderer/router/index.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/renderer/router/index.ts): Converted non-default route views to lazy dynamic imports.
- [ClashElectron/app/src/renderer/stores/app.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/renderer/stores/app.ts): Parallelized initial IPC snapshot and catalog/settings/controller/subconverter loads.
- [ClashElectron/app/src/renderer/views/GeneralView.vue](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/renderer/views/GeneralView.vue): Deferred `CodeEditorModal` loading with `defineAsyncComponent`.
- [ClashElectron/app/src/renderer/views/ProfilesView.vue](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/renderer/views/ProfilesView.vue): Deferred `CodeEditorModal` loading with `defineAsyncComponent`.
- [ClashElectron/app/src/renderer/views/SettingsView.vue](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/renderer/views/SettingsView.vue): Deferred `CodeEditorModal` loading with `defineAsyncComponent`.
- [ClashElectron/wizard-options.iss](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/wizard-options.iss): Added `UpgradeServiceAccount()` to migrate existing services from `NT SERVICE\<name>` to `LocalSystem`.
- [ClashElectron/maintenance.ps1](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/maintenance.ps1): Switched new service installs to `LocalSystem` and added in-place migration for existing services.
- [ClashElectron/prepare.ps1](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/prepare.ps1): Updated `Country.mmdb` acquisition comments and fallback order to prefer the aggregated MetaCubeX database.
- [ClashModern/app/android/app/build.gradle.kts](file:///d:/gerenxiangmu/clashforwindows/ClashModern/app/android/app/build.gradle.kts): Enforced fail-closed release signing unless `key.properties` or an explicit debug-signing opt-in is supplied.
- [ClashModern/tools/build-android.ps1](file:///d:/gerenxiangmu/clashforwindows/ClashModern/tools/build-android.ps1): Added `-AllowDebugSigning` switch forwarding `CFW_ALLOW_DEBUG_RELEASE_SIGNING=1` to Gradle.
- [ClashModern/tools/build-windows.ps1](file:///d:/gerenxiangmu/clashforwindows/ClashModern/tools/build-windows.ps1): Removed stale `native\clashmodern_core.dll` during Windows release staging.
- [ClashModern/tools/package-windows.ps1](file:///d:/gerenxiangmu/clashforwindows/ClashModern/tools/package-windows.ps1): Parameterized installer release version and removed stale `native\clashmodern_core.dll` from bundle staging.
- [ClashModern/tools/service.ps1](file:///d:/gerenxiangmu/clashforwindows/ClashModern/tools/service.ps1): Switched new service installs to `LocalSystem` and added an upgrade path for existing services.
- [ClashNative/tools/package-windows.ps1](file:///d:/gerenxiangmu/clashforwindows/ClashNative/tools/package-windows.ps1): Parameterized installer release version via `version.ps1`.
- [ClashNative/tools/service.ps1](file:///d:/gerenxiangmu/clashforwindows/ClashNative/tools/service.ps1): Switched new service installs to `LocalSystem` and added an upgrade path for existing services.

## Review Comments

### 1. Stale background service refresh overwrites concurrent state and maps errors to `not_installed`

- **File**: [ClashElectron/app/src/main/index.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/index.ts#L851-L874)
- **Line**: 851–874 (`acb8195`)
- **Severity**: `high`
- **Body**: `refreshServiceStatusInBackground()` captures `prevState` and `prevNeedUpdate` before awaiting `Promise.all(...)`, then unconditionally assigns `snapshot.serviceState` and `snapshot.serviceNeedUpdate`. If a service IPC handler (`install`, `start`, `stop`, `uninstall`) mutates `snapshot.serviceState` while `sc.exe` is in flight, the stale query result overwrites the newer state. In addition, `.catch(() => 'not_installed' as const)` turns transient `sc.exe` timeouts or non-1060 errors into `'not_installed'` and broadcasts that false state to the renderer.
- **Suggestion**:

```ts
let serviceStatusRefreshPromise: Promise<void> | null = null;

function refreshServiceStatusInBackground(): Promise<void> {
  if (isIsolatedHome || serviceStatusRefreshPromise) return serviceStatusRefreshPromise ?? Promise.resolve();
  const prevState = snapshot.serviceState;
  const prevNeedUpdate = snapshot.serviceNeedUpdate;
  serviceStatusRefreshPromise = (async () => {
    try {
      const [nextState, nextNeedUpdate] = await Promise.all([
        serviceCtl.queryState().catch(() => null),
        serviceCtl.needsUpdate(clashPath, resourcesPath, coreBin).catch(() => null),
      ]);
      // Skip applying stale values if a foreground service action updated state mid-flight.
      if (snapshot.serviceState !== prevState || snapshot.serviceNeedUpdate !== prevNeedUpdate) {
        return;
      }
      if (nextState !== null) snapshot.serviceState = nextState;
      if (nextNeedUpdate !== null) snapshot.serviceNeedUpdate = nextNeedUpdate;
      if (snapshot.serviceState !== prevState || snapshot.serviceNeedUpdate !== prevNeedUpdate) {
        broadcastSnapshot();
      }
    } finally {
      serviceStatusRefreshPromise = null;
    }
  })();
  return serviceStatusRefreshPromise;
}
```

### 2. `UpgradeServiceAccount` ignores `sc.exe` exit codes and leaves running services on the old account

- **File**: [ClashElectron/wizard-options.iss](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/wizard-options.iss#L735-L751)
- **Line**: 735–751 (`19b710c`)
- **Severity**: `high`
- **Body**: `Exec(sc.exe, 'config ...')` and `Exec(sc.exe, 'sidtype ...')` ignore both the boolean return value and exit code `Code`. If `sc.exe config` fails (for example, access denied or service marked for deletion), `RegDeleteValue(HKLM64, SvcKey, 'RequiredPrivileges')` still runs unconditionally. Unlike `maintenance.ps1` and the `service.ps1` scripts, this helper also never stops/restarts a running service, so a live service stays on the old `NT SERVICE\<name>` token until the next manual restart or reboot.
- **Suggestion**:

```pascal
procedure UpgradeServiceAccount(const SvcName: String);
var
  SvcKey, ObjName, ScExe: String;
  HasPrivs, ConfigOk, SidOk: Boolean;
  Code: Integer;
begin
  SvcKey := 'SYSTEM\CurrentControlSet\Services\' + SvcName;
  if not RegKeyExists(HKLM64, SvcKey) then Exit;
  ObjName := '';
  RegQueryStringValue(HKLM64, SvcKey, 'ObjectName', ObjName);
  HasPrivs := RegValueExists(HKLM64, SvcKey, 'RequiredPrivileges');
  if (CompareText(ObjName, 'LocalSystem') <> 0) or HasPrivs then begin
    ScExe := ExpandConstant('{sys}\sc.exe');
    Exec(ScExe, 'stop ' + SvcName, '', SW_HIDE, ewWaitUntilTerminated, Code);
    ConfigOk := Exec(ScExe, 'config ' + SvcName + ' obj= LocalSystem', '', SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0);
    if not ConfigOk then begin
      Log('UpgradeServiceAccount: sc config failed for ' + SvcName + ' (' + IntToStr(Code) + ')');
      Exit;
    end;
    SidOk := Exec(ScExe, 'sidtype ' + SvcName + ' none', '', SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0);
    if not SidOk then
      Log('UpgradeServiceAccount: sc sidtype failed for ' + SvcName + ' (' + IntToStr(Code) + ')');
    if HasPrivs and SidOk then
      RegDeleteValue(HKLM64, SvcKey, 'RequiredPrivileges');
  end;
end;
```

### 3. Existing-service migration skips `sc sidtype` exit-code check, lacks rollback, and swallows registry failures

- **File**: [ClashModern/tools/service.ps1](file:///d:/gerenxiangmu/clashforwindows/ClashModern/tools/service.ps1#L105-L120) and [ClashNative/tools/service.ps1](file:///d:/gerenxiangmu/clashforwindows/ClashNative/tools/service.ps1#L91-L106)
- **Line**: 105–120 (Modern) / 91–106 (Native) (`19b710c`)
- **Severity**: `high`
- **Body**: In the `else` branch migrating an existing service to `LocalSystem`, `& $sc sidtype $name none` ignores `$LASTEXITCODE` (unlike `ClashElectron/maintenance.ps1`), `try`/`finally` is missing so a failure after `Stop-Service` leaves the service stopped and the handle undisposed, and `Remove-ItemProperty -ErrorAction SilentlyContinue` silently drops registry deletion errors (causing the stop/reconfigure/restart cycle to repeat on every subsequent run).
- **Suggestion**:

```powershell
        $wasRunning = $service.Status -eq 'Running'
        try {
            if ($wasRunning) {
                Stop-Service $name
                $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(15))
            }
            & $sc config $name obj= LocalSystem | Out-Null
            if ($LASTEXITCODE) { throw 'Could not switch service account to LocalSystem.' }
            & $sc sidtype $name none | Out-Null
            if ($LASTEXITCODE) { throw 'Could not reset service SID type.' }
            if ($hasPrivs) {
                Remove-ItemProperty -LiteralPath $key -Name RequiredPrivileges -ErrorAction Stop
            }
        } finally {
            if ($wasRunning) {
                Start-Service $name -ErrorAction SilentlyContinue
                $service.WaitForStatus('Running', [TimeSpan]::FromSeconds(15))
            }
            $service.Dispose()
        }
```

### 4. `readZip` reads offsets and payload slices without buffer bounds checks

- **File**: [ClashElectron/app/src/main/backup.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/backup.ts#L121-L162)
- **Line**: 121–162 (`779c2be`)
- **Severity**: `medium`
- **Body**: `readZip()` reads central-directory entries from `cdOffset`, local headers from `localOffset`, and compressed bytes from `dataStart` without checking that `pos + 46`, `pos + 46 + nameLen + extraLen + commentLen`, `localOffset + 30`, or `dataStart + compSize` fit within `buf.length` (or that `cdOffset <= eocd`). Malformed backup archives cause unhandled `RangeError [ERR_OUT_OF_RANGE]` or silently truncate `rawSlice`.
- **Suggestion**:

```ts
  const cdOffset = buf.readUInt32LE(eocd + 16);
  if (cdOffset > eocd) {
    throw new Error('Corrupt ZIP central directory offset.');
  }
  const entries = new Map<string, Buffer>();
  let pos = cdOffset;
  let totalUncompressed = 0;

  for (let i = 0; i < totalEntries; i++) {
    if (pos + 46 > buf.length || buf.readUInt32LE(pos) !== 0x02014b50) {
      throw new Error('Corrupt ZIP central directory.');
    }
    const method = buf.readUInt16LE(pos + 10);
    const compSize = buf.readUInt32LE(pos + 20);
    const declaredSize = buf.readUInt32LE(pos + 24);
    const nameLen = buf.readUInt16LE(pos + 28);
    const extraLen = buf.readUInt16LE(pos + 30);
    const commentLen = buf.readUInt16LE(pos + 32);
    const localOffset = buf.readUInt32LE(pos + 42);
    if (pos + 46 + nameLen + extraLen + commentLen > buf.length) {
      throw new Error('Corrupt ZIP central directory entry.');
    }
    const name = buf.subarray(pos + 46, pos + 46 + nameLen).toString('utf8');
    pos += 46 + nameLen + extraLen + commentLen;

    if (name.startsWith('/') || name.startsWith('\\') || name.includes('..')) {
      continue;
    }
    if (declaredSize > MAX_ZIP_ENTRY_BYTES) {
      throw new Error('ZIP entry exceeds maximum allowed size.');
    }
    if (localOffset + 30 > buf.length || buf.readUInt32LE(localOffset) !== 0x04034b50) {
      throw new Error('Corrupt ZIP local header.');
    }
    const lNameLen = buf.readUInt16LE(localOffset + 26);
    const lExtraLen = buf.readUInt16LE(localOffset + 28);
    const dataStart = localOffset + 30 + lNameLen + lExtraLen;
    if (dataStart + compSize > buf.length) {
      throw new Error('Corrupt ZIP entry payload.');
    }
    const rawSlice = buf.subarray(dataStart, dataStart + compSize);
```

### 5. `deepMerge` allows prototype-pollution keys from parser `mix-object` YAML

- **File**: [ClashElectron/app/src/main/parsers.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/parsers.ts#L23-L45)
- **Line**: 23–45 (`779c2be`)
- **Severity**: `medium`
- **Body**: `deepMerge()` copies keys directly from untrusted subscription parser `mix-object` YAML without skipping `__proto__`, `constructor`, or `prototype`, and checks `out[k]` without an own-property check. A crafted `mix-object` can trigger prototype-chain mutation during recursive merge.
- **Suggestion**:

```ts
function deepMerge(
  target: Record<string, unknown>,
  patch: Record<string, unknown>,
): Record<string, unknown> {
  const out: Record<string, unknown> = { ...target };
  for (const [k, v] of Object.entries(patch)) {
    if (k === '__proto__' || k === 'constructor' || k === 'prototype') {
      continue;
    }
    const existing = Object.prototype.hasOwnProperty.call(out, k) ? out[k] : undefined;
    if (
      v &&
      typeof v === 'object' &&
      !Array.isArray(v) &&
      existing &&
      typeof existing === 'object' &&
      !Array.isArray(existing)
    ) {
      out[k] = deepMerge(
        existing as Record<string, unknown>,
        v as Record<string, unknown>,
      );
    } else {
      out[k] = v;
    }
  }
  return out;
}
```

### 6. `runJsSandbox` blocks the Electron main-process event loop via `spawnSync`

- **File**: [ClashElectron/app/src/main/js-sandbox.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/js-sandbox.ts#L71-L80)
- **Line**: 71–80 (`779c2be`)
- **Severity**: `medium`
- **Body**: `spawnSync(process.execPath, [runner], ...)` runs with `timeout: 4500` directly on the Electron main thread (called from `mihomo.ts:103` and `parsers.ts:61`). A slow or infinite-looping user mixin or parser script freezes all IPC, tray menus, and window responsiveness for up to 4.5 seconds per invocation.
- **Suggestion**: Replace `spawnSync` with an async `spawn` wrapper returning `Promise<JsSandboxOutcome>` with a `setTimeout` kill timer and `maxBuffer` guard, and `await` it from `mihomo.ts` and `parsers.ts`/`profiles.ts`.

### 7. `applySystemProxy` silently falls through to HTTP proxy with unvalidated port when `pacUrl` is missing

- **File**: [ClashElectron/app/src/main/sysproxy.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/sysproxy.ts#L67-L84)
- **Line**: 67–84 (`779c2be`)
- **Severity**: `medium`
- **Body**: When `enable` is `true` and `proxyType === 'pac'` without a `pacUrl`, execution falls through to the `else if (enable)` HTTP proxy branch. In addition, the HTTP branch never validates `port`, so `0` or `NaN` writes `ProxyServer = 127.0.0.1:0` and enables a broken system proxy.
- **Suggestion**:

```ts
  if (enable && proxyType === 'pac') {
    if (!pacUrl) {
      throw new Error('PAC URL is required when proxyType is pac.');
    }
    await execFileAsync(
      regExe,
      ['add', regKey, '/v', 'ProxyEnable', '/t', 'REG_DWORD', '/d', '0', '/f'],
      { windowsHide: true },
    );
    await execFileAsync(
      regExe,
      ['add', regKey, '/v', 'AutoConfigURL', '/t', 'REG_SZ', '/d', pacUrl, '/f'],
      { windowsHide: true },
    );
  } else if (enable) {
    if (!Number.isInteger(port) || port < 1 || port > 65535) {
      throw new Error(`Invalid proxy port: ${port}`);
    }
    const server = formatProxyServer(port, specifyProtocol);
```

### 8. Gradle release signing check blocks non-packaging release tasks

- **File**: [ClashModern/app/android/app/build.gradle.kts](file:///d:/gerenxiangmu/clashforwindows/ClashModern/app/android/app/build.gradle.kts#L22-L32)
- **Line**: 22–32 (`acb8195`)
- **Severity**: `medium`
- **Body**: Checking `task.name.contains("Release", ignoreCase = true)` fails non-signing tasks such as `:app:compileReleaseKotlin`, `:app:lintRelease`, `:app:lintVitalRelease`, and `:app:testReleaseUnitTest` whenever `android/key.properties` is absent and `allowDebugReleaseSigning` is false.
- **Suggestion**:

```kotlin
gradle.taskGraph.whenReady {
    val signingTaskPattern = Regex("^(assemble|bundle|package|sign).*Release", RegexOption.IGNORE_CASE)
    val hasReleaseTask = allTasks.any { task ->
        task.path.startsWith(":app:") && signingTaskPattern.containsMatchIn(task.name)
    }
    if (hasReleaseTask && !keystorePropertiesFile.exists() && !allowDebugReleaseSigning) {
        throw GradleException(
            "Missing android/key.properties for release signing. Provide key.properties or pass -PallowDebugReleaseSigning=true (or CFW_ALLOW_DEBUG_RELEASE_SIGNING=1) for debug-signed CI builds."
        )
    }
}
```

### 9. `PacServer.stop()` leaves keep-alive connections open

- **File**: [ClashElectron/app/src/main/pac.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/pac.ts#L79-L86)
- **Line**: 79–86 (`779c2be`)
- **Severity**: `low`
- **Body**: `this.server.close()` stops accepting new connections but does not terminate active HTTP keep-alive sockets, which can delay port release on shutdown or mode switch.
- **Suggestion**:

```ts
  stop(): void {
    if (this.server) {
      this.server.closeAllConnections?.();
      this.server.close();
      this.server = null;
      this.boundPort = 0;
    }
  }
```

### 10. `exportBackup` and stale-file cleanup in `importBackup` skip profile filename validation

- **File**: [ClashElectron/app/src/main/backup.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/backup.ts#L216-L221) and [ClashElectron/app/src/main/backup.ts](file:///d:/gerenxiangmu/clashforwindows/ClashElectron/app/src/main/backup.ts#L273-L280)
- **Line**: 216–221, 273–280 (`779c2be`)
- **Severity**: `low`
- **Body**: Restored archive entries validate `!rel || rel.includes('/') || rel.includes('\\')`, but `exportBackup()` (`item.time`) and `importBackup()`'s stale-file deletion loop (`oldName`) pass catalog names directly to `path.join(pDir, ...)` and `fs.unlinkSync(...)`.
- **Suggestion**:

```ts
function isSafeProfileName(name: string): boolean {
  return Boolean(
    name &&
      !name.includes('/') &&
      !name.includes('\\') &&
      !name.includes('..') &&
      path.basename(name) === name,
  );
}
```

## Recommendations

1. **Fix the three `high` issues first**: guard `refreshServiceStatusInBackground()` against overwriting concurrent foreground state changes or coercing transient `sc.exe` failures to `'not_installed'`, check `sc.exe` exit codes and stop/restart state in `UpgradeServiceAccount()`, and add `sc sidtype` exit-code checking plus `try`/`finally` rollback to `ClashModern/tools/service.ps1` and `ClashNative/tools/service.ps1`.
2. **Harden untrusted-input boundaries in ClashElectron**: add buffer bounds checks in `readZip()`, filter prototype-pollution keys in `deepMerge()`, and reuse `isSafeProfileName()` across backup export and stale-file cleanup.
3. **Eliminate main-thread blocking and silent fallbacks**: migrate `runJsSandbox()` from `spawnSync` to async `spawn`, validate `pacUrl` and `port` in `applySystemProxy()`, and call `closeAllConnections?.()` in `PacServer.stop()`.
4. **Narrow the Android Gradle signing guard**: match only packaging/signing release tasks so local `compileRelease*`, `lint*Release`, and `testReleaseUnitTest` invocations remain usable without `key.properties`.
