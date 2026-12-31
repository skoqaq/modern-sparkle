"""Black-box FFI E2E test suite for clashmodern_core + real mihomo v1.19.34."""

from __future__ import annotations

import argparse
import base64
import http.server
import json
import os
import pathlib
import re
import shutil
import socket
import tarfile
import tempfile
import threading
import time
import urllib.parse
import urllib.request
import zipfile

from ffi_harness import (
    REPO_ROOT,
    CmEngine,
    FfiRpcError,
    find_free_port,
    resolve_core_lib,
    run_safety_check,
)


def default_core_binary(is_windows: bool) -> pathlib.Path:
    sub = "windows" if is_windows else "linux"
    name = "mihomo.exe" if is_windows else "mihomo"
    for base in [
        REPO_ROOT / "ClashModern" / "app" / "build" / "windows" / "x64" / "runner" / "Release" / "native",
        REPO_ROOT / "ClashNative" / ".build" / "components" / sub,
    ]:
        p = base / name
        if p.exists():
            return p.resolve()
    raise FileNotFoundError(f"Could not find {name}")


def prepare_subconverter(scratch_dir: pathlib.Path, explicit: pathlib.Path | None, is_windows: bool) -> pathlib.Path:
    if explicit is not None:
        return explicit.resolve()
    env_dir = os.environ.get("CFW_SUBCONVERTER_DIR", "").strip()
    if env_dir and pathlib.Path(env_dir).exists():
        return pathlib.Path(env_dir).resolve()

    dest = scratch_dir / "subconverter-fixture"
    dest.mkdir(parents=True, exist_ok=True)
    release_version = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
    if is_windows:
        archive = REPO_ROOT / "dist" / "Subconverter" / f"CFW.Subconverter.{release_version}.windows-x64.zip"
        if not archive.exists():
            raise FileNotFoundError(f"Missing subconverter archive: {archive}")
        with zipfile.ZipFile(archive, "r") as zf:
            zf.extractall(dest)
        nested = dest / "CFW-Subconverter"
        return nested if (nested / "pref.toml").exists() else dest

    archive = REPO_ROOT / "dist" / "Subconverter" / f"CFW.Subconverter.{release_version}.linux-amd64.tar.gz"
    if not archive.exists():
        raise FileNotFoundError(f"Missing subconverter archive: {archive}")
    with tarfile.open(archive, "r:gz") as tf:
        tf.extractall(dest)
    for cand in [dest / "cfw-subconverter", dest / "CFW-Subconverter", dest / "subconverter", dest]:
        if (cand / "pref.toml").exists():
            return cand
    return dest


def http_get_via_mixed_proxy(proxy_port: int, target_url: str, timeout: float = 10.0) -> tuple[int, str]:
    parsed = urllib.parse.urlsplit(target_url)
    with socket.create_connection(("127.0.0.1", proxy_port), timeout=timeout) as sock:
        req = (f"GET {target_url} HTTP/1.1\r\nHost: {parsed.netloc}\r\nConnection: close\r\n\r\n").encode("ascii")
        sock.sendall(req)
        chunks = []
        while True:
            buf = sock.recv(4096)
            if not buf:
                break
            chunks.append(buf)
    raw = b"".join(chunks).decode("utf-8", errors="replace")
    head, _, body = raw.partition("\r\n\r\n")
    status_line = head.splitlines()[0] if head else ""
    code = int(status_line.split()[1]) if len(status_line.split()) >= 2 else 0
    return code, body


def open_hold_via_mixed_proxy(proxy_port: int, target_url: str) -> socket.socket:
    parsed = urllib.parse.urlsplit(target_url)
    sock = socket.create_connection(("127.0.0.1", proxy_port), timeout=10.0)
    req = (f"GET {target_url} HTTP/1.1\r\nHost: {parsed.netloc}\r\nConnection: keep-alive\r\n\r\n").encode("ascii")
    sock.sendall(req)
    sock.settimeout(5.0)
    sock.recv(1024)
    return sock


def main() -> None:
    parser = argparse.ArgumentParser(description="ClashModern core FFI E2E flow")
    parser.add_argument("--lib", type=pathlib.Path, default=None, help="Path to clashmodern_core.dll/.so")
    parser.add_argument("--core", type=pathlib.Path, default=None, help="Path to mihomo executable")
    parser.add_argument("--subconverter", type=pathlib.Path, default=None, help="Path to external subconverter dir")
    parser.add_argument("--windows", action="store_true", default=(os.name == "nt"))
    parser.add_argument("--service", action="store_true", help="Exercise isolated service-mode toggle")
    parser.add_argument("--scratch", type=pathlib.Path, default=None)
    opts = parser.parse_args()

    is_windows = bool(opts.windows)
    lib_path = resolve_core_lib(opts.lib)
    core_bin = opts.core.resolve() if opts.core else default_core_binary(is_windows)

    sub_state = {
        "mode": "v1",
        "port": 0,
    }

    class FixtureHandler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            path = urllib.parse.urlsplit(self.path).path
            if path == "/sub":
                body = (
                    "\ufeff"
                    "proxies:\n"
                    "  - { name: DemoNode, type: http, server: 127.0.0.1, port: 65534 }\n"
                    "proxy-groups:\n"
                    "  - { name: UPDATED, type: select, proxies: [DIRECT, REJECT, DemoNode] }\n"
                    "rule-providers:\n"
                    "  demo-rules:\n"
                    "    type: http\n"
                    "    behavior: classical\n"
                    f"    url: http://127.0.0.1:{sub_state['port']}/rule-provider.yaml\n"
                    "    path: ./ruleset/demo-rules.yaml\n"
                    "    interval: 86400\n"
                    "rules:\n"
                    "  - RULE-SET,demo-rules,DIRECT\n"
                    "  - DOMAIN-SUFFIX,alpha-service.test,UPDATED\n"
                    "  - MATCH,UPDATED\n"
                ).encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/yaml; charset=utf-8")
                self.send_header("Content-Disposition", "attachment; filename*=UTF-8''e2e-demo.yaml")
                self.send_header(
                    "Subscription-Userinfo",
                    "expire=1924922096; upload=1024; download=4096; total=16384",
                )
                self.send_header("Profile-Update-Interval", "24")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return

            if path == "/sub-bom-import":
                tag = "v1" if sub_state["mode"] == "v1" else "v2"
                extra = "  - DOMAIN,merged.example.test,DIRECT\n" if tag == "v2" else ""
                body = (
                    "\ufeff"
                    "# subscription-userinfo: upload=2048; download=8192; total=32768; expire=1924922096\n"
                    "proxy-groups:\n"
                    "  - { name: DIFFGRP, type: select, proxies: [DIRECT, REJECT] }\n"
                    "rules:\n"
                    f"{extra}"
                    "  - DOMAIN,base.example.test,DIFFGRP\n"
                    "  - MATCH,DIFFGRP\n"
                ).encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/yaml; charset=utf-8")
                self.send_header("Content-Disposition", 'attachment; filename="bom-import.yaml"')
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return

            if path == "/sub-empty":
                self.send_response(200)
                self.send_header("Content-Type", "text/yaml; charset=utf-8")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return

            if path == "/rule-provider.yaml":
                body = b"payload:\n  - DOMAIN,provider-hit.test\n"
                self.send_response(200)
                self.send_header("Content-Type", "text/yaml; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return

            if path == "/ping":
                body = b"cm-e2e-ok"
                self.send_response(200)
                self.send_header("Content-Type", "text/plain; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return

            if path == "/hold":
                body = b"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nhold"
                self.wfile.write(body)
                self.wfile.flush()
                time.sleep(2.0)
                return

            self.send_response(404)
            self.end_headers()

        def log_message(self, *_args):
            pass

    httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), FixtureHandler)
    sub_state["port"] = httpd.server_address[1]
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    try:
        with tempfile.TemporaryDirectory(dir=opts.scratch) as tmp:
            root = pathlib.Path(tmp)
            baseline_file = root / "safety_baseline.json"
            run_safety_check(baseline_file, save_baseline=True)

            subconv_dir = prepare_subconverter(root, opts.subconverter, is_windows)
            os.environ["CFW_SUBCONVERTER_DIR"] = str(subconv_dir)

            legacy = root / "legacy"
            profiles = legacy / "订阅 profiles"
            profiles.mkdir(parents=True)
            mixed_port = find_free_port()
            (legacy / "config.yaml").write_text(f"mixed-port: {mixed_port}\n", encoding="utf-8")
            (legacy / "cfw-settings.yaml").write_text("profilePath: '订阅 profiles'\n", encoding="utf-8")

            mmdb_src = core_bin.parent / "Country.mmdb"
            if mmdb_src.exists():
                shutil.copy2(mmdb_src, legacy / "Country.mmdb")

            rows = [
                {
                    "time": "123.yml",
                    "name": "上海",
                    "url": f"http://127.0.0.1:{sub_state['port']}/sub",
                    "subInfo": {"expire": 1924922096},
                    "selected": [{"name": "OLD", "now": "REJECT"}],
                },
                {"time": "456.yml", "name": "local", "url": ""},
            ]
            (profiles / "list.yml").write_text(
                json.dumps({"files": rows, "index": 0, "custom": "keep"}, ensure_ascii=False),
                encoding="utf-8",
            )
            for fname, group in [("123.yml", "OLD"), ("456.yml", "LOCAL")]:
                (profiles / fname).write_text(
                    f"proxy-groups: [{{name: {group}, type: select, proxies: [DIRECT, REJECT]}}]\n"
                    # GEOIP rule forces GeoIP/MMDB init at core start; regresses the
                    # `\\?\` home path that mihomo's path.Join turns invalid on Windows.
                    f'rules: ["GEOIP,CN,DIRECT", "MATCH,{group}"]\n',
                    encoding="utf-8",
                )

            home = root / "modern-home"
            os.environ["CFW_MODERN_HOME"] = str(home)

            with CmEngine(lib_path, home, legacy, core_bin, "desktop") as engine:
                first = engine.call("state")
                assert first["connected"], f"Engine not connected: {first}"
                assert first["catalog"]["index"] == 0
                assert "\\\\?\\" not in json.dumps(first, ensure_ascii=False)
                # First launch links the shared CFW catalog in place instead of copying.
                assert first["profilesLinked"] is True, first
                assert pathlib.Path(first["profiles"]).resolve() == profiles.resolve(), first
                assert first["profilesLinkPrompt"] is False
                assert first["legacyProfiles"] is None

                # Optimistic rebase: a second instance on the same linked catalog writes first.
                other_home = root / "other-home"
                with CmEngine(lib_path, other_home, legacy, core_bin, "android") as other:
                    assert other.call("state")["profilesLinked"] is True
                    other.call("rename", id="123.yml", name="FromOther")
                engine.call("rename", id="456.yml", name="FromMine")
                merged_text = (profiles / "list.yml").read_text(encoding="utf-8")
                assert "FromOther" in merged_text and "FromMine" in merged_text, merged_text
                engine.call("rename", id="456.yml", name="local")
                engine.call("rename", id="123.yml", name="上海")

                groups = engine.call("preferences-schema")
                # schema_json applies the host platform gate (desktop includes
                # both windows and linux; System Proxy is Windows-only).
                platform_groups = list(groups)
                expected_groups = 16 if is_windows else 15
                assert len(platform_groups) == expected_groups, (
                    f"Expected {expected_groups} preference groups, got {len(platform_groups)}"
                )

                engine.call("setting", key="fontFamily", value="MiSans")
                assert engine.call("state")["settings"]["fontFamily"] == "MiSans"
                engine.call("reset-preferences")
                after_reset = engine.call("state")
                assert after_reset["settings"]["fontFamily"] == ""
                assert after_reset["catalog"] == first["catalog"]

                engine.call("setting", key="showNotifications", value=False)
                runtime_path = home / "runtime.yaml"
                old_secret = re.search(r"^secret:\s*(.+)$", runtime_path.read_text(encoding="utf-8"), re.MULTILINE)
                assert old_secret is not None
                engine.call("renew-secret")
                assert engine.call("state")["connected"]
                new_secret = re.search(r"^secret:\s*(.+)$", runtime_path.read_text(encoding="utf-8"), re.MULTILINE)
                assert new_secret is not None and new_secret.group(1) != old_secret.group(1)

                # Boa JS mixin (no-intl + 8s guard)
                engine.call(
                    "setting",
                    key="mixinJsText",
                    value=(
                        "module.exports.parse=({content},{yaml})=>{"
                        "const x=yaml.parse(content);"
                        'x["unified-delay"]=true;'
                        "return yaml.stringify(x)}"
                    ),
                )
                engine.call("setting", key="mixinType", value="JavaScript")
                engine.call("setting", key="mixinEnabled", value=True)
                assert "unified-delay: true" in runtime_path.read_text(encoding="utf-8")
                engine.call("setting", key="mixinEnabled", value=False)

                engine.call("clear-fakeip")
                engine.call("clear-dns")

                # JS action script
                engine.call(
                    "setting",
                    key="scriptsText",
                    value=(
                        "scripts:\n"
                        "  profile:\n"
                        "    code: 'module.exports.run=(p,{console})=>{console.log(p.name);return p.name}'\n"
                    ),
                )
                assert engine.call("run-action", key="profile", id="123.yml") == "上海"
                assert "上海" in engine.call("actions-log")

                # Local profile model & stale revision check
                local_info = engine.call("profile-info", id="456.yml")
                assert local_info["url"] == ""
                initial_model = engine.call("profile-model", id="456.yml")
                changed_rules = ["DOMAIN,example.test,DIRECT", *initial_model["rules"]]
                engine.call(
                    "profile-model-save",
                    id="456.yml",
                    text=initial_model["revision"],
                    value={"rules": changed_rules},
                )
                try:
                    engine.call(
                        "profile-model-save",
                        id="456.yml",
                        text=initial_model["revision"],
                        value={"rules": []},
                    )
                    raise AssertionError("Stale profile-model-save revision was accepted")
                except FfiRpcError as exc:
                    assert "changed on disk" in str(exc).lower(), str(exc)

                after_model = engine.call("profile-model", id="456.yml")
                assert after_model["rules"] == changed_rules
                engine.call(
                    "profile-model-save",
                    id="456.yml",
                    text=after_model["revision"],
                    value={"rules": initial_model["rules"]},
                )

                # QR, parsers, copy, settings, diff3
                remote_info = engine.call("profile-info", id="123.yml")
                qr_b64 = engine.call("profile-qr", id="123.yml", key="scheme")
                assert base64.b64decode(qr_b64).startswith(b"\x89PNG")
                assert engine.call("profile-parsers", id="123.yml") == []

                engine.call("profile-copy", id="123.yml", name="Local duplicate")
                dup = next(f for f in engine.call("state")["catalog"]["files"] if f["name"] == "Local duplicate")
                assert dup["url"] == ""
                assert engine.call("read", id=dup["time"]) == engine.call("read", id="123.yml")
                engine.call("delete", id=dup["time"])

                engine.call("select", id="123.yml")
                engine.call("profile-settings", id="123.yml", value={**remote_info, "interval": 0})
                assert not engine.call("profile-diff", id="123.yml")["exists"]
                assert engine.call("profile-diff", id="123.yml", key="init")["exists"]
                engine.call("profile-diff", id="123.yml", key="delete")
                assert not engine.call("profile-diff", id="123.yml")["exists"]

                times = engine.call("profile-times")
                assert set(times) == {"123.yml", "456.yml"} and all(t > 0 for t in times.values())

                # Proxy selection & restoration
                assert engine.call("proxies")["proxies"]["OLD"]["now"] == "REJECT"

                if opts.service:
                    try:
                        engine.call("service-mode", value=True)
                        assert engine.call("service-status") and engine.call("state")["connected"]
                        engine.call("restart")
                        assert engine.call("service-status")
                    finally:
                        engine.call("service-mode", value=False)
                    assert not engine.call("service-status") and engine.call("state")["connected"]

                # Download new subscription with BOM + Content-Disposition + Subscription-Userinfo comment
                dl = engine.call(
                    "download",
                    url=f"http://127.0.0.1:{sub_state['port']}/sub-bom-import",
                )
                assert dl["name"] == "bom-import.yaml", dl
                assert dl["subInfo"]["download"] == 8192, dl
                dl_id = dl["time"]

                # Empty-response guard: switching URL to /sub-empty must fail & keep original file intact
                before_empty_bytes = (home / "profiles" / dl_id).read_bytes()
                dl_info = engine.call("profile-info", id=dl_id)
                engine.call(
                    "profile-settings",
                    id=dl_id,
                    value={**dl_info, "url": f"http://127.0.0.1:{sub_state['port']}/sub-empty"},
                )
                try:
                    engine.call("refresh", id=dl_id)
                    raise AssertionError("Empty subscription response was accepted")
                except FfiRpcError:
                    pass
                assert (home / "profiles" / dl_id).read_bytes() == before_empty_bytes

                # Restore URL and test clean diff3 merge + conflict preservation
                engine.call(
                    "profile-settings",
                    id=dl_id,
                    value={**dl_info, "url": f"http://127.0.0.1:{sub_state['port']}/sub-bom-import"},
                )
                engine.call("select", id=dl_id)
                assert engine.call("profile-diff", id=dl_id, key="init")["exists"]
                edited_text = engine.call("read", id=dl_id).replace(
                    "MATCH,DIFFGRP", "DOMAIN,user-custom.test,DIRECT\n  - MATCH,DIFFGRP"
                )
                engine.call("edit", id=dl_id, text=edited_text)
                sub_state["mode"] = "v2"
                engine.call("refresh", id=dl_id)
                merged_text = engine.call("read", id=dl_id)
                assert "merged.example.test" in merged_text and "user-custom.test" in merged_text, merged_text

                # Force conflict on same line & ensure runtime.yaml stays untouched
                runtime_before_conflict = runtime_path.read_text(encoding="utf-8")
                conflict_edit = merged_text.replace("merged.example.test", "local-conflict.example.test")
                engine.call("edit", id=dl_id, text=conflict_edit)
                # Refresh against v1 -> same line changed upstream & locally -> diff3 conflict
                sub_state["mode"] = "v1"
                try:
                    engine.call("refresh", id=dl_id)
                    raise AssertionError("Conflicting refresh succeeded")
                except FfiRpcError as exc:
                    assert "conflict" in str(exc).lower()
                change_txt = engine.call("read", id=dl_id)
                assert "<<<<<<<" in change_txt and "local-conflict.example.test" in change_txt
                assert "<<<<<<<" not in (home / "profiles" / dl_id).read_text(encoding="utf-8")
                assert runtime_path.read_text(encoding="utf-8") == runtime_before_conflict
                engine.call("delete", id=dl_id)

                # Switch local & reorder & refresh 123.yml
                engine.call("select", id="456.yml")
                assert engine.call("proxies")["proxies"]["LOCAL"]["now"] == "DIRECT"
                engine.call("reorder", order=["456.yml", "123.yml"])
                assert engine.call("state")["catalog"]["index"] == 0

                refreshed = engine.call("refresh", id="123.yml")
                assert refreshed["subInfo"]["download"] == 4096
                engine.call("select", id="123.yml")
                proxies_payload = engine.call("proxies")
                assert "UPDATED" in proxies_payload["proxies"]
                engine.call("choice", group="UPDATED", choice="REJECT")
                assert engine.call("proxies")["proxies"]["UPDATED"]["now"] == "REJECT"
                engine.call("choice", group="UPDATED", choice="DIRECT")

                # Rules, rule-providers, providers
                rules_res = engine.call("rules")
                assert "rules" in rules_res and len(rules_res["rules"]) >= 2, rules_res
                rp_res = engine.call("rule-providers")
                assert "providers" in rp_res and "demo-rules" in rp_res["providers"], rp_res
                engine.call("refresh-rule-provider", name="demo-rules")
                prov_res = engine.call("providers")
                assert "providers" in prov_res, prov_res

                # Invalid YAML edit rejection
                try:
                    engine.call("edit", id="123.yml", text="foo: [")
                    raise AssertionError("Bad YAML edit accepted")
                except FfiRpcError:
                    pass
                assert "UPDATED" in engine.call("proxies")["proxies"]

                # Rename
                engine.call("rename", id="456.yml", name="本地测试")
                assert engine.call("state")["catalog"]["files"][0]["name"] == "本地测试"

                # Live HTTP traffic through mixed-port + connections + connection-list + close + logs
                observed_port = engine.call("configs")["mixed-port"]
                assert observed_port == mixed_port, (observed_port, mixed_port)
                code, body = http_get_via_mixed_proxy(observed_port, f"http://127.0.0.1:{sub_state['port']}/ping")
                assert code == 200 and body == "cm-e2e-ok", (code, body)

                hold_sock = open_hold_via_mixed_proxy(observed_port, f"http://127.0.0.1:{sub_state['port']}/hold")
                try:
                    time.sleep(0.2)
                    rows = engine.call("connections")
                    assert "connections" in rows
                    totals = engine.call("traffic-totals")
                    assert totals == {k: rows[k] for k in ("uploadTotal", "downloadTotal")}

                    conn_view = engine.call(
                        "connection-list",
                        offset=0,
                        limit=50,
                        key="Time",
                        reverse=False,
                        frozen=False,
                        text="127\\.0\\.0\\.1",
                    )
                    assert "connections" in conn_view
                    engine.call("close")
                finally:
                    hold_sock.close()

                logs = engine.call("logs")
                assert isinstance(logs, list)

                # Validate config (mihomo -t)
                engine.call("validate")

                # Subconverter discovery / start / /version / /sub / stop
                sc_status = engine.call("subconverter-status")
                assert sc_status.get("available") is True, sc_status
                sc_started = engine.call("subconverter-start")
                sc_url = sc_started["url"]
                with urllib.request.urlopen(f"{sc_url}version", timeout=10) as resp:
                    ver_txt = resp.read().decode("utf-8", errors="replace")
                    assert resp.status == 200 and "subconverter" in ver_txt.lower(), ver_txt
                sub_q = urllib.parse.urlencode(
                    {
                        "target": "clash",
                        "url": f"http://127.0.0.1:{sub_state['port']}/sub",
                    }
                )
                with urllib.request.urlopen(f"{sc_url}sub?{sub_q}", timeout=15) as resp:
                    conv_yaml = resp.read().decode("utf-8", errors="replace")
                    assert resp.status == 200 and "proxies:" in conv_yaml and "rules:" in conv_yaml
                sc_stopped = engine.call("subconverter-stop")
                assert sc_stopped.get("running") is False

                # Delete & link-folder / import-folder
                engine.call("delete", id="456.yml")
                assert engine.call("state")["catalog"]["index"] == 0

                shared = root / "shared catalog"
                shutil.copytree(profiles, shared)
                engine.call("link-folder", path=str(shared))
                assert engine.call("state")["catalog"]["files"][0]["name"] == "上海"
                engine.call("rename", id="123.yml", name="共享订阅")
                assert "共享订阅" in (shared / "list.yml").read_text(encoding="utf-8")

                engine.call("import-folder", path=str(legacy))
                engine.call("rename", id="123.yml", name="独立订阅")
                assert "独立订阅" not in (shared / "list.yml").read_text(encoding="utf-8")

                # The independent copy offers the one-time merge-and-link prompt.
                st = engine.call("state")
                assert st["profilesLinked"] is False, st
                assert pathlib.Path(st["legacyProfiles"]).resolve() == profiles.resolve(), st
                assert st["profilesLinkPrompt"] is True, st
                engine.call("dismiss-profiles-link")
                assert engine.call("state")["profilesLinkPrompt"] is False
                # Add a subscription that exists only in the copy, then merge and link.
                local_yaml = root / "local-only.yaml"
                local_yaml.write_text(
                    'proxy-groups: [{name: ONLY, type: select, proxies: [DIRECT, REJECT]}]\nrules: ["MATCH,ONLY"]\n',
                    encoding="utf-8",
                )
                engine.call("import", path=str(local_yaml))
                backups_before = len([p for p in home.iterdir() if p.name.startswith("profiles-backup-")])
                linked = engine.call("link-default-profiles")
                assert linked["merged"] == 1, linked
                assert pathlib.Path(linked["profiles"]).resolve() == profiles.resolve()
                shared_after = (profiles / "list.yml").read_text(encoding="utf-8")
                assert "local-only.yaml" in shared_after
                # Local renames of entries already in the shared catalog keep the shared row.
                assert "独立订阅" not in shared_after
                after = engine.call("state")
                new_time = next(f["time"] for f in after["catalog"]["files"] if f["name"] == "local-only.yaml")
                assert (profiles / new_time).is_file()
                assert after["profilesLinked"] is True
                assert after["profilesLinkPrompt"] is False
                assert after["legacyProfiles"] is None
                backups = [p for p in home.iterdir() if p.name.startswith("profiles-backup-")]
                assert len(backups) == backups_before + 1, backups

                # Memory trim hook
                engine.trim_memory()

            run_safety_check(baseline_file, verify_baseline=True)
            print(
                json.dumps(
                    {
                        "passed": True,
                        "version": first["version"],
                        "preferencesGroups": len(platform_groups),
                        "mixedPort": mixed_port,
                        "subconverter": sc_url,
                    },
                    ensure_ascii=False,
                )
            )
    finally:
        httpd.shutdown()
        httpd.server_close()


if __name__ == "__main__":
    main()
