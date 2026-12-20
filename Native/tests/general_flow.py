"""Exercise General against the installed bridge and core, with disposable profiles."""

import argparse
import http.server
import json
import os
import re
import socket
import subprocess
import tempfile
import threading
import urllib.parse
from pathlib import Path

from dns_fixture import DNSFixture

p = argparse.ArgumentParser()
p.add_argument("native", type=Path)
p.add_argument("work", type=Path)
opt = p.parse_args()
native = opt.native.resolve()
opt.work.mkdir(parents=True, exist_ok=True)
suffix = ".exe" if os.name == "nt" else ""
bridge = native / ("cfw-bridge" + suffix)
core = native / ("mihomo" + suffix)
tag = re.search(r"Mihomo(?: Meta)? (\S+)", subprocess.check_output([core, "-v"], text=True))[1]


def port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class Database(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        content = (native / "Country.mmdb").read_bytes() if self.path == "/valid" else b"invalid"
        self.send_response(200)
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        self.wfile.write(content)

    def log_message(self, *_):
        pass


with tempfile.TemporaryDirectory(dir=opt.work) as d:
    work = Path(d)
    home = work / "data"
    home.mkdir()
    mixed = port()
    (home / "settings.yaml").write_text(
        json.dumps({"mixed-port": mixed, "bind-address": "127.0.0.1", "coreSecret": "test +&/=%"}),
        encoding="utf-8",
    )
    capture = work / "opened"
    helper = native / ("cfw-system" + suffix)
    env = dict(os.environ)
    if os.name != "nt":
        opener = work / "xdg-open"
        opener.write_text('#!/bin/sh\nprintf "%s" "$1" > "$CFW_OPENED"\n', encoding="utf-8")
        opener.chmod(0o755)
        env.update(PATH=str(work) + os.pathsep + env["PATH"], CFW_OPENED=str(capture))

    def start():
        return subprocess.Popen(
            [bridge, "--home", home, "--legacy", work / "legacy", "--system", helper],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
            encoding="utf8",
            env=env,
        )

    proc = start()
    progress = []

    def call(method, **args):
        proc.stdin.write(json.dumps({"id": 1, "method": method, "args": args}) + "\n")
        proc.stdin.flush()
        reply = json.loads(proc.stdout.readline())
        while reply.get("event") == "geo-progress":
            progress.append(reply["value"])
            reply = json.loads(proc.stdout.readline())
        if reply.get("error"):
            raise RuntimeError(reply["error"])
        return reply.get("result")

    def end():
        proc.stdin.close()
        assert proc.wait(15) == 0

    try:
        state = call("state")
        assert state["connected"] and state["version"]["version"] == tag
        assert call("network-interfaces")
        assert "coreSecret" not in state["settings"]
        if os.name != "nt":
            import time

            call("dashboard")
            for _ in range(30):
                if capture.exists():
                    break
                time.sleep(0.05)
            url = urllib.parse.urlsplit(capture.read_text(encoding="utf-8"))
            assert (url.scheme, url.netloc, url.query) == ("https", "clash.razord.top", "")
            args = urllib.parse.parse_qs(url.fragment.split("?", 1)[1])
            assert args == {
                "host": ["127.0.0.1"],
                "port": [state["controller"].split(":")[1]],
                "secret": ["test +&/=%"],
            }
        with DNSFixture() as dns:
            call("setting", key="mixin", value=json.dumps(dns.mixin()))
            call("setting", key="mixinEnabled", value=True)
            for typ, addr in [("A", "192.0.2.38"), ("AAAA", "2001:db8::38")]:
                reply = call("dns-query", name="cfw-reference.example", key=typ)
                assert addr in [x["data"] for x in reply.get("Answer", [])], reply
            source = 'def main(ctx, metadata):\n  ctx.log(metadata["network"])\n  return ctx.resolve_ip(metadata["host"]) + "/" + ctx.geoip("127.0.0.1")'
            result = call("script-test", text=source, value={"host": "cfw-reference.example", "type": 2, "network": 1})
            assert result["result"] == "192.0.2.38/LAN" and result["logs"] == ["udp"], result
            assert call("configs")["mode"].lower() == "rule"
            try:
                call("script-test", text="def main(ctx, metadata):\n  return 7", value={})
            except RuntimeError as e:
                assert "policy name" in str(e)
            else:
                raise AssertionError("invalid Script Test accepted")
            call("setting", key="mixinEnabled", value=False)
            print("Official core DNS A/AAAA, local Script Test and unchanged live rule mode passed")
        changed = port()
        for k, v in [("mixed-port", changed), ("allow-lan", True), ("ipv6", False), ("log-level", "debug")]:
            call("setting", key=k, value=v)
            assert call("configs")[k] == v
        call("setting", key="mixed-port", value=0)
        assert call("configs")["mixed-port"] == 0
        call("setting", key="mixed-port", value=changed)
        opts = call("general-options")
        opts.update({"stack": "system", "nameserver": ["1.1.1.1"], "fake-ip-filter": ["test.invalid"]})
        call("setting", key="tunOptions", value=opts)
        assert call("general-options") == opts
        assert call("general-options", key="defaults")["stack"] == "gvisor"
        call("setting", key="mixin", value="mixin:\n  tcp-concurrent: true\n")
        call("setting", key="mixinEnabled", value=True)
        assert "tcp-concurrent: true" in call("preview-config")
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Database)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            url = f"http://127.0.0.1:{server.server_port}"
            original = (home / "Country.mmdb").read_bytes()
            try:
                call("update-mmdb", url=url + "/bad")
            except RuntimeError:
                pass
            else:
                raise AssertionError("Invalid database accepted")
            assert original == (home / "Country.mmdb").read_bytes()
            call("update-mmdb", url=url + "/valid", choice="progress")
            assert progress and progress[-1] == 100 and progress == sorted(set(progress))
            assert call("state")["connected"]
        finally:
            server.shutdown()
            server.server_close()
        call("setting", key="randomMixedPort", value=True)
        end()
        proc = start()
        result = call("state")
        assert result["connected"] and result["settings"]["mixed-port"] != changed
        end()
        # Keep the real binary installed while making the selected profile fail validation.
        profile = home / "profiles"
        (profile / "broken.yaml").write_text("rules: [", encoding="utf-8")
        (profile / "list.yml").write_text("index: 0\nfiles:\n  - {time: broken.yaml, name: broken}\n", encoding="utf-8")
        proc = start()
        state = call("state")
        assert not state["connected"] and state["version"]["version"] == tag, state["error"]
        print(
            tag,
            "live and offline version, port 0/edit/random, LAN, IPv6, logging, TUN preferences, Mixin preview and GeoIP passed",
        )
    finally:
        if proc.poll() is None:
            end()
