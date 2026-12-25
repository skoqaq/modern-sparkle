"""Exercise the packaged stdio bridge against its actual Mihomo executable."""

import argparse
import http.server
import json
import os
import pathlib
import re
import shutil
import socket
import subprocess
import tempfile
import threading

parser = argparse.ArgumentParser()
parser.add_argument("native", type=pathlib.Path)
parser.add_argument("--windows", action="store_true")
parser.add_argument(
    "--service", action="store_true", help="exercise service installation and removal on an isolated test host"
)
parser.add_argument("--scratch", type=pathlib.Path, default=None)
opts = parser.parse_args()
native = opts.native.resolve()


def guest(p):
    return (
        subprocess.check_output(["wslpath", "-w", str(p)], text=True).strip()
        if opts.windows and os.name != "nt"
        else str(p)
    )


def same_guest_path(a, b):
    a = str(a).replace("\\", "/").rstrip("/")
    b = str(b).replace("\\", "/").rstrip("/")
    if opts.windows:
        return a.lower() == b.lower()
    return a == b


class Provider(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Subscription-Userinfo", "expire=1924922096; upload=1024; download=4096; total=16384")
        self.end_headers()
        self.wfile.write(
            b'proxy-groups: [{name: UPDATED, type: select, proxies: [DIRECT]}]\nrules: ["MATCH,UPDATED"]\n'
        )

    def log_message(self, *args):
        pass


httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Provider)
thread = threading.Thread(target=httpd.serve_forever, daemon=True)
thread.start()
suffix = ".exe" if opts.windows else ""
with tempfile.TemporaryDirectory(dir=opts.scratch or native.parent) as t:
    root = pathlib.Path(t)
    legacy = root / "legacy"
    profiles = legacy / "订阅 profiles"
    profiles.mkdir(parents=True)
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    if opts.windows and os.name != "nt":
        port = int(
            subprocess.check_output(
                [
                    "/mnt/c/Program Files/PowerShell/7/pwsh.exe",
                    "-NoProfile",
                    "-Command",
                    "$l=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0); $l.Start(); $l.LocalEndpoint.Port; $l.Stop()",
                ],
                text=True,
            ).strip()
        )
    (legacy / "config.yaml").write_text(f"mixed-port: {port}\n", encoding="utf8")
    (legacy / "cfw-settings.yaml").write_text("profilePath: '订阅 profiles'\n", encoding="utf8")
    rows = [
        {
            "time": "123.yml",
            "name": "上海",
            "url": f"http://127.0.0.1:{httpd.server_port}/sub",
            "subInfo": {"expire": 1924922096},
            "selected": [{"name": "OLD", "now": "REJECT"}],
        },
        {"time": "456.yml", "name": "local", "url": ""},
    ]
    (profiles / "list.yml").write_text(json.dumps({"files": rows, "index": 0, "custom": "keep"}), encoding="utf8")
    for name, group in [("123.yml", "OLD"), ("456.yml", "LOCAL")]:
        (profiles / name).write_text(
            f'proxy-groups: [{{name: {group}, type: select, proxies: [DIRECT, REJECT]}}]\nrules: ["MATCH,{group}"]\n',
            encoding="utf8",
        )
    proc = subprocess.Popen(
        [str(native / ("cfw-bridge" + suffix)), "--home", guest(root / "new"), "--legacy", guest(legacy)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf8",
    )
    seq = 0

    def rpc(method, **args):
        global seq
        seq += 1
        proc.stdin.write(json.dumps({"id": seq, "method": method, "args": args}) + "\n")
        proc.stdin.flush()
        line = proc.stdout.readline()
        if not line:
            raise RuntimeError(proc.stderr.read())
        msg = json.loads(line)
        assert msg["id"] == seq
        if msg.get("error"):
            raise RuntimeError(msg["error"])
        return msg["result"]

    try:
        first = rpc("state")
        assert first["connected"], first
        assert first["catalog"]["index"] == 0
        assert "\\\\?\\" not in json.dumps(first, ensure_ascii=False)
        # First launch links the shared CFW catalog in place instead of copying.
        assert first["profilesLinked"] is True, first
        assert same_guest_path(first["profiles"], guest(profiles)), first
        assert first["profilesLinkPrompt"] is False
        assert first["legacyProfiles"] is None
        groups = rpc("preferences-schema")
        visible = [
            g
            for g in groups
            if g["en"] != "Native"
            and (
                not g.get("platform")
                or g.get("platform") == "desktop"
                or (opts.windows and g.get("platform") == "windows")
            )
        ]
        assert len(visible) == (16 if opts.windows else 15), len(visible)
        rpc("setting", key="fontFamily", value="MiSans")
        assert rpc("state")["settings"]["fontFamily"] == "MiSans"
        rpc("reset-preferences")
        assert rpc("state")["settings"]["fontFamily"] == "" and rpc("state")["catalog"] == first["catalog"]
        rpc("setting", key="showNotifications", value=False)
        runtime = root / "new" / "runtime.yaml"
        old_secret = re.search(r"^secret: (.+)$", runtime.read_text(encoding="utf8"), re.MULTILINE)[1]
        rpc("renew-secret")
        assert (
            rpc("state")["connected"]
            and old_secret != re.search(r"^secret: (.+)$", runtime.read_text(encoding="utf8"), re.MULTILINE)[1]
        )
        rpc(
            "setting",
            key="mixinJsText",
            value='module.exports.parse=({content},{yaml})=>{const x=yaml.parse(content);x["unified-delay"]=true;return yaml.stringify(x)}',
        )
        rpc("setting", key="mixinType", value="JavaScript")
        rpc("setting", key="mixinEnabled", value=True)
        assert "unified-delay: true" in runtime.read_text(encoding="utf8")
        rpc("setting", key="mixinEnabled", value=False)
        rpc("clear-fakeip")
        rpc(
            "setting",
            key="scriptsText",
            value="scripts:\n  profile:\n    code: 'module.exports.run=(p,{console})=>{console.log(p.name);return p.name}'\n",
        )
        assert rpc("run-action", key="profile", id="123.yml") == "上海"
        assert "上海" in rpc("actions-log")
        local = rpc("profile-info", id="456.yml")
        assert local["url"] == ""
        initial = rpc("profile-model", id="456.yml")
        changed = ["DOMAIN,example.test,DIRECT", *initial["rules"]]
        rpc("profile-model-save", id="456.yml", text=initial["revision"], value={"rules": changed})
        try:
            rpc("profile-model-save", id="456.yml", text=initial["revision"], value={"rules": []})
        except RuntimeError as e:
            assert "changed on disk" in str(e)
        else:
            raise AssertionError("stale profile editor accepted")
        after = rpc("profile-model", id="456.yml")
        assert after["rules"] == changed
        rpc("profile-model-save", id="456.yml", text=after["revision"], value={"rules": initial["rules"]})
        import base64

        remote = rpc("profile-info", id="123.yml")
        assert base64.b64decode(rpc("profile-qr", id="123.yml", key="scheme")).startswith(b"\x89PNG")
        assert rpc("profile-parsers", id="123.yml") == []
        rpc("profile-copy", id="123.yml", name="Local duplicate")
        duplicate = next(f for f in rpc("state")["catalog"]["files"] if f["name"] == "Local duplicate")
        assert duplicate["url"] == "" and rpc("read", id=duplicate["time"]) == rpc("read", id="123.yml")
        rpc("delete", id=duplicate["time"])
        rpc("select", id="123.yml")
        rpc("profile-settings", id="123.yml", value=dict(remote, interval=0))
        assert not rpc("profile-diff", id="123.yml")["exists"]
        assert rpc("profile-diff", id="123.yml", key="init")["exists"]
        rpc("profile-diff", id="123.yml", key="delete")
        assert not rpc("profile-diff", id="123.yml")["exists"]
        times = rpc("profile-times")
        assert set(times) == {"123.yml", "456.yml"} and all(t > 0 for t in times.values())
        assert rpc("proxies")["proxies"]["OLD"]["now"] == "REJECT"
        if opts.service:
            try:
                rpc("service-mode", value=True)
                assert rpc("service-status") and rpc("state")["connected"]
                rpc("restart")
                assert rpc("service-status")
            finally:
                rpc("service-mode", value=False)
            assert not rpc("service-status") and rpc("state")["connected"]
        rpc("select", id="456.yml")
        assert rpc("proxies")["proxies"]["LOCAL"]["now"] == "DIRECT"
        rpc("reorder", order=["456.yml", "123.yml"])
        assert rpc("state")["catalog"]["index"] == 0
        refreshed = rpc("refresh", id="123.yml")
        assert refreshed["subInfo"]["download"] == 4096
        rpc("select", id="123.yml")
        assert "UPDATED" in rpc("proxies")["proxies"]
        try:
            rpc("edit", id="123.yml", text="foo: [")
            raise AssertionError("bad edit accepted")
        except RuntimeError:
            pass
        assert "UPDATED" in rpc("proxies")["proxies"]
        rpc("rename", id="456.yml", name="本地测试")
        assert rpc("state")["catalog"]["files"][0]["name"] == "本地测试"
        rows = rpc("connections")
        assert "connections" in rows
        totals = rpc("traffic-totals")
        assert totals == {k: rows[k] for k in ("uploadTotal", "downloadTotal")}
        observed = rpc("configs")["mixed-port"]
        assert observed == port, (observed, port, rpc("logs"))
        rpc("delete", id="456.yml")
        assert rpc("state")["catalog"]["index"] == 0
        shared = root / "shared catalog"
        shutil.copytree(profiles, shared)
        rpc("link-folder", path=guest(shared))
        assert rpc("state")["catalog"]["files"][0]["name"] == "上海"
        rpc("rename", id="123.yml", name="共享订阅")
        assert "共享订阅" in (shared / "list.yml").read_text(encoding="utf8")
        rpc("import-folder", path=guest(legacy))
        rpc("rename", id="123.yml", name="独立订阅")
        assert "独立订阅" not in (shared / "list.yml").read_text(encoding="utf8")

        # The independent copy offers the one-time merge-and-link prompt.
        st = rpc("state")
        assert st["profilesLinked"] is False, st
        assert same_guest_path(st["legacyProfiles"], guest(profiles)), st
        assert st["profilesLinkPrompt"] is True, st
        rpc("dismiss-profiles-link")
        assert rpc("state")["profilesLinkPrompt"] is False
        local_yaml = root / "local-only.yaml"
        local_yaml.write_text(
            'proxy-groups: [{name: ONLY, type: select, proxies: [DIRECT, REJECT]}]\nrules: ["MATCH,ONLY"]\n',
            encoding="utf8",
        )
        rpc("import", path=guest(local_yaml))
        home_dir = root / "new"
        backups_before = len([p for p in home_dir.iterdir() if p.name.startswith("profiles-backup-")])
        linked = rpc("link-default-profiles")
        assert linked["merged"] == 1, linked
        shared_after = (profiles / "list.yml").read_text(encoding="utf8")
        assert "local-only.yaml" in shared_after
        assert "独立订阅" not in shared_after
        after = rpc("state")
        assert after["profilesLinked"] is True
        assert after["profilesLinkPrompt"] is False
        assert after["legacyProfiles"] is None
        backups = [p for p in home_dir.iterdir() if p.name.startswith("profiles-backup-")]
        assert len(backups) == backups_before + 1, backups
        rpc("quit")
        assert proc.wait(timeout=10) == 0
    finally:
        if proc.poll() is None:
            proc.stdin.close()
            proc.wait(timeout=12)
    print(
        first["version"],
        "migration, selection, restored group, refresh, reorder, rollback, rename, delete, merge-link, shutdown passed",
    )
httpd.shutdown()
