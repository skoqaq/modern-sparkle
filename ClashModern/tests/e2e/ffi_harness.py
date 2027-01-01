"""Black-box ctypes FFI harness for clashmodern_core (C ABI)."""

from __future__ import annotations

import ctypes
import hashlib
import json
import os
import pathlib
import socket
import subprocess
import sys
from collections.abc import Callable
from typing import Any

EXPECTED_LIVE_PROFILE_SHA256 = "8B708E54E9FFCCA60CBEF65E5D5211B53DA67A1D258022A6AEC28FDF6404542D"
PROTECTED_GIT_PATHS = (
    "ClashElectron",
    "ClashNative",
    "ClashModern",
    "subconverter",
    "sub-web",
    "AGENTS.md",
    "docs/handover.md",
)
REPO_ROOT = pathlib.Path(__file__).resolve().parents[3]
TESTS_ROOT = pathlib.Path(__file__).resolve().parents[1]
SAFETY_CHECK_PS1 = TESTS_ROOT / "safety_check.ps1"


class FfiRpcError(RuntimeError):
    """Raised when cm_engine_call returns an RPC error."""


_EVENT_CALLBACK_TYPE = ctypes.CFUNCTYPE(None, ctypes.c_char_p, ctypes.c_void_p)


def find_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def sha256_file(path: pathlib.Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest().upper()


def run_safety_check(
    baseline_path: pathlib.Path | None = None,
    *,
    save_baseline: bool = False,
    verify_baseline: bool = False,
    allow_missing_live_cfw: bool | None = None,
    skip_git_tree: bool | None = None,
) -> dict[str, Any]:
    """Run safety_check.ps1 on Windows (or verify protected paths/checksum on Linux)."""
    if os.name == "nt":
        pwsh = r"C:\Program Files\PowerShell\7\pwsh.exe"
        if not pathlib.Path(pwsh).exists():
            pwsh = "pwsh"
        cmd = [
            pwsh,
            "-NoProfile",
            "-File",
            str(SAFETY_CHECK_PS1),
            "-RepoRoot",
            str(REPO_ROOT),
        ]
        if baseline_path is not None:
            cmd.extend(["-BaselinePath", str(baseline_path)])
        if save_baseline:
            cmd.append("-SaveBaseline")
        if verify_baseline:
            cmd.append("-VerifyBaseline")
        isolated = os.environ.get("CFW_QA_ISOLATED", "").strip() in {"1", "true", "TRUE"}
        if allow_missing_live_cfw is None:
            allow_missing_live_cfw = isolated
        if skip_git_tree is None:
            skip_git_tree = isolated
        if allow_missing_live_cfw:
            cmd.append("-AllowMissingLiveCfw")
        if skip_git_tree:
            cmd.append("-SkipGitTree")
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            encoding="utf-8",
            check=False,
        )
        try:
            payload = json.loads(proc.stdout) if proc.stdout.strip() else {}
        except json.JSONDecodeError:
            payload = {"raw_stdout": proc.stdout}
        if proc.returncode != 0:
            raise AssertionError(
                f"safety_check.ps1 failed (rc={proc.returncode}): "
                f"{json.dumps(payload, ensure_ascii=False)} stderr={proc.stderr.strip()}"
            )
        return payload

    isolated = os.environ.get("CFW_QA_ISOLATED", "").strip() in {"1", "true", "TRUE"}
    if allow_missing_live_cfw is None:
        allow_missing_live_cfw = isolated
    if skip_git_tree is None:
        skip_git_tree = isolated

    # Non-Windows (WSL/Linux): verify git cleanliness if .git exists, else verify protected manifest & profile hash.
    git_dir = REPO_ROOT / ".git"
    if skip_git_tree:
        pass
    elif git_dir.exists():
        dirty = subprocess.check_output(
            [
                "git",
                "-C",
                str(REPO_ROOT),
                "-c",
                "core.quotepath=false",
                "status",
                "--porcelain",
                "--",
                *PROTECTED_GIT_PATHS,
            ],
            text=True,
            encoding="utf-8",
        ).strip()
        if dirty:
            raise AssertionError(f"Protected reference paths modified/untracked: {dirty}")
    else:
        rows = []
        for rel in (
            "ClashElectron",
            "ClashNative/bridge",
            "ClashNative/system",
            "ClashNative/desktop/lib",
            "AGENTS.md",
            "docs/handover.md",
        ):
            p = REPO_ROOT / rel
            if not p.exists():
                continue
            files = sorted(x for x in p.rglob("*") if x.is_file()) if p.is_dir() else [p]
            for f in files:
                st = f.stat()
                rows.append(f"{f.relative_to(REPO_ROOT).as_posix()}|{st.st_size}|{st.st_mtime_ns}")
        digest = hashlib.sha256("\n".join(rows).encode("utf-8")).hexdigest()
        if baseline_path is not None:
            if save_baseline:
                baseline_path.parent.mkdir(parents=True, exist_ok=True)
                baseline_path.write_text(json.dumps({"treeDigest": digest}), encoding="utf-8")
            elif verify_baseline and baseline_path.exists():
                prev = json.loads(baseline_path.read_text(encoding="utf-8")).get("treeDigest")
                if prev and prev != digest:
                    raise AssertionError(f"Protected reference tree changed: {prev} -> {digest}")
    win_profile = pathlib.Path("/mnt/c/Users/Kare/.config/clash/profiles/1796993576388.yml")
    if win_profile.exists():
        actual = sha256_file(win_profile)
        if actual != EXPECTED_LIVE_PROFILE_SHA256:
            raise AssertionError(f"Live CFW profile hash changed: {actual} != {EXPECTED_LIVE_PROFILE_SHA256}")
    return {"ok": True, "platform": sys.platform}


def default_core_lib_name() -> str:
    if os.name == "nt":
        return "clashmodern_core.dll"
    if sys.platform == "darwin":
        return "libclashmodern_core.dylib"
    return "libclashmodern_core.so"


def resolve_core_lib(path_hint: pathlib.Path | None = None) -> pathlib.Path:
    if path_hint is not None:
        p = pathlib.Path(path_hint)
        if p.is_dir():
            candidate = p / default_core_lib_name()
            if candidate.exists():
                return candidate.resolve()
        if p.exists():
            return p.resolve()
        raise FileNotFoundError(f"Core shared library not found at {p}")

    lib_name = default_core_lib_name()
    cm_root = REPO_ROOT / "ClashModern"
    candidates = [
        cm_root / "target" / "release" / lib_name,
        cm_root / "target" / "debug" / lib_name,
        cm_root / "app" / "build" / "windows" / "x64" / "runner" / "Release" / lib_name,
        cm_root / "app" / "build" / "linux" / "x64" / "release" / "bundle" / "lib" / lib_name,
        cm_root / "dist" / lib_name,
    ]
    for c in candidates:
        if c.exists():
            return c.resolve()
    raise FileNotFoundError(f"Could not locate {lib_name}; searched: {', '.join(str(x) for x in candidates)}")


class CmEngine:
    """Thread-safe context-managed ctypes client for clashmodern_core C ABI."""

    def __init__(
        self,
        lib_path: pathlib.Path,
        home_dir: pathlib.Path,
        legacy_dir: pathlib.Path,
        core_bin: pathlib.Path,
        platform_mode: str = "desktop",
    ) -> None:
        self.lib_path = pathlib.Path(lib_path).resolve()
        self.home_dir = pathlib.Path(home_dir).resolve()
        self.legacy_dir = pathlib.Path(legacy_dir).resolve()
        self.core_bin = pathlib.Path(core_bin).resolve()
        self.platform_mode = platform_mode
        self._handle: int | None = None
        self._events: list[dict[str, Any]] = []
        self._user_event_cb: Callable[[dict[str, Any]], None] | None = None
        self._c_callback_ref = None

        if os.name == "nt" and hasattr(os, "add_dll_directory"):
            os.add_dll_directory(str(self.lib_path.parent))

        self._lib = ctypes.CDLL(str(self.lib_path))
        self._configure_signatures()

    def _configure_signatures(self) -> None:
        self._lib.cm_engine_open.argtypes = [
            ctypes.c_char_p,
            ctypes.c_char_p,
            ctypes.c_char_p,
            ctypes.c_char_p,
            ctypes.POINTER(ctypes.c_void_p),
        ]
        self._lib.cm_engine_open.restype = ctypes.c_void_p

        self._lib.cm_engine_close.argtypes = [ctypes.c_void_p]
        self._lib.cm_engine_close.restype = None

        self._lib.cm_engine_set_event_callback.argtypes = [
            ctypes.c_void_p,
            _EVENT_CALLBACK_TYPE,
            ctypes.c_void_p,
        ]
        self._lib.cm_engine_set_event_callback.restype = None

        self._lib.cm_engine_call.argtypes = [
            ctypes.c_void_p,
            ctypes.c_char_p,
            ctypes.c_char_p,
        ]
        self._lib.cm_engine_call.restype = ctypes.c_void_p

        self._lib.cm_string_free.argtypes = [ctypes.c_void_p]
        self._lib.cm_string_free.restype = None

        self._lib.cm_engine_trim_memory.argtypes = [ctypes.c_void_p]
        self._lib.cm_engine_trim_memory.restype = None

    def _consume_c_string(self, ptr: int | None) -> str:
        if not ptr:
            return ""
        try:
            raw = ctypes.cast(ptr, ctypes.c_char_p).value
            return raw.decode("utf-8", errors="replace") if raw else ""
        finally:
            self._lib.cm_string_free(ptr)

    def open(self) -> CmEngine:
        if self._handle:
            return self
        err_ptr = ctypes.c_void_p(0)
        handle = self._lib.cm_engine_open(
            str(self.home_dir).encode("utf-8"),
            str(self.legacy_dir).encode("utf-8"),
            str(self.core_bin).encode("utf-8"),
            self.platform_mode.encode("utf-8"),
            ctypes.byref(err_ptr),
        )
        err_msg = self._consume_c_string(err_ptr.value)
        if not handle:
            raise RuntimeError(f"cm_engine_open failed: {err_msg or 'unknown error'}")
        self._handle = handle
        self._install_event_callback()
        return self

    def _install_event_callback(self) -> None:
        if not self._handle:
            return

        def _on_event(raw_json: bytes, _user_data: int | None) -> None:
            if not raw_json:
                return
            try:
                evt = json.loads(raw_json.decode("utf-8", errors="replace"))
            except Exception:
                evt = {"raw": raw_json.decode("utf-8", errors="replace")}
            self._events.append(evt)
            if self._user_event_cb is not None:
                self._user_event_cb(evt)

        self._c_callback_ref = _EVENT_CALLBACK_TYPE(_on_event)
        self._lib.cm_engine_set_event_callback(self._handle, self._c_callback_ref, ctypes.c_void_p(0))

    def set_event_handler(self, callback: Callable[[dict[str, Any]], None] | None) -> None:
        self._user_event_cb = callback

    def drain_events(self) -> list[dict[str, Any]]:
        events = list(self._events)
        self._events.clear()
        return events

    def call(self, method: str, **args: Any) -> Any:
        if not self._handle:
            raise RuntimeError("CmEngine is not open")
        payload = json.dumps(args, ensure_ascii=False).encode("utf-8")
        ptr = self._lib.cm_engine_call(self._handle, method.encode("utf-8"), payload)
        raw = self._consume_c_string(ptr)
        if not raw:
            raise FfiRpcError(f"cm_engine_call({method}) returned NULL/empty string")
        msg = json.loads(raw)
        if isinstance(msg, dict):
            if msg.get("error"):
                raise FfiRpcError(str(msg["error"]))
            if "ok" in msg and msg.get("ok") is False:
                raise FfiRpcError(str(msg.get("message") or msg))
            if "result" in msg:
                return msg["result"]
        return msg

    def trim_memory(self) -> None:
        if self._handle:
            self._lib.cm_engine_trim_memory(self._handle)

    def close(self) -> None:
        if self._handle:
            try:
                try:
                    self.call("quit")
                except Exception:
                    pass
                self._lib.cm_engine_close(self._handle)
            finally:
                self._handle = None
                self._c_callback_ref = None

    def __enter__(self) -> CmEngine:
        return self.open()

    def __exit__(self, *_exc: object) -> None:
        self.close()
