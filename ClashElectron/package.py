import hashlib
import json
import os
import shutil
import subprocess
import sys
from datetime import datetime
from pathlib import Path

src = Path(__file__).resolve().parent
root = src.parent
stage = root / os.environ.get("CFW_RUNTIME_STAGE", ".build/runtime-stage")
work = root / ".build/work"
tools = work / "tools"
app_src = src / "app"
app_dist = app_src / "dist"


def windows_path(path):
    if os.name == "nt":
        return str(Path(path).resolve())
    return subprocess.check_output(["wslpath", "-w", str(path)], text=True).strip()


def pwsh_exe():
    if os.name == "nt":
        found = shutil.which("pwsh")
        if found:
            return found
        candidate = r"C:\Program Files\PowerShell\7\pwsh.exe"
        if Path(candidate).is_file():
            return candidate
        raise SystemExit("PowerShell 7 (pwsh) is required")
    return "/mnt/c/Program Files/PowerShell/7/pwsh.exe"


def find_font(candidates):
    for c in candidates:
        p = Path(c)
        if p.is_file():
            return p
    return None


def main():
    version_code = datetime.now().strftime("%Y%m%d-%H%M%S")
    skip_sign = "--skip-sign" in sys.argv[1:]
    no_inno = "--no-inno" in sys.argv[1:]
    version_override = next((a.split("=", 1)[1] for a in sys.argv[1:] if a.startswith("--version=")), None)
    default_version = (root / "VERSION").read_text(encoding="utf-8").strip()
    arch = next((a.split("=", 1)[1] for a in sys.argv[1:] if a.startswith("--arch=")), "x64")
    editions = [a for a in sys.argv[1:] if not a.startswith("--")]

    for req in (app_dist / "main/index.cjs", app_dist / "preload/index.cjs", app_dist / "renderer/index.html"):
        if not req.is_file():
            raise SystemExit(f"Missing built ClashElectron/app output: {req}")

    misans_candidates = [
        root / "ClashNative/desktop/assets/MiSansVF.ttf",
        root / "ClashModern/app/assets/MiSansVF.ttf",
    ]
    if os.environ.get("CFW_MISANS"):
        misans_candidates.insert(0, Path(os.environ["CFW_MISANS"]))
    misans_src = find_font(misans_candidates)
    if not misans_src:
        raise SystemExit("MiSansVF.ttf not found (set CFW_MISANS or keep ClashNative/desktop/assets/MiSansVF.ttf)")
    expected_misans_sha = "0ddef90648998900175cfdca9a6f087a2544c182f130b0ad4f7e94a03a115e79"
    actual_misans_sha = hashlib.sha256(misans_src.read_bytes()).hexdigest()
    if actual_misans_sha != expected_misans_sha:
        raise SystemExit(
            f"MiSansVF.ttf SHA-256 mismatch ({misans_src}): {actual_misans_sha} != {expected_misans_sha} "
            "(subsetted or modified font is not permitted under MiSans-License.pdf)"
        )

    emoji_src = find_font(
        [
            root / "ClashElectron/assets/fonts/TwemojiMozilla.ttf",
            root / "ClashModern/app/assets/TwemojiMozilla.ttf",
            root / "ClashNative/desktop/assets/TwemojiMozilla.ttf",
            root / ".build/base-stage/resources/app/dist/electron/fonts/TwemojiMozilla.ttf",
        ]
    )

    pwsh = pwsh_exe()
    editor = windows_path(tools / "node_modules/rcedit/bin/rcedit-x64.exe")
    asar_bin = tools / "node_modules/@electron/asar/bin/asar.mjs"
    if not asar_bin.is_file():
        raise SystemExit(f"Missing @electron/asar binary: {asar_bin}")

    for edition in editions or ["Classic", "MIUIX"]:
        version = version_override or default_version
        pack_app = work / f"pack-{edition}"
        if pack_app.exists():
            shutil.rmtree(pack_app)
        (pack_app / "dist").mkdir(parents=True, exist_ok=True)
        shutil.copytree(app_dist / "main", pack_app / "dist/main")
        shutil.copytree(app_dist / "preload", pack_app / "dist/preload")
        shutil.copytree(app_dist / "renderer", pack_app / "dist/renderer")

        fonts_dir = pack_app / "dist/renderer/fonts"
        fonts_dir.mkdir(parents=True, exist_ok=True)
        shutil.copy2(misans_src, fonts_dir / "MiSansVF.ttf")
        if emoji_src:
            shutil.copy2(emoji_src, fonts_dir / "TwemojiMozilla.ttf")

        assets_dir = pack_app / "assets"
        assets_dir.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src / "app.ico", assets_dir / "app.ico")

        (pack_app / "edition.json").write_text(json.dumps(edition), encoding="utf-8")
        (pack_app / "package.json").write_text(
            json.dumps(
                {
                    "name": "cfw-mihomo-app",
                    "productName": f"ModernSparkle {edition}",
                    "version": version,
                    "main": "dist/main/index.cjs",
                },
                indent=2,
            )
            + "\n",
            encoding="utf-8",
        )

        archive = root / f".build/packages/app-{edition}.asar"
        archive.parent.mkdir(parents=True, exist_ok=True)
        if archive.exists():
            archive.unlink()
        subprocess.run(["node", str(asar_bin), "pack", str(pack_app), str(archive)], cwd=root, check=True)
        shutil.rmtree(pack_app, ignore_errors=True)
        print(f"Packed {archive} ({archive.stat().st_size:,} bytes)", flush=True)

        branded = root / f".build/packages/ModernSparkle-{edition}.exe"
        reuse_branded = False
        if not skip_sign and os.environ.get("CFW_REUSE_BRANDED", "") == "1" and branded.is_file():
            if os.name == "nt":
                check = subprocess.run(
                    [
                        pwsh,
                        "-NoProfile",
                        "-Command",
                        f"(Get-Item -LiteralPath '{windows_path(branded)}').VersionInfo.ProductVersion.Trim()",
                    ],
                    text=True,
                    capture_output=True,
                    check=False,
                )
                reuse_branded = check.returncode == 0 and check.stdout.strip() == version
            else:
                reuse_branded = True
        if reuse_branded:
            print(f"Reusing already-branded/signed {branded}", flush=True)
        else:
            if skip_sign:
                branded = root / f".build/packages/ModernSparkle-{edition}-unsigned.exe"
            subprocess.run(
                [
                    pwsh,
                    "-NoProfile",
                    "-File",
                    "ClashElectron/brand.ps1",
                    "-Edition",
                    edition,
                    "-Editor",
                    editor,
                    "-Version",
                    version,
                ]
                + (["-SkipSign"] if skip_sign else []),
                cwd=root,
                check=True,
            )

        if no_inno:
            print(f"Archive: {archive}", flush=True)
            continue

        filename = f"ModernSparkle-{edition}-{version}-windows-{arch}-setup.exe"
        output_dir = root / ".build/packages"
        if skip_sign:
            output_dir = output_dir / "unsigned" / version_code
        outfile = output_dir / filename
        subprocess.run(
            [
                pwsh,
                "-NoProfile",
                "-File",
                "ClashElectron/build-inno.ps1",
                "-Edition",
                edition,
                "-Arch",
                arch,
                "-Version",
                version,
                "-VersionCode",
                version_code,
                "-Runtime",
                windows_path(stage),
                "-Branded",
                windows_path(branded),
                "-Archive",
                windows_path(archive),
                "-Maintenance",
                windows_path(stage / "resources/maintenance/maintenance.ps1"),
                "-OutputPath",
                windows_path(outfile.parent),
            ]
            + (["-SkipSign"] if skip_sign else []),
            cwd=root,
            check=True,
        )
        if not skip_sign:
            dest_dir = root / "dist" / "ClashElectron"
            dest_dir.mkdir(parents=True, exist_ok=True)
            os.replace(outfile, dest_dir / filename)
            outfile = dest_dir / filename
            lines_256 = []
            lines_512 = []
            for exe in sorted(dest_dir.glob("*.exe"), key=lambda p: p.name.lower()):
                data = exe.read_bytes()
                lines_256.append(f"{hashlib.sha256(data).hexdigest()}  {exe.name}")
                lines_512.append(f"{hashlib.sha512(data).hexdigest()}  {exe.name}")
            (dest_dir / "SHA256SUMS.txt").write_text("\n".join(lines_256) + "\n", encoding="utf-8", newline="\n")
            (dest_dir / "SHA512SUMS.txt").write_text("\n".join(lines_512) + "\n", encoding="utf-8", newline="\n")
        print(f"Installer: {outfile}", flush=True)


if __name__ == "__main__":
    main()
