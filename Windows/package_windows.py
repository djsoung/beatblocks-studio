#!/usr/bin/env python3
"""Stage self-contained BeatBlocks installers and optional portable Windows ZIPs."""

import argparse
import json
import os
import re
import shutil
import struct
import subprocess
import zipfile
from pathlib import Path, PureWindowsPath

from stage_stem_runtime import MODELS, ORT_DLLS, PRIVATE_QA_MARKER, sha256, vc_files

ARCHITECTURES = {"x64": 0x8664, "ARM64": 0xAA64}
EDITIONS = {"PRO": "0.1.2", "Lite": "0.1.4"}
WINDOWS = Path(__file__).resolve().parent


def require_file(file):
    if file.is_symlink() or not file.is_file() or file.stat().st_size == 0:
        raise ValueError(f"Expected a regular, nonempty file: {file}")


def verify_pe(file, architecture, dll=False):
    require_file(file)
    with file.open("rb") as stream:
        dos = stream.read(64)
        if len(dos) != 64 or dos[:2] != b"MZ":
            raise ValueError(f"Expected a Windows PE binary: {file}")
        stream.seek(struct.unpack_from("<I", dos, 60)[0])
        coff = stream.read(24)
    if (len(coff) != 24 or coff[:4] != b"PE\0\0" or
            struct.unpack_from("<H", coff, 4)[0] != ARCHITECTURES[architecture] or
            bool(struct.unpack_from("<H", coff, 22)[0] & 0x2000) != dll):
        raise ValueError(f"Wrong PE architecture or module type for {architecture}: {file}")


def runtime_check(stem, vst, vsts, architecture, private_qa):
    for part, checksum in MODELS.items():
        model = stem / "models" / f"umxhq_{part}.onnx"
        require_file(model)
        if sha256(model) != checksum:
            raise ValueError(f"Stem model SHA-256 mismatch: {model}")
    ort = stem / "onnxruntime.dll"
    verify_pe(ort, architecture, dll=True)
    if sha256(ort) != ORT_DLLS[architecture.lower()]:
        raise ValueError(f"ONNX Runtime SHA-256 mismatch: {ort}")
    for name in ("ONNX-Runtime-LICENSE.txt", "ONNX-Runtime-ThirdPartyNotices.txt",
                 "models/Open-Unmix-MIT-LICENSE.txt", "models/Open-Unmix-ONNX-MIT-LICENSE.txt"):
        require_file(stem / name)
    if private_qa:
        require_file(stem / PRIVATE_QA_MARKER)
        for filename in vc_files(architecture.lower()):
            verify_pe(stem / filename, architecture, dll=True)
    else:
        for member in files_under(stem):
            name = member.name.casefold()
            if name == PRIVATE_QA_MARKER.casefold() or name.startswith(("msvcp", "vcruntime", "vc_redist", "concrt")):
                raise ValueError(f"Visual C++ redistributable component cannot be included: {member}")
    verify_pe(vsts[architecture], architecture)
    if architecture == "ARM64":
        verify_pe(vsts["x64"], "x64")
    module = "x86_64-win" if architecture == "x64" else "arm64-win"
    verify_pe(vst / "PlugIns/mda-vst3.vst3/Contents" / module / "mda-vst3.vst3", architecture, dll=True)
    for name in ("MDA-LICENSE.txt", "Steinberg-VST3-SDK-LICENSE.txt", "LLVM-LICENSE.txt"):
        require_file(vst / "Third Party/VST3" / name)


def files_under(root):
    files = []
    seen = set()
    for member in root.rglob("*"):
        if member.is_symlink():
            raise ValueError(f"Symlinks are not allowed in the Windows installer: {member}")
        if member.is_file():
            require_file(member)
            relative = member.relative_to(root)
            if any(any(c in part for c in '<>:"|?*$\\\r\n\t') or part.rstrip(". ") != part
                    for part in relative.parts):
                raise ValueError(f"Unsupported Windows file name: {relative}")
            key = relative.as_posix().casefold()
            if key in seen:
                raise ValueError(f"Duplicate Windows path: {relative}")
            seen.add(key)
            files.append(relative)
    return sorted(files)


def copy_tree(source, destination):
    for relative in files_under(source):
        target = destination / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source / relative, target)


def windows_path(path):
    return str(PureWindowsPath(path))


def includes(job, files, version, edition, architecture, setup, private_qa=False):
    qualifier = " QA" if private_qa else ""
    product = f"BeatBlocks Studio {edition} ({architecture}{qualifier})"
    definitions = {
        "PRODUCT": product,
        "VERSION": version,
        "ARCH": architecture,
        "VC_DOWNLOAD": f"https://aka.ms/vc14/vc_redist.{architecture.lower()}.exe",
        "APP_EXE": f"BeatBlocks {edition}.exe",
        "ARTIFACT": windows_path(Path("../out") / setup),
        "UNINSTALL_KEY": f"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\BeatBlocksStudio{edition}{architecture}{qualifier.strip()}",
    }
    config = "".join(f'!define {key} "{value}"\n' for key, value in definitions.items())
    if edition == "Lite":
        config += "!define LITE_EDITION\n"
        write_legacy_lite_cleanup(job)
    elif not private_qa:
        config += "!define REQUIRE_VC_RUNTIME\n"
    (job / "package.nsh").write_text(config, encoding="utf-8-sig")
    install = []
    uninstall = []
    folders = set()
    active = None
    for member in files:
        if member.parent != active:
            active = member.parent
            target = "" if active == Path(".") else "\\" + windows_path(active)
            install.append(f'SetOutPath "$INSTDIR{target}"')
        install.append(f'File "{windows_path(Path("payload") / member)}"')
        uninstall.append(f'Delete "$INSTDIR\\{windows_path(member)}"')
        folders.update(p for p in member.parents if p != Path("."))
    for folder in sorted(folders, key=lambda path: (-len(path.parts), path.as_posix())):
        uninstall.append(f'RMDir "$INSTDIR\\{windows_path(folder)}"')
    (job / "install-files.nsh").write_text("\n".join(install) + "\n", encoding="utf-8-sig")
    (job / "uninstall-files.nsh").write_text("\n".join(uninstall) + "\n", encoding="utf-8-sig")


def write_legacy_lite_cleanup(job):
    # Remove only paths shipped in 0.1.2, leaving the user's own plug-ins and files.
    models = ("Open-Unmix-MIT-LICENSE.txt", "Open-Unmix-ONNX-MIT-LICENSE.txt",
              *(f"umxhq_{part}.onnx" for part in MODELS))
    stem = ("NOTICE.txt", "ONNX-Runtime-LICENSE.txt", "ONNX-Runtime-Privacy.md",
            "ONNX-Runtime-ThirdPartyNotices.txt", "onnxruntime.dll", "onnxruntime_providers_shared.dll")
    vst = ("COPYING.MinGW-w64-runtime.txt", "LLVM-LICENSE.txt", "MDA-LICENSE.txt", "NOTICE.txt",
           "Steinberg-VST3-Interfaces-LICENSE.txt", "Steinberg-VST3-SDK-LICENSE.txt")
    plug_in = Path("PlugIns/mda-vst3.vst3/Contents")
    legacy = [Path("BeatBlocksVST3Host.exe"), Path("BeatBlocksVST3Host-x64.exe"),
              *(Path("StemEngine") / name for name in stem),
              *(Path("StemEngine/models") / name for name in models),
              *(Path("Third Party/VST3") / name for name in vst),
              *(plug_in / arch / "mda-vst3.vst3" for arch in ("x86_64-win", "arm64-win"))]
    cleanup = [f'Delete "$INSTDIR\\{windows_path(file)}"' for file in legacy]
    folders = {folder for file in legacy for folder in file.parents if folder != Path(".")}
    for folder in sorted(folders, key=lambda path: (-len(path.parts), path.as_posix())):
        cleanup.append(f'RMDir "$INSTDIR\\{windows_path(folder)}"')
    (job / "remove-legacy-lite.nsh").write_text("\n".join(cleanup) + "\n", encoding="utf-8-sig")


def prepare(args, edition, architecture, output):
    build = args.x64_build if architecture == "x64" else args.arm64_build
    pro = edition == "PRO"
    version = args.version or EDITIONS[edition]
    channel = "internal-qa" if args.private_vc_test else ("preview" if pro else "release")
    channel_suffix = "" if channel == "release" else f"-{channel}"
    name = f"BeatBlocks-Studio-{edition}-Windows-{version}{channel_suffix}-{architecture}"
    app = build / f"BeatBlocks {edition}.exe"
    verify_pe(app, architecture)
    if pro:
        stem = args.stem_x64_root if architecture == "x64" else args.stem_arm64_root
        vst = args.vst_payload / architecture
        vsts = {"x64": args.x64_vst_host or args.x64_build / "BeatBlocksVST3Host.exe",
                "ARM64": args.arm64_vst_host or args.arm64_build / "BeatBlocksVST3Host.exe"}
        runtime_check(stem, vst, vsts, architecture, args.private_vc_test)

    job = args.work / f"{edition}-{architecture}"
    payload = job / "payload"
    payload.mkdir(parents=True)
    shutil.copy2(app, payload / app.name)
    if pro:
        shutil.copy2(vsts[architecture], payload / "BeatBlocksVST3Host.exe")
        if architecture == "ARM64":
            shutil.copy2(vsts["x64"], payload / "BeatBlocksVST3Host-x64.exe")
        copy_tree(stem, payload / "StemEngine")
        copy_tree(vst / "PlugIns", payload / "PlugIns")
        copy_tree(vst / "Third Party", payload / "Third Party")
    (payload / "Third Party").mkdir(exist_ok=True)
    shutil.copy2(args.json_license, payload / "Third Party/nlohmann-JSON-LICENSE.txt")
    if args.nsis_license:
        shutil.copy2(args.nsis_license, payload / "Third Party/NSIS-LICENSE.txt")
    requirements = f"Windows 11 {architecture}。"
    install_type = " 內部測試版，請勿散佈" if args.private_vc_test else (" 預覽版" if pro else "")
    pro_help = (
        "安裝包內含離線 Stem 的引擎與模型，以及 VST3 處理程式和 MDA 效果。\n"
        "若系統尚未安裝 Microsoft Visual C++ 14.44 或更新的執行階段，請先安裝 Microsoft 官方版本。\n"
        f"https://aka.ms/vc14/vc_redist.{architecture.lower()}.exe\n"
        "若要使用第三方 VST3，請另行安裝符合 Windows 及電腦架構的外掛。\n"
    ) if pro else ""
    (payload / "開啟說明.txt").write_text(
        f"BeatBlocks Studio {edition}{install_type} {version}\n\n"
        f"{requirements}\n"
        f"安裝後可從「開始」選單開啟。使用免安裝包時請先完整解壓縮，再執行 {app.name}。\n"
        f"{pro_help}\n製作人 DJ Soung\n", encoding="utf-8-sig"
    )
    manifest = {file.as_posix(): sha256(payload / file) for file in files_under(payload)}
    (payload / "package-manifest.json").write_text(json.dumps({
        "version": version, "edition": edition, "architecture": architecture, "channel": channel, "files": manifest
    }, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    files = files_under(payload)
    includes(job, files, version, edition, architecture, name + "-Setup.exe", args.private_vc_test)
    (job / "installer.nsi").write_text(
        (WINDOWS / "BeatBlocksInstaller.nsi").read_text(encoding="utf-8"), encoding="utf-8-sig"
    )
    shutil.copy2(WINDOWS / "BeatBlocks.ico", job / "BeatBlocks.ico")

    if args.portable:
        temporary = output / (name + ".zip.part")
        with zipfile.ZipFile(temporary, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=1) as archive:
            for file in files:
                archive.write(payload / file, arcname=f"{name}/{file.as_posix()}")
        with zipfile.ZipFile(temporary) as archive:
            corrupt = archive.testzip()
            if corrupt:
                raise ValueError(f"Corrupt portable ZIP entry: {corrupt}")
        temporary.rename(output / (name + ".zip"))

    if args.makensis:
        flag = "/V2" if os.name == "nt" else "-V2"
        subprocess.run([str(args.makensis), flag, "installer.nsi"], cwd=job, check=True)
        require_file(output / (name + "-Setup.exe"))
    print(job, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--edition", choices=("all", *EDITIONS), default="all")
    parser.add_argument("--version", help="Override the default Windows edition version.")
    parser.add_argument("--work", required=True, type=Path, help="New output workspace for installer build files.")
    parser.add_argument("--x64-build", required=True, type=Path)
    parser.add_argument("--arm64-build", required=True, type=Path)
    parser.add_argument("--x64-vst-host", type=Path, help="Defaults to BeatBlocksVST3Host.exe in the x64 build.")
    parser.add_argument("--arm64-vst-host", type=Path, help="Defaults to BeatBlocksVST3Host.exe in the ARM64 build.")
    parser.add_argument("--vst-payload", type=Path, help="PRO x64 and ARM64 MDA payloads.")
    parser.add_argument("--stem-x64-root", type=Path, help="Native x64 PRO StemEngine payload folder.")
    parser.add_argument("--stem-arm64-root", type=Path, help="Native ARM64 PRO StemEngine payload folder.")
    parser.add_argument("--json-license", required=True, type=Path)
    parser.add_argument("--nsis-license", type=Path)
    parser.add_argument("--makensis", type=Path, help="Omit to stage installer.nsi for a separate machine.")
    parser.add_argument("--portable", action="store_true", help="Also write the portable ZIPs.")
    parser.add_argument("--private-vc-test", action="store_true", help="Build clearly labeled internal QA installers.")
    args = parser.parse_args()
    if args.version and (not re.fullmatch(r"\d{1,5}\.\d{1,5}\.\d{1,5}", args.version) or any(
            int(n) > 65535 for n in args.version.split("."))):
        parser.error("--version must be a MAJOR.MINOR.PATCH Windows version.")
    editions = EDITIONS if args.edition == "all" else (args.edition,)
    if "PRO" in editions and not all((args.vst_payload, args.stem_x64_root, args.stem_arm64_root)):
        parser.error("PRO requires --vst-payload, --stem-x64-root and --stem-arm64-root.")
    if args.makensis:
        args.makensis = args.makensis.resolve(strict=True)
    if args.private_vc_test and args.portable:
        parser.error("Private VC++ test payloads can only be packaged as internal QA installers.")
    require_file(args.json_license)
    if args.nsis_license:
        require_file(args.nsis_license)
    args.work = args.work.resolve()
    args.work.mkdir(parents=True, exist_ok=False)
    output = args.work / "out"
    output.mkdir()
    for edition in editions:
        for architecture in ARCHITECTURES:
            prepare(args, edition, architecture, output)
    print(f"Output: {output}", flush=True)


if __name__ == "__main__":
    main()
