"""Black-box FFI E2E test suite for General settings, DNS, Script Test, MMDB, and system proxy."""

from __future__ import annotations

import argparse
import http.server
import json
import os
import pathlib
import shutil
import tempfile
import threading
import time

from dns_fixture import DNSFixture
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


def main() -> None:
    parser = argparse.ArgumentParser(description="ClashModern General FFI E2E flow")
    parser.add_argument("--lib", type=pathlib.Path, default=None, help="Path to clashmodern_core.dll/.so")
    parser.add_argument("--core", type=pathlib.Path, default=None, help="Path to mihomo executable")
    parser.add_argument("--windows", action="store_true", default=(os.name == "nt"))
    parser.add_argument(
        "--system-proxy",
        action="store_true",
        help="Exercise proxy-on/proxy-status/proxy-off and proxy-before.json restore (mutates user DE/registry briefly)",
    )
    parser.add_argument("--scratch", type=pathlib.Path, default=None)
    opts = parser.parse_args()

    is_windows = bool(opts.windows)
    lib_path = resolve_core_lib(opts.lib)
    core_bin = opts.core.resolve() if opts.core else default_core_binary(is_windows)
    mmdb_src = core_bin.parent / "Country.mmdb"
    if not mmdb_src.exists():
        mmdb_src = (
            REPO_ROOT
            / "ClashNative"
            / ".build"
            / "components"
            / ("windows" if is_windows else "linux")
            / "Country.mmdb"
        )
    assert mmdb_src.exists(), f"Missing Country.mmdb near {core_bin}"

    class DatabaseHandler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            content = mmdb_src.read_bytes() if self.path == "/valid" else b"invalid"
            self.send_response(200)
            self.send_header("Content-Length", str(len(content)))
            self.end_headers()
            self.wfile.write(content)

        def log_message(self, *_args):
            pass

    with tempfile.TemporaryDirectory(dir=opts.scratch) as tmp:
        root = pathlib.Path(tmp)
        baseline_file = root / "safety_baseline.json"
        run_safety_check(baseline_file, save_baseline=True)

        home = root / "modern-home"
        legacy = root / "legacy"
        home.mkdir(parents=True, exist_ok=True)
        legacy.mkdir(parents=True, exist_ok=True)
        shutil.copy2(mmdb_src, legacy / "Country.mmdb")

        mixed = find_free_port()
        (home / "settings.yaml").write_text(
            json.dumps({"mixed-port": mixed, "bind-address": "127.0.0.1", "coreSecret": "test +&/=%"}),
            encoding="utf-8",
        )
        os.environ["CFW_MODERN_HOME"] = str(home)

        progress: list[int] = []

        def on_event(evt: dict):
            if evt.get("event") == "geo-progress" and isinstance(evt.get("value"), int):
                progress.append(evt["value"])

        with CmEngine(lib_path, home, legacy, core_bin, "desktop") as engine:
            engine.set_event_handler(on_event)
            state = engine.call("state")
            assert state["connected"], state
            assert "version" in state["version"]
            assert engine.call("network-interfaces")
            assert "coreSecret" not in state["settings"]

            # DNS query + Starlark Script Test
            with DNSFixture() as dns:
                engine.call("setting", key="mixin", value=json.dumps(dns.mixin()))
                engine.call("setting", key="mixinEnabled", value=True)
                for typ, addr in [("A", "192.0.2.38"), ("AAAA", "2001:db8::38")]:
                    reply = engine.call("dns-query", name="cfw-reference.example", key=typ)
                    assert addr in [x["data"] for x in reply.get("Answer", [])], reply

                source = (
                    "def main(ctx, metadata):\n"
                    '  ctx.log(metadata["network"])\n'
                    '  return ctx.resolve_ip(metadata["host"]) + "/" + ctx.geoip("127.0.0.1")'
                )
                result = engine.call(
                    "script-test",
                    text=source,
                    value={"host": "cfw-reference.example", "type": 2, "network": 1},
                )
                assert result["result"] == "192.0.2.38/LAN" and result["logs"] == ["udp"], result
                assert engine.call("configs")["mode"].lower() == "rule"

                try:
                    engine.call(
                        "script-test",
                        text="def main(ctx, metadata):\n  return 7",
                        value={},
                    )
                    raise AssertionError("Invalid Script Test accepted")
                except FfiRpcError as exc:
                    assert "policy name" in str(exc).lower(), str(exc)

                engine.call("setting", key="mixinEnabled", value=False)

            # Port 0 / edit / allow-lan / ipv6 / log-level
            changed = find_free_port()
            for k, v in [
                ("mixed-port", changed),
                ("allow-lan", True),
                ("ipv6", False),
                ("log-level", "debug"),
            ]:
                engine.call("setting", key=k, value=v)
                assert engine.call("configs")[k] == v

            engine.call("setting", key="mixed-port", value=0)
            assert engine.call("configs")["mixed-port"] == 0
            engine.call("setting", key="mixed-port", value=changed)

            # TUN options & defaults & preview-config
            tun_opts = engine.call("general-options")
            tun_opts.update(
                {
                    "stack": "system",
                    "nameserver": ["1.1.1.1"],
                    "fake-ip-filter": ["test.invalid"],
                }
            )
            engine.call("setting", key="tunOptions", value=tun_opts)
            assert engine.call("general-options") == tun_opts
            assert engine.call("general-options", key="defaults")["stack"] == "gvisor"

            engine.call("setting", key="mixin", value="mixin:\n  tcp-concurrent: true\n")
            engine.call("setting", key="mixinEnabled", value=True)
            assert "tcp-concurrent: true" in engine.call("preview-config")

            # MMDB validation & progress callback
            server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), DatabaseHandler)
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                url = f"http://127.0.0.1:{server.server_port}"
                original = (home / "Country.mmdb").read_bytes()
                try:
                    engine.call("update-mmdb", url=url + "/bad")
                    raise AssertionError("Invalid Country.mmdb accepted")
                except FfiRpcError:
                    pass
                assert (home / "Country.mmdb").read_bytes() == original

                engine.call("update-mmdb", url=url + "/valid", choice="progress")
                time.sleep(0.1)
                assert progress and progress[-1] == 100 and progress == sorted(set(progress)), progress
                assert engine.call("state")["connected"]
            finally:
                server.shutdown()
                server.server_close()

            # System proxy check (opt-in on live Windows desktop to avoid touching user proxy state unexpectedly)
            if opts.system_proxy:
                try:
                    engine.call("proxy-on")
                    assert engine.call("proxy-status") is True
                    assert (home / "proxy-before.json").exists()
                finally:
                    engine.call("proxy-off")
                    assert engine.call("proxy-status") is False
            else:
                # Non-mutating read check
                _ = engine.call("proxy-status")

            # Random mixed port on next open
            engine.call("setting", key="randomMixedPort", value=True)
            engine.trim_memory()

        with CmEngine(lib_path, home, legacy, core_bin, "desktop") as engine:
            res = engine.call("state")
            assert res["connected"] and res["settings"]["mixed-port"] != changed

        # Broken profile resilience: core binary intact, active profile invalid YAML -> connected=False, version intact
        profiles_dir = home / "profiles"
        profiles_dir.mkdir(parents=True, exist_ok=True)
        (profiles_dir / "broken.yaml").write_text("rules: [", encoding="utf-8")
        (profiles_dir / "list.yml").write_text(
            "index: 0\nfiles:\n  - {time: broken.yaml, name: broken}\n",
            encoding="utf-8",
        )
        with CmEngine(lib_path, home, legacy, core_bin, "desktop") as engine:
            broken_state = engine.call("state")
            assert not broken_state["connected"]
            assert broken_state["version"]["version"] == state["version"]["version"]
            assert broken_state.get("error")

        run_safety_check(baseline_file, verify_baseline=True)
        print(
            json.dumps(
                {
                    "passed": True,
                    "version": state["version"]["version"],
                    "systemProxyTested": bool(opts.system_proxy),
                },
                ensure_ascii=False,
            )
        )


if __name__ == "__main__":
    main()
