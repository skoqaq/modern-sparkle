"""Quantified memory benchmark comparing Electron (ClashElectron/), ClashNative/, and ClashModern.

States measured per application (fresh process per run):
  - idle    : dashboard visible, core running, 10s settle
  - loaded  : same app after the 150-node/50-connection/500-log fixture
  - tray    : after WM_CLOSE (hide-to-tray soft-trim), 10s settle
  - lightweight (ClashModern only): UI fully gone, service-host-equivalent core
    tree left running (emulated without SCM because SCM registration requires
    elevation + HKLM writes outside the allowed scratch boundary).

Both the shipped SCM-host spawn semantics (no Go GC tuning) and the tuned
environment (GOGC=50 / GOMEMLIMIT=<coreMemLimitMb>MiB / GODEBUG=madvdontneed=1)
are measured for the lightweight state.

All measured trees are identified by PID ancestry plus temp-dir path prefixes;
nothing is ever killed by image name alone.
"""

from __future__ import annotations

import argparse
import http.server
import json
import os
import pathlib
import re
import shutil
import socket
import statistics
import subprocess
import tempfile
import threading
import time
import urllib.request
from typing import Any

from ffi_harness import REPO_ROOT, find_free_port, run_safety_check

TARGETS_MIB = {
    "idle": 75.0,
    "loaded": 95.0,
    "tray_soft_trim": 52.0,
    "tray_lightweight": 37.0,
}

PWSH = r"C:\Program Files\PowerShell\7\pwsh.exe"


def pwsh_path() -> str:
    if pathlib.Path(PWSH).exists():
        return PWSH
    return "pwsh"


def build_synthetic_profile(node_count: int = 150) -> str:
    lines = ["proxies:"]
    names = []
    for idx in range(1, node_count + 1):
        name = f"BenchNode-{idx:03d}"
        names.append(name)
        lines.append(f"  - {{ name: {name}, type: http, server: 127.0.0.1, port: 65534 }}")
    lines.append("proxy-groups:")
    lines.append("  - name: Proxy")
    lines.append("    type: select")
    lines.append("    proxies:")
    lines.append("      - DIRECT")
    for name in names:
        lines.append(f"      - {name}")
    lines.append("  - name: Auto")
    lines.append("    type: url-test")
    lines.append("    url: http://127.0.0.1/ping")
    lines.append("    interval: 3600")
    lines.append("    proxies:")
    for name in names[:30]:
        lines.append(f"      - {name}")
    lines.append("rules:")
    lines.append("  - DOMAIN-SUFFIX,bench-hit.test,DIRECT")
    lines.append("  - MATCH,DIRECT")
    return "\n".join(lines) + "\n"


def wait_for_runtime_controller(runtime_yaml: pathlib.Path, timeout: float = 25.0) -> tuple[str, str, int]:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if runtime_yaml.exists():
            txt = runtime_yaml.read_text(encoding="utf-8", errors="replace")
            ctrl_m = re.search(r"^external-controller:\s*(\S+)", txt, re.MULTILINE)
            sec_m = re.search(r"^secret:\s*(.*)$", txt, re.MULTILINE)
            port_m = re.search(r"^mixed-port:\s*(\d+)", txt, re.MULTILINE)
            if ctrl_m and port_m:
                ctrl = ctrl_m.group(1).strip().strip("\"'")
                sec = sec_m.group(1).strip().strip("\"'") if sec_m else ""
                mixed = int(port_m.group(1))
                try:
                    req = urllib.request.Request(
                        f"http://{ctrl}/version",
                        headers={"Authorization": f"Bearer {sec}"} if sec else {},
                    )
                    with urllib.request.urlopen(req, timeout=2.0) as resp:
                        if resp.status == 200:
                            return ctrl, sec, mixed
                except Exception:
                    pass
        time.sleep(0.25)
    raise TimeoutError(f"Timed out waiting for runtime controller in {runtime_yaml}")


def wait_for_port_open(port: int, timeout: float = 25.0) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=1.0):
                return
        except OSError:
            time.sleep(0.2)
    raise TimeoutError(f"Timed out waiting for 127.0.0.1:{port}")


def process_alive(pid: int) -> bool:
    try:
        out = subprocess.check_output(
            [pwsh_path(), "-NoProfile", "-Command", f"[bool](Get-Process -Id {pid} -ErrorAction Stop)"],
            text=True,
            encoding="utf-8",
            stderr=subprocess.DEVNULL,
        )
        return out.strip().lower() == "true"
    except Exception:
        return False


def measure_windows_tree(root_pid: int, dir_prefix: pathlib.Path | None = None) -> dict[str, Any]:
    prefix_str = str(dir_prefix).replace("'", "''").lower() if dir_prefix else ""
    script = f"""
$ErrorActionPreference = 'Stop'
$rootPid = {root_pid}
$prefix = '{prefix_str}'
$all = @(Get-CimInstance Win32_Process | Select-Object ProcessId, ParentProcessId, Name, ExecutablePath)
$pids = [System.Collections.Generic.HashSet[int]]::new()
$rootAlive = $false
foreach ($p in $all) {{ if ([int]$p.ProcessId -eq $rootPid) {{ $rootAlive = $true; break }} }}
if ($rootAlive) {{ [void]$pids.Add($rootPid) }}
$added = $true
while ($added) {{
    $added = $false
    foreach ($p in $all) {{
        $pidVal = [int]$p.ProcessId
        $ppidVal = [int]$p.ParentProcessId
        $exe = if ($p.ExecutablePath) {{ $p.ExecutablePath.ToLowerInvariant() }} else {{ '' }}
        if ($pids.Contains($ppidVal) -or ($prefix -and $exe.StartsWith($prefix))) {{
            if ($pids.Add($pidVal)) {{ $added = $true }}
        }}
    }}
}}
$perf = @{{}}
foreach ($row in (Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -ErrorAction SilentlyContinue)) {{
    $perf[[int]$row.IDProcess] = $row
}}
$items = @()
$sumPriv = [int64]0
$sumWs = [int64]0
$sumCommit = [int64]0
foreach ($id in $pids) {{
    $procInfo = $all | Where-Object {{ [int]$_.ProcessId -eq $id }} | Select-Object -First 1
    if (-not $procInfo) {{ continue }}
    $p = Get-Process -Id $id -ErrorAction SilentlyContinue
    $wmi = $perf[$id]
    $wsPriv = if ($wmi -and $null -ne $wmi.WorkingSetPrivate) {{ [int64]$wmi.WorkingSetPrivate }} elseif ($p) {{ [int64]$p.PrivateMemorySize64 }} else {{ 0 }}
    $wsTotal = if ($p) {{ [int64]$p.WorkingSet64 }} elseif ($wmi) {{ [int64]$wmi.WorkingSet }} else {{ 0 }}
    $privBytes = if ($p) {{ [int64]$p.PrivateMemorySize64 }} elseif ($wmi) {{ [int64]$wmi.PrivateBytes }} else {{ 0 }}
    $sumPriv += $wsPriv
    $sumWs += $wsTotal
    $sumCommit += $privBytes
    $items += [ordered]@{{
        pid = $id
        name = $procInfo.Name
        workingSetPrivateBytes = $wsPriv
        workingSetBytes = $wsTotal
        privateBytes = $privBytes
    }}
}}
[ordered]@{{
    processCount = $items.Count
    rootAlive = $rootAlive
    privateWorkingSetMiB = [Math]::Round($sumPriv / 1MB, 2)
    workingSetMiB = [Math]::Round($sumWs / 1MB, 2)
    privateBytesMiB = [Math]::Round($sumCommit / 1MB, 2)
    processes = $items
}} | ConvertTo-Json -Depth 4 -Compress
"""
    raw = subprocess.check_output([pwsh_path(), "-NoProfile", "-Command", script], text=True, encoding="utf-8")
    return json.loads(raw)


def measure_linux_tree(root_pid: int) -> dict[str, Any]:
    children: dict[int, list[int]] = {}
    names: dict[int, str] = {}
    for entry in pathlib.Path("/proc").iterdir():
        if not entry.name.isdigit():
            continue
        pid = int(entry.name)
        try:
            stat = (entry / "stat").read_text(encoding="utf-8", errors="replace")
            rparen = stat.rfind(")")
            lparen = stat.find("(")
            names[pid] = stat[lparen + 1 : rparen]
            ppid = int(stat[rparen + 2 :].split()[1])
            children.setdefault(ppid, []).append(pid)
        except Exception:
            continue
    tree = []
    stack = [root_pid]
    seen = set()
    while stack:
        cur = stack.pop()
        if cur in seen or not (pathlib.Path("/proc") / str(cur)).exists():
            continue
        seen.add(cur)
        tree.append(cur)
        stack.extend(children.get(cur, []))
    total_pss_kb = 0
    total_rss_kb = 0
    procs = []
    for pid in tree:
        pss_kb = 0
        rss_kb = 0
        smaps = pathlib.Path(f"/proc/{pid}/smaps_rollup")
        if smaps.exists():
            txt = smaps.read_text(encoding="utf-8", errors="replace")
            m_pss = re.search(r"^Pss:\s+(\d+)\s+kB", txt, re.MULTILINE)
            m_rss = re.search(r"^Rss:\s+(\d+)\s+kB", txt, re.MULTILINE)
            if m_pss:
                pss_kb = int(m_pss.group(1))
            if m_rss:
                rss_kb = int(m_rss.group(1))
        total_pss_kb += pss_kb
        total_rss_kb += rss_kb
        procs.append(
            {
                "pid": pid,
                "name": names.get(pid, str(pid)),
                "pssMiB": round(pss_kb / 1024, 2),
                "rssMiB": round(rss_kb / 1024, 2),
            }
        )
    return {
        "processCount": len(procs),
        "rootAlive": True,
        "privateWorkingSetMiB": round(total_pss_kb / 1024.0, 2),
        "workingSetMiB": round(total_rss_kb / 1024.0, 2),
        "processes": procs,
    }


def measure_tree(root_pid: int, dir_prefix: pathlib.Path | None = None) -> dict[str, Any]:
    if os.name == "nt":
        return measure_windows_tree(root_pid, dir_prefix)
    return measure_linux_tree(root_pid)


def hide_windows_to_tray(root_pid: int) -> bool:
    script = f"""
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class TrayHide {{
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
}}
'@
$p = Get-Process -Id {root_pid} -ErrorAction Stop
$p.Refresh()
$h = $p.MainWindowHandle
if ($h -eq [IntPtr]::Zero) {{ Write-Output 'false'; exit 0 }}
# WM_CLOSE (0x0010) triggers hide-to-tray on CFW / Native / ClashModern
[void][TrayHide]::PostMessage($h, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
for ($i = 0; $i -lt 30; $i++) {{
    Start-Sleep -Milliseconds 100
    if (-not [TrayHide]::IsWindowVisible($h)) {{ Write-Output 'true'; exit 0 }}
}}
Write-Output 'false'
"""
    out = subprocess.check_output([pwsh_path(), "-NoProfile", "-Command", script], text=True, encoding="utf-8").strip()
    return out.lower() == "true"


def kill_windows_tree(
    root_pid: int, dir_prefix: pathlib.Path | None = None, home_prefix: pathlib.Path | None = None
) -> None:
    """Kill only: the rooted PID tree, processes whose exe path is under
    dir_prefix, or processes whose command line contains home_prefix.

    dir_prefix/home_prefix always point inside this run's temp scratch dir, so
    unrelated same-image processes (e.g. another agent's clashmodern, or the
    user's live CFW) can never match.
    """
    if os.name != "nt":
        return
    d_pref = str(dir_prefix).replace("'", "''").lower() if dir_prefix else ""
    h_pref = str(home_prefix).replace("'", "''").lower() if home_prefix else ""
    script = f"""
$rootPid = {root_pid}
$dPref = '{d_pref}'
$hPref = '{h_pref}'
$all = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
$pids = [System.Collections.Generic.HashSet[int]]::new()
foreach ($p in $all) {{ if ([int]$p.ProcessId -eq $rootPid) {{ [void]$pids.Add($rootPid); break }} }}
$added = $true
while ($added) {{
    $added = $false
    foreach ($p in $all) {{
        $id = [int]$p.ProcessId
        $ppid = [int]$p.ParentProcessId
        $exe = if ($p.ExecutablePath) {{ $p.ExecutablePath.ToLowerInvariant() }} else {{ '' }}
        $cmd = if ($p.CommandLine) {{ $p.CommandLine.ToLowerInvariant() }} else {{ '' }}
        if ($pids.Contains($ppid) -or ($dPref -and $exe.StartsWith($dPref)) -or ($hPref -and $cmd.Contains($hPref))) {{
            if ($pids.Add($id)) {{ $added = $true }}
        }}
    }}
}}
foreach ($id in $pids) {{
    Stop-Process -Id $id -Force -ErrorAction SilentlyContinue
}}
"""
    subprocess.run([pwsh_path(), "-NoProfile", "-Command", script], check=False, capture_output=True)


def drive_loaded_state(
    mixed_port: int, srv_port: int, hold_count: int = 50, log_requests: int = 500
) -> list[socket.socket]:
    held: list[socket.socket] = []
    for _ in range(hold_count):
        sock = socket.create_connection(("127.0.0.1", mixed_port), timeout=5.0)
        req = (
            f"GET http://127.0.0.1:{srv_port}/hold HTTP/1.1\r\n"
            f"Host: 127.0.0.1:{srv_port}\r\n"
            "Connection: keep-alive\r\n\r\n"
        ).encode("ascii")
        sock.sendall(req)
        sock.settimeout(3.0)
        sock.recv(256)
        held.append(sock)

    # Generate 500 log lines via Mihomo HTTP proxy requests
    for i in range(log_requests):
        try:
            with socket.create_connection(("127.0.0.1", mixed_port), timeout=3.0) as s:
                req = (
                    f"GET http://127.0.0.1:{srv_port}/ping?n={i} HTTP/1.1\r\n"
                    f"Host: bench-{i % 17}.bench-hit.test\r\n"
                    "Connection: close\r\n\r\n"
                ).encode("ascii")
                s.sendall(req)
                s.recv(512)
        except OSError:
            pass
    return held


def close_sockets(socks: list[socket.socket]) -> None:
    for s in socks:
        try:
            s.close()
        except OSError:
            pass


def resolve_innounp(explicit: pathlib.Path | None = None) -> pathlib.Path:
    if explicit is not None:
        if explicit.is_file():
            return explicit
        raise FileNotFoundError(f"innounp not found: {explicit}")
    env_path = os.environ.get("CFW_INNOUNP", "").strip()
    if env_path:
        candidate = pathlib.Path(env_path)
        if candidate.is_file():
            return candidate
        raise FileNotFoundError(f"CFW_INNOUNP does not exist: {candidate}")
    found = shutil.which("innounp") or shutil.which("innounp.exe")
    if found:
        return pathlib.Path(found)
    raise FileNotFoundError("innounp.exe not found; pass --innounp PATH or set CFW_INNOUNP")


def unpack_inno(installer: pathlib.Path, dest: pathlib.Path, innounp: pathlib.Path | None = None) -> pathlib.Path:
    tool = resolve_innounp(innounp)
    if not installer.exists():
        raise FileNotFoundError(f"missing installer {installer}")
    dest.mkdir(parents=True, exist_ok=True)
    subprocess.run([str(tool), "-x", "-y", f"-d{dest}", str(installer)], check=True, capture_output=True)
    return dest / "{app}"


def log(msg: str) -> None:
    print(f"[mem-bench {time.strftime('%H:%M:%S')}] {msg}", flush=True)


# --------------------------------------------------------------------- Electron


def bench_electron_run(
    app_dir: pathlib.Path,
    data_dir: pathlib.Path,
    user_data: pathlib.Path,
    srv_port: int,
    profile_yaml: str,
    quick: bool = False,
) -> dict[str, Any]:
    exe = app_dir / "ModernSparkle-Classic.exe"
    profiles_dir = data_dir / "profiles"

    mixed_port = find_free_port()
    ctrl_port = find_free_port()
    (data_dir / "config.yaml").write_text(
        f"mixed-port: {mixed_port}\nexternal-controller: 127.0.0.1:{ctrl_port}\nallow-lan: false\nmode: rule\nlog-level: info\n",
        encoding="utf-8",
    )
    (profiles_dir / "list.yml").write_text(
        json.dumps({"index": 0, "files": [{"time": "bench.yml", "name": "Bench-150", "url": ""}]}),
        encoding="utf-8",
    )
    (profiles_dir / "bench.yml").write_text(profile_yaml, encoding="utf-8")

    cdp_port = find_free_port()
    proc = subprocess.Popen(
        [
            str(exe),
            f"--user-data-dir={user_data}",
            f"--remote-debugging-port={cdp_port}",
        ],
        cwd=str(app_dir),
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    held: list[socket.socket] = []
    out: dict[str, Any] = {}
    try:
        wait_for_port_open(mixed_port, timeout=30.0)
        time.sleep(10.0)
        out["idle"] = measure_tree(proc.pid, app_dir)
        if quick:
            return out

        held = drive_loaded_state(mixed_port, srv_port)
        time.sleep(2.0)
        out["loaded"] = measure_tree(proc.pid, app_dir)
        close_sockets(held)
        held = []

        out["trayHidden"] = hide_windows_to_tray(proc.pid)
        time.sleep(10.0)
        out["tray"] = measure_tree(proc.pid, app_dir)
        return out
    finally:
        close_sockets(held)
        kill_windows_tree(proc.pid, dir_prefix=app_dir)
        time.sleep(1.0)


# ----------------------------------------------------------------------- Native


def bench_native_run(
    app_dir: pathlib.Path,
    home: pathlib.Path,
    srv_port: int,
    profile_yaml: str,
    quick: bool = False,
) -> dict[str, Any]:
    exe = app_dir / "ModernSparkle-Native.exe"
    native_dir = app_dir / "native"
    legacy = home.parent / "legacy"

    (home / "profiles").mkdir(parents=True, exist_ok=True)
    legacy.mkdir(parents=True, exist_ok=True)

    lock = home / "instance.lock"
    if lock.exists():
        lock.unlink()

    mixed_port = find_free_port()
    (home / "settings.yaml").write_text(
        json.dumps({"mixed-port": mixed_port, "mode": "rule", "log-level": "info", "showNotifications": False}),
        encoding="utf-8",
    )

    env = dict(
        os.environ,
        CFW_NATIVE_HOME=str(home),
        CFW_LEGACY_HOME=str(legacy),
        CFW_BRIDGE=str(native_dir / "cfw-bridge.exe"),
        CFW_CORE=str(native_dir / "mihomo.exe"),
        CFW_SYSTEM=str(native_dir / "cfw-system.exe"),
    )
    proc = subprocess.Popen([str(exe)], env=env, cwd=str(app_dir), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    held: list[socket.socket] = []
    out: dict[str, Any] = {}
    try:
        _, _, active_mixed = wait_for_runtime_controller(home / "runtime.yaml", timeout=30.0)
        wait_for_port_open(active_mixed, timeout=15.0)
        time.sleep(10.0)
        out["idle"] = measure_tree(proc.pid, app_dir)
        if quick:
            return out

        held = drive_loaded_state(active_mixed, srv_port)
        time.sleep(2.0)
        out["loaded"] = measure_tree(proc.pid, app_dir)
        close_sockets(held)
        held = []

        out["trayHidden"] = hide_windows_to_tray(proc.pid)
        time.sleep(10.0)
        out["tray"] = measure_tree(proc.pid, app_dir)
        return out
    finally:
        close_sockets(held)
        kill_windows_tree(proc.pid, dir_prefix=app_dir, home_prefix=home)
        time.sleep(1.0)


# ------------------------------------------------------------------ ClashModern


def bench_clashmodern_run(
    app_dir: pathlib.Path,
    home: pathlib.Path,
    srv_port: int,
    profile_yaml: str,
    quick: bool = False,
) -> dict[str, Any]:
    exe = app_dir / "ModernSparkle.exe"
    legacy = home.parent / "legacy"

    (home / "profiles").mkdir(parents=True, exist_ok=True)
    legacy.mkdir(parents=True, exist_ok=True)

    lock = home / "instance.lock"
    if lock.exists():
        lock.unlink()

    mixed_port = find_free_port()
    (home / "settings.yaml").write_text(
        json.dumps({"mixed-port": mixed_port, "mode": "rule", "log-level": "info", "showNotifications": False}),
        encoding="utf-8",
    )

    env = dict(
        os.environ,
        CFW_MODERN_HOME=str(home),
        CFW_LEGACY_HOME=str(legacy),
    )
    proc = subprocess.Popen(
        [str(exe), "--home", str(home), "--legacy", str(legacy)],
        env=env,
        cwd=str(app_dir),
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    held: list[socket.socket] = []
    out: dict[str, Any] = {}
    try:
        _, _, active_mixed = wait_for_runtime_controller(home / "runtime.yaml", timeout=30.0)
        wait_for_port_open(active_mixed, timeout=15.0)
        time.sleep(10.0)
        out["idle"] = measure_tree(proc.pid, app_dir)
        if quick:
            return out

        held = drive_loaded_state(active_mixed, srv_port)
        time.sleep(2.0)
        out["loaded"] = measure_tree(proc.pid, app_dir)
        close_sockets(held)
        held = []

        out["trayHidden"] = hide_windows_to_tray(proc.pid)
        time.sleep(10.0)
        out["tray"] = measure_tree(proc.pid, app_dir)
        return out
    finally:
        close_sockets(held)
        kill_windows_tree(proc.pid, dir_prefix=app_dir, home_prefix=home)
        time.sleep(1.0)


# ------------------------------------------------- Lightweight (detach-service)


def bench_lightweight_run(
    app_dir: pathlib.Path,
    home: pathlib.Path,
    srv_port: int,
    tuned_env: bool,
    quick: bool = False,
) -> dict[str, Any]:
    """Emulate the post-detach tree: the SCM service host spawns
    `mihomo.exe -d <home> -f <home>/runtime.yaml` with the inherited (untuned)
    environment. clashmodern-service.exe itself cannot run outside SCM
    (windows-service dispatcher), and installing the service requires
    elevation + HKLM writes outside the allowed scratch boundary, so the host
    process (~2-4 MiB working set for a spawn-and-sleep Rust loop) is not
    included in the measured tree and is called out in the report.
    """
    exe = app_dir / "native" / "mihomo.exe"
    env = dict(os.environ)
    if tuned_env:
        env["GOGC"] = "50"
        env["GOMEMLIMIT"] = "64MiB"
        env["GODEBUG"] = "madvdontneed=1"

    proc = subprocess.Popen(
        [str(exe), "-d", str(home), "-f", str(home / "runtime.yaml")],
        env=env,
        cwd=str(app_dir),
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    held: list[socket.socket] = []
    out: dict[str, Any] = {}
    try:
        _, _, active_mixed = wait_for_runtime_controller(home / "runtime.yaml", timeout=30.0)
        wait_for_port_open(active_mixed, timeout=15.0)
        time.sleep(10.0)
        out["idle"] = measure_tree(proc.pid, app_dir)
        if quick:
            return out

        held = drive_loaded_state(active_mixed, srv_port)
        time.sleep(2.0)
        out["loaded"] = measure_tree(proc.pid, app_dir)
        close_sockets(held)
        held = []
        time.sleep(5.0)
        out["afterLoadSettle"] = measure_tree(proc.pid, app_dir)
        return out
    finally:
        close_sockets(held)
        kill_windows_tree(proc.pid, dir_prefix=app_dir, home_prefix=home)
        time.sleep(1.0)


# ------------------------------------------------------------------ aggregation

STATE_KEYS = {
    "electron": ("idle", "loaded", "tray"),
    "native": ("idle", "loaded", "tray"),
    "clashmodern": ("idle", "loaded", "tray"),
    "lightweight_untuned": ("idle", "loaded", "afterLoadSettle"),
    "lightweight_tuned": ("idle", "loaded", "afterLoadSettle"),
}


def summarize(samples: list[dict[str, Any]], state: str) -> dict[str, Any]:
    """samples: list of per-run dicts with per-state measurement trees."""
    vals, ws_vals, commit_vals, counts, per_proc = [], [], [], [], []
    for s in samples:
        t = s.get(state)
        if not t or t.get("processCount", 0) == 0:
            continue
        vals.append(t["privateWorkingSetMiB"])
        ws_vals.append(t["workingSetMiB"])
        commit_vals.append(t["privateBytesMiB"])
        counts.append(t["processCount"])
        per_proc.append(t["processes"])
    if not vals:
        return {"runs": 0}
    return {
        "runs": len(vals),
        "medianPrivateWorkingSetMiB": round(statistics.median(vals), 2),
        "minPrivateWorkingSetMiB": min(vals),
        "maxPrivateWorkingSetMiB": max(vals),
        "medianWorkingSetMiB": round(statistics.median(ws_vals), 2),
        "medianPrivateBytesMiB": round(statistics.median(commit_vals), 2),
        "medianProcessCount": round(statistics.median(counts), 1),
        "lastProcesses": per_proc[-1],
    }


def format_markdown(results: dict[str, Any]) -> str:
    def cell(entry: dict[str, Any], state: str) -> str:
        summary = entry.get("summary", {}).get(state)
        if not summary or summary.get("runs", 0) == 0:
            return "N/A"
        return (
            f"{summary['medianPrivateWorkingSetMiB']:.1f} "
            f"({summary['minPrivateWorkingSetMiB']:.1f}-{summary['maxPrivateWorkingSetMiB']:.1f}, "
            f"{summary['medianProcessCount']:.0f}p)"
        )

    e = results.get("electron", {})
    n = results.get("native", {})
    c = results.get("clashmodern", {})
    lw_u = results.get("lightweight_untuned", {})
    lw_t = results.get("lightweight_tuned", {})

    lines = [
        (
            f"Benchmark: {results.get('timestamp')} | runs per state: {results.get('runsPerState')} "
            f"| metric: private working set (MiB), median (min-max, process count)"
        ),
        "",
        "| State | Electron `ClashElectron/` | `ClashNative/` | ClashModern | Target | Verdict (CM) |",
        "|---|---|---|---|---|---|",
        f"| Desktop Active Idle | {cell(e, 'idle')} | {cell(n, 'idle')} | {cell(c, 'idle')} | <= {TARGETS_MIB['idle']:.0f} | {'PASS' if c.get('summary', {}).get('idle', {}).get('medianPrivateWorkingSetMiB', 1e9) <= TARGETS_MIB['idle'] else 'MISS'} |",
        f"| Desktop Loaded (150n/50c/500l) | {cell(e, 'loaded')} | {cell(n, 'loaded')} | {cell(c, 'loaded')} | <= {TARGETS_MIB['loaded']:.0f} | {'PASS' if c.get('summary', {}).get('loaded', {}).get('medianPrivateWorkingSetMiB', 1e9) <= TARGETS_MIB['loaded'] else 'MISS'} |",
        f"| Tray-Minimized Soft-Trim | {cell(e, 'tray')} | {cell(n, 'tray')} | {cell(c, 'tray')} | <= {TARGETS_MIB['tray_soft_trim']:.0f} | {'PASS' if c.get('summary', {}).get('tray', {}).get('medianPrivateWorkingSetMiB', 1e9) <= TARGETS_MIB['tray_soft_trim'] else 'MISS'} |",
        f"| Lightweight (service tree, shipped SCM spawn = no Go GC tuning) | N/A | N/A | {cell(lw_u, 'idle')} | <= {TARGETS_MIB['tray_lightweight']:.0f} | {'PASS' if lw_u.get('summary', {}).get('idle', {}).get('medianPrivateWorkingSetMiB', 1e9) <= TARGETS_MIB['tray_lightweight'] else 'MISS'} |",
        f"| Lightweight (service tree, tuned env GOGC=50/GOMEMLIMIT=64) | N/A | N/A | {cell(lw_t, 'idle')} | <= {TARGETS_MIB['tray_lightweight']:.0f} | {'PASS' if lw_t.get('summary', {}).get('idle', {}).get('medianPrivateWorkingSetMiB', 1e9) <= TARGETS_MIB['tray_lightweight'] else 'MISS'} |",
    ]
    return "\n".join(lines)


def main() -> None:
    parser = argparse.ArgumentParser(description="ClashModern memory benchmark vs Electron and Native")
    parser.add_argument(
        "--modern-exe",
        type=pathlib.Path,
        default=REPO_ROOT
        / "ClashModern"
        / "app"
        / "build"
        / "windows"
        / "x64"
        / "runner"
        / "Release"
        / "ModernSparkle.exe",
        help="Path to the staged ModernSparkle.exe; its directory tree is copied into scratch",
    )
    release_version = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
    parser.add_argument(
        "--electron-installer",
        type=pathlib.Path,
        default=REPO_ROOT / "dist" / "ClashElectron" / f"ModernSparkle-Classic-{release_version}-windows-x64-setup.exe",
    )
    parser.add_argument(
        "--native-installer",
        type=pathlib.Path,
        default=REPO_ROOT / "dist" / "ClashNative" / f"ModernSparkle-Native-{release_version}-windows-x64-setup.exe",
    )
    parser.add_argument(
        "--innounp",
        type=pathlib.Path,
        default=None,
        help="Path to innounp.exe (default: CFW_INNOUNP or PATH)",
    )
    parser.add_argument("--skip-electron", action="store_true")
    parser.add_argument("--skip-native", action="store_true")
    parser.add_argument("--skip-lightweight", action="store_true")
    parser.add_argument(
        "--quick-idle", action="store_true", help="Measure only the idle state, one run (fast attribution loop)"
    )
    parser.add_argument("--runs", type=int, default=3, help="Fresh-process runs per state (>=3 for medians)")
    parser.add_argument("--android-pkg", default="", help="Optional Android package name for adb meminfo check")
    parser.add_argument("--json-out", type=pathlib.Path, default=None)
    parser.add_argument("--md-out", type=pathlib.Path, default=None)
    parser.add_argument("--scratch", type=pathlib.Path, default=None)
    opts = parser.parse_args()

    runs = max(1, opts.runs)
    if opts.quick_idle:
        runs = 1

    class BenchServer(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path.startswith("/hold"):
                self.wfile.write(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
                self.wfile.flush()
                time.sleep(15.0)
                return
            body = b"ok"
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_args):
            pass

    httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), BenchServer)
    srv_port = httpd.server_address[1]
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    profile_yaml = build_synthetic_profile(150)
    scratch = opts.scratch or pathlib.Path(os.environ.get("TEMP", tempfile.gettempdir())) / "opencode"
    scratch.mkdir(parents=True, exist_ok=True)

    results: dict[str, Any] = {
        "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "targetsMiB": TARGETS_MIB,
        "runsPerState": runs,
        "metric": "Windows private working set (Win32_PerfFormattedData WorkingSetPrivate); tree = PID ancestry + scratch-dir exe prefix",
    }

    try:
        with tempfile.TemporaryDirectory(dir=scratch, prefix="membench-") as tmp:
            temp_root = pathlib.Path(tmp)
            baseline_file = temp_root / "safety_baseline.json"
            run_safety_check(baseline_file, save_baseline=True)

            # ---- prepare reusable, run-scoped app trees (all inside scratch)
            staging = opts.modern_exe.parent  # ...\Release
            modern_dir = temp_root / "clashmodern"
            log(f"copying ClashModern staging {staging} -> {modern_dir}")
            shutil.copytree(staging, modern_dir)
            modern_home = modern_dir / "home"
            (modern_home / "profiles").mkdir(parents=True, exist_ok=True)
            (modern_dir / "legacy").mkdir(parents=True, exist_ok=True)

            electron_app_dir = None
            if os.name == "nt" and not opts.skip_electron:
                log(f"unpacking Electron installer {opts.electron_installer}")
                e_dir = temp_root / "electron"
                electron_app_dir = unpack_inno(opts.electron_installer, e_dir, opts.innounp)
                data_dir = electron_app_dir / "data"
                (data_dir / "profiles").mkdir(parents=True, exist_ok=True)
                (e_dir / "user-data").mkdir(parents=True, exist_ok=True)
            else:
                results["electron"] = {"skipped": True}

            native_app_dir = None
            if os.name == "nt" and not opts.skip_native:
                if opts.native_installer.exists():
                    log(f"unpacking Native installer {opts.native_installer}")
                    n_dir = temp_root / "native"
                    native_app_dir = unpack_inno(opts.native_installer, n_dir, opts.innounp)
                else:
                    results["native"] = {"skipped": True, "reason": f"Missing {opts.native_installer}"}

            # ---- main reps
            e_samples: list[dict[str, Any]] = []
            n_samples: list[dict[str, Any]] = []
            c_samples: list[dict[str, Any]] = []

            for run_idx in range(runs):
                log(f"=== run {run_idx + 1}/{runs} ===")
                if electron_app_dir:
                    log("electron rep start")
                    try:
                        e_samples.append(
                            bench_electron_run(
                                electron_app_dir,
                                electron_app_dir / "data",
                                temp_root / "electron" / "user-data",
                                srv_port,
                                profile_yaml,
                                quick=opts.quick_idle,
                            )
                        )
                    except Exception as exc:
                        log(f"electron rep failed: {exc!r}")
                        e_samples.append({"error": repr(exc)})
                if native_app_dir:
                    log("native rep start")
                    try:
                        n_samples.append(
                            bench_native_run(
                                native_app_dir,
                                temp_root / "native" / "home",
                                srv_port,
                                profile_yaml,
                                quick=opts.quick_idle,
                            )
                        )
                    except Exception as exc:
                        log(f"native rep failed: {exc!r}")
                        n_samples.append({"error": repr(exc)})
                log("clashmodern rep start")
                try:
                    c_samples.append(
                        bench_clashmodern_run(modern_dir, modern_home, srv_port, profile_yaml, quick=opts.quick_idle)
                    )
                except Exception as exc:
                    log(f"clashmodern rep failed: {exc!r}")
                    c_samples.append({"error": repr(exc)})

            for name, samples in (("electron", e_samples), ("native", n_samples), ("clashmodern", c_samples)):
                if samples:
                    results[name] = {"runs": samples}
                    results[name]["summary"] = {s: summarize(samples, s) for s in STATE_KEYS[name]}
                    if all("error" in s for s in samples):
                        results[name]["skipped"] = True
                        results[name]["reason"] = samples[0]["error"]

            # ---- lightweight (detach-service) emulation, using the last
            #      ClashModern rep's rendered runtime.yaml
            if not opts.skip_lightweight and os.name == "nt" and not opts.quick_idle:
                runtime_yaml = modern_home / "runtime.yaml"
                if runtime_yaml.exists():
                    for tag, tuned in (("lightweight_untuned", False), ("lightweight_tuned", True)):
                        samples: list[dict[str, Any]] = []
                        lw_home = temp_root / f"lw-{tag}" / "home"
                        lw_home.mkdir(parents=True, exist_ok=True)
                        for run_idx in range(runs):
                            log(f"{tag} rep {run_idx + 1}/{runs}")
                            shutil.copy2(runtime_yaml, lw_home / "runtime.yaml")
                            for extra in ("Country.mmdb", "cache.db", "fakeip.cache"):
                                src = modern_home / extra
                                if src.exists():
                                    shutil.copy2(src, lw_home / extra)
                            try:
                                samples.append(
                                    bench_lightweight_run(
                                        modern_dir,
                                        lw_home,
                                        srv_port,
                                        tuned_env=tuned,
                                        quick=opts.quick_idle,
                                    )
                                )
                            except Exception as exc:
                                log(f"{tag} rep failed: {exc!r}")
                                samples.append({"error": repr(exc)})
                        results[tag] = {"runs": samples}
                        results[tag]["summary"] = {s: summarize(samples, s) for s in STATE_KEYS[tag]}
                        results[tag]["caveat"] = (
                            "Emulated post-detach tree: mihomo spawned exactly as "
                            "clashmodern-service.exe does under SCM (-d home -f runtime.yaml). The service "
                            "host process itself (~2-4 MiB) is not measured because SCM registration needs "
                            "elevation and HKLM writes outside the allowed scratch boundary."
                        )
                else:
                    results["lightweight_untuned"] = {"skipped": True, "reason": "no runtime.yaml produced"}

            if opts.android_pkg:
                adb_out = subprocess.check_output(
                    ["adb", "shell", "dumpsys", "meminfo", opts.android_pkg],
                    text=True,
                    encoding="utf-8",
                    errors="replace",
                )
                m = re.search(r"TOTAL PSS:\s+(\d+)", adb_out)
                results["android"] = {
                    "package": opts.android_pkg,
                    "totalPssMiB": round(int(m.group(1)) / 1024.0, 2) if m else None,
                }

            try:
                safety = run_safety_check(baseline_file, verify_baseline=True)
                results["safetyVerifyOk"] = bool(safety.get("ok"))
            except AssertionError as exc:
                results["safetyVerifyOk"] = False
                results["safetyVerifyError"] = str(exc)
                log(f"SAFETY VERIFY FAILURE: {exc}")

            md = format_markdown(results)
            if opts.json_out:
                opts.json_out.parent.mkdir(parents=True, exist_ok=True)
                opts.json_out.write_text(json.dumps(results, indent=2), encoding="utf-8")
            if opts.md_out:
                opts.md_out.parent.mkdir(parents=True, exist_ok=True)
                opts.md_out.write_text(md + "\n", encoding="utf-8")

            print("\n" + md + "\n", flush=True)
            log("benchmark complete")
    finally:
        httpd.shutdown()
        httpd.server_close()


if __name__ == "__main__":
    main()
