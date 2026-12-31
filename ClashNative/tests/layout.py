"""Measure the shared header on the running Linux desktop client in an isolated X11 session."""

import argparse
import json
import os
import re
import socket
import subprocess as sp
import time
from pathlib import Path

from dns_fixture import DNSFixture
from PIL import ImageGrab

parser = argparse.ArgumentParser()
parser.add_argument("bundle", type=Path)
parser.add_argument("components", type=Path)
parser.add_argument("output", type=Path)
parser.add_argument("--scale", type=int, default=1)
parser.add_argument("--language", default="en")
parser.add_argument("--general-actions", action="store_true", help="exercise the General controls at standard scale")
args = parser.parse_args()

dns = DNSFixture() if args.general_actions else None
out = args.output.resolve()
out.mkdir(parents=True, exist_ok=True)
home = out / "user"
home.mkdir(exist_ok=True)
with socket.socket() as port:
    port.bind(("127.0.0.1", 0))
    mixed = port.getsockname()[1]
(home / "settings.yaml").write_text(
    f"mixed-port: {mixed}\nlanguage: {args.language}\nmode: rule\nlog-level: info\nallow-lan: false\nipv6: true\ncoreSecret: screenshots-only\n",
    encoding="utf-8",
)
if dns:
    with (home / "settings.yaml").open("a", encoding="utf-8") as f:
        f.write("mixinEnabled: true\nmixin: " + json.dumps(json.dumps(dns.mixin())) + "\n")
legacy = out / "legacy"
(legacy / "profiles").mkdir(parents=True, exist_ok=True)
(legacy / "profiles/list.yml").write_text(
    json.dumps(
        {
            "index": 0,
            "files": [
                {"name": "Local profile", "time": "local.yml", "url": ""},
                {
                    "name": "Example subscription",
                    "time": "remote.yml",
                    "url": "https://example.invalid/profile.yaml",
                    "homeWeb": "https://example.invalid/",
                },
            ],
        }
    ),
    encoding="utf-8",
)
for name in ["local.yml", "remote.yml"]:
    (legacy / "profiles" / name).write_text(
        "proxies: [{name: Demo, type: http, server: 127.0.0.1, port: 65534}]\nproxy-groups: [{name: Select, type: select, proxies: [DIRECT, REJECT, Demo]}]\nrules: ['DOMAIN-SUFFIX,example.invalid,Select', 'MATCH,Select']\n",
        encoding="utf-8",
    )
native = args.components.resolve()
env = dict(
    os.environ,
    CFW_NATIVE_HOME=str(home),
    CFW_LEGACY_HOME=str(legacy),
    CFW_BRIDGE=str(native / "cfw-bridge"),
    CFW_CORE=str(native / "mihomo"),
    CFW_SYSTEM=str(native / "cfw-system"),
    GDK_SCALE=str(args.scale),
    GDK_BACKEND="x11",
    WAYLAND_DISPLAY="",
    LIBGL_ALWAYS_SOFTWARE="1",
)
if args.general_actions:
    opener = out / "xdg-open"
    opener.write_text('#!/bin/sh\nprintf "%s" "$1" > "$CFW_OPENED"\n', encoding="utf-8")
    opener.chmod(0o755)
    env.update(CFW_OPENED=str(out / "opened"), PATH=str(out) + os.pathsep + env["PATH"])


def xd(*parts):
    return sp.check_output(["xdotool", *map(str, parts)], text=True, stderr=sp.DEVNULL).strip()


def geometry(win):
    data = sp.check_output(["xwininfo", "-id", win], text=True)
    keys = ["Absolute upper-left X", "Absolute upper-left Y", "Width", "Height"]
    return [int(re.search(k + r":\s+(-?\d+)", data)[1]) for k in keys]


def capture(win):
    x, y, w, h = geometry(win)
    return ImageGrab.grab(bbox=(x, y, x + w, y + h), xdisplay=env["DISPLAY"]).convert("RGB")


def line_y(im, x1, x2):
    pix = im.load()
    return [
        y
        for y in range(98 * args.scale, 110 * args.scale)
        if sum(pix[x, y] == (220, 220, 220) for x in range(x1, x2)) >= (x2 - x1) * 0.97
    ]


with (out / "ui.log").open("w", encoding="utf-8") as stream:
    app = sp.Popen([str(args.bundle.resolve() / "ModernSparkle-Native")], env=env, stdout=stream, stderr=stream)
    try:
        win = ""
        for _ in range(100):
            try:
                win = xd("search", "--onlyvisible", "--name", "Clash for Windows").splitlines()[-1]
                if geometry(win)[2] >= 650:
                    break
            except (sp.CalledProcessError, IndexError):
                pass
            time.sleep(0.15)
        if not win:
            raise RuntimeError("Flutter window missing")
        xd("windowactivate", "--sync", win)
        for _ in range(75):
            im = capture(win)
            if im.getcolors(im.width * im.height) and any(
                c == (65, 184, 131) for _, c in im.getcolors(im.width * im.height)
            ):
                break
            time.sleep(0.18)
        else:
            capture(win).save(out / "startup-diagnostic.png")
            raise RuntimeError("Core did not connect: " + (out / "ui.log").read_text(encoding="utf-8"))
        if args.general_actions:
            import ctypes
            from urllib.parse import parse_qs, urlsplit

            assert args.scale == 1
            xd("windowsize", "--sync", win, 850, 610)

            def click(x, y):
                xd("mousemove", "--window", win, x, y, "click", 1)
                time.sleep(0.2)

            def wait_until(check):
                for _ in range(65):
                    if check():
                        return
                    time.sleep(0.1)
                raise AssertionError("General action did not complete")

            def stored(key):
                m = re.search(
                    r"^" + key + r": (.*)$", (home / "settings.yaml").read_text(encoding="utf-8"), re.MULTILINE
                )
                return m[1].strip() if m else ""

            click(710, 292)
            wait_until(lambda: (out / "opened").exists())
            opened = urlsplit((out / "opened").read_text(encoding="utf-8"))
            params = parse_qs(opened.fragment.split("?", 1)[1])
            runtime = (home / "runtime.yaml").read_text(encoding="utf-8")
            assert opened.netloc == "clash.razord.top" and opened.scheme == "https" and not opened.query
            assert "127.0.0.1:" + params["port"][0] in runtime
            assert params["secret"][0] == stored("coreSecret")
            click(717, 148)
            wait_until(lambda: stored("randomMixedPort") == "true")
            click(717, 148)
            wait_until(lambda: stored("randomMixedPort") == "false")
            click(763, 148)
            with socket.socket() as reserve:
                reserve.bind(("127.0.0.1", 0))
                target = reserve.getsockname()[1]
            xd("key", "ctrl+a")
            xd("type", target)
            xd("key", "Return")
            wait_until(lambda: stored("mixed-port") == str(target))
            time.sleep(0.8)
            click(683, 148)
            capture(win).save(out / "terminal-edit.png")
            xd("key", "ctrl+a")
            xd("type", "local port %mixedPort%")
            xd("key", "Return")
            wait_until(lambda: "local port" in stored("proxyCommand"))
            os.environ["GDK_BACKEND"] = "x11"
            gtk = ctypes.CDLL("libgtk-3.so.0")
            assert gtk.gtk_init_check(None, None)
            gtk.gdk_atom_intern_static_string.restype = ctypes.c_void_p
            atom = gtk.gdk_atom_intern_static_string(b"CLIPBOARD")
            gtk.gtk_clipboard_get.argtypes = [ctypes.c_void_p]
            gtk.gtk_clipboard_get.restype = ctypes.c_void_p
            gtk.gtk_clipboard_wait_for_text.argtypes = [ctypes.c_void_p]
            gtk.gtk_clipboard_wait_for_text.restype = ctypes.c_char_p
            last = None
            for _ in range(65):
                last = gtk.gtk_clipboard_wait_for_text(gtk.gtk_clipboard_get(atom))
                if last == f"local port {target}".encode():
                    break
                time.sleep(0.1)
            else:
                detail = (
                    last
                    if last and re.fullmatch(rb"local port [0-9]+", last)
                    else ("empty" if not last else "unexpected format")
                )
                raise AssertionError(f"Expected current port {target} on isolated clipboard; found {detail}")
            click(343, 184)
            capture(win).save(out / "interfaces.png")
            xd("key", "Escape")
            click(370, 435)
            capture(win).save(out / "tun-options.png")
            xd("key", "Escape")
            click(348, 291)
            capture(win).save(out / "final-config.png")
            xd("key", "Escape")
            time.sleep(0.7)
            click(382, 291)
            time.sleep(0.3)
            xd("type", "cfw-reference.example")
            xd("key", "Return")
            time.sleep(0.55)
            capture(win).save(out / "dns-query.png")
            xd("key", "Escape")
            time.sleep(0.15)
            click(416, 291)
            time.sleep(0.22)
            xd("key", "ctrl+a")
            xd("type", "def main(ctx, metadata):")
            xd("key", "Return")
            xd("type", '  return "LOCAL-" + ctx.geoip("127.0.0.1")')
            xd("key", "ctrl+s")
            wait_until(lambda: "LOCAL-" in (home / "settings.yaml").read_text(encoding="utf-8"))
            time.sleep(0.3)
            capture(win).save(out / "script-test.png")
            xd("key", "Escape")
            time.sleep(0.2)
            print("Dashboard click, runtime credentials, random port, port edit and system clipboard passed.")
        for width, height in [(850, 610), (680, 480)]:
            sc = args.scale
            xd("windowsize", "--sync", win, width * sc, height * sc)
            time.sleep(0.4)
            _, _, w, h = geometry(win)
            for i, name in enumerate(["general", "proxies", "profiles", "logs", "connections", "settings", "core"]):
                y = int(105 * sc + min(399 * sc, h - 171 * sc) * (i + 0.5) / 7)
                xd("mousemove", "--window", win, 85 * sc, y, "click", 1)
                xd("mousemove", "--window", win, w - 12, h - 12)
                time.sleep(0.2)
                im = capture(win)
                im.save(out / f"{name}-{width}.png")
                lhs = line_y(im, 2 * sc, 168 * sc)
                rhs = line_y(im, 172 * sc, w - 3 * sc)
                if not lhs or (rhs != ([] if name == "general" else lhs)):
                    raise AssertionError(f"{name} {w}x{h}: rail {lhs}, content {rhs}")
                print(f"{name:12} {w}x{h}  y={lhs}", flush=True)
                if name == "profiles" and width == 850:

                    def ref_click(x, y, button=1, sc=sc):
                        xd("mousemove", "--window", win, int(x * sc), int(y * sc), "click", button)
                        time.sleep(0.32)

                    ref_click(571, 139, 3)
                    menu = capture(win)
                    assert menu.getpixel((int(575 * sc), int(160 * sc))) == (78, 78, 78), (
                        "subscription menu did not open"
                    )
                    menu.save(out / "subscription-menu.png")
                    ref_click(627, 354)
                    capture(win).save(out / "profile-proxies.png")
                    ref_click(750, 57)
                    ref_click(571, 139, 3)
                    ref_click(627, 386)
                    capture(win).save(out / "profile-rules.png")
                    ref_click(750, 57)
                    ref_click(255, 139, 3)
                    capture(win).save(out / "local-menu.png")
                    xd("key", "Escape")
                    time.sleep(0.16)
                if name == "settings" and width == 850:

                    def click_setting(x, y, sc=sc):
                        xd("mousemove", "--window", win, x * sc, y * sc, "click", 1)
                        time.sleep(0.35)

                    def setting_contains(text):
                        for _ in range(40):
                            if text in (home / "settings.yaml").read_text(encoding="utf-8"):
                                return True
                            time.sleep(0.075)
                        return False

                    click_setting(786, 330)
                    assert setting_contains("showNotifications: false"), "Notifications switch failed"
                    click_setting(786, 330)
                    assert setting_contains("showNotifications: true"), "Notifications switch restore failed"
                    click_setting(742, 503)
                    xd("key", "ctrl+a")
                    xd("type", "hh-mm-ss")
                    xd("key", "Return")
                    assert setting_contains("hh-mm-ss"), "Run Time Format edit failed"
                    click_setting(742, 503)
                    xd("key", "ctrl+a")
                    xd("type", "hh : mm : ss")
                    xd("key", "Return")
                    assert setting_contains("hh : mm : ss"), "Run Time Format restore failed"
            # General, Logs and Settings must also show visibly different content.
            from PIL import Image, ImageChops

            old = Image.open(out / f"general-{width}.png")
            for name in ["logs", "settings"]:
                image = Image.open(out / f"{name}-{width}.png")
                box = (170 * sc, 110 * sc, w, h)
                if ImageChops.difference(old.crop(box), image.crop(box)).getbbox() is None:
                    raise AssertionError(name)
        xd("key", "Alt+F4")
        time.sleep(1.0)  # 0.20.21 closes to tray; the process is terminated in finally
    finally:
        if app.poll() is None:
            app.terminate()
            app.wait(timeout=10)
        if dns:
            dns.shutdown()
            dns.server_close()
