#!/usr/bin/env python3
"""Stage the verified native ONNX Runtime and offline Open-Unmix models."""

import argparse
import hashlib
import shutil
import tempfile
import zipfile
from pathlib import Path


ORT_VERSION = "1.24.4"
ORT_ARCHIVES = {
    "arm64": "47dc80aa39da792271af10be5993919536a4dab0965ec1e6043ef37f1df7a693",
    "x64": "d2319fddfb6ea4db99ccc4b60c85c517bcd855721f5daa6a06d40d7cb2ee2357",
}
ORT_DLLS = {
    "arm64": "724d81ac50b11bfaa01ab3ce01b99fb6734a4b762259a8be4395ca662ce99fe6",
    "x64": "b95efb2113b603bbbf3f191061c5516a871ed546893c820e4f3b7b6c358dbf2a",
}
MODELS = {
    "bass": "cb9d14b180ed2e7dcf1c76acfa96cc373f6228c71b80a0f3096e282e9106c040",
    "drums": "b5472fe5f683cfa27e44caa82859984400788e4dd8ea7602a721fa4ea365e8c2",
    "other": "2650bc0def77e52de6ffeb32c5bb6063e84896e80a32cc33e53ebea010a54034",
    "vocals": "d1297b08e1849f0264da64d995d7489d85e07160b659ccce19b55b7e553ff854",
}
PRIVATE_QA_MARKER = "Private-VC-Runtime-QA.txt"


def sha256(file):
    digest = hashlib.sha256()
    with file.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def verify(path, expected):
    if sha256(path) != expected:
        raise ValueError(f"SHA-256 mismatch: {path}")


def vc_files(arch):
    common = ("msvcp140.dll", "msvcp140_1.dll", "vcruntime140.dll")
    return common + (("vcruntime140_1.dll",) if arch == "x64" else ())


def stage(architecture, archive, models, openunmix_license, conversion_license, install_root, private_redist=None):
    verify(archive, ORT_ARCHIVES[architecture])
    for part, checksum in MODELS.items():
        verify(models / f"umxhq_{part}.onnx", checksum)
    install_root.mkdir(parents=True, exist_ok=True)
    final = install_root / "StemEngine"
    if final.exists():
        raise FileExistsError(f"Use a clean staging directory: {final}")

    with tempfile.TemporaryDirectory(prefix=".stem-stage-", dir=install_root) as folder:
        destination = Path(folder) / "StemEngine"
        destination.mkdir()
        distribution = f"onnxruntime-win-{architecture}-{ORT_VERSION}"
        members = {
            "lib/onnxruntime.dll": "onnxruntime.dll",
            "lib/onnxruntime_providers_shared.dll": "onnxruntime_providers_shared.dll",
            "LICENSE": "ONNX-Runtime-LICENSE.txt",
            "ThirdPartyNotices.txt": "ONNX-Runtime-ThirdPartyNotices.txt",
            "Privacy.md": "ONNX-Runtime-Privacy.md",
        }
        with zipfile.ZipFile(archive) as release:
            for source, target in members.items():
                with release.open(f"{distribution}/{source}") as original, (destination / target).open("xb") as result:
                    shutil.copyfileobj(original, result)
        verify(destination / "onnxruntime.dll", ORT_DLLS[architecture])

        weights = destination / "models"
        weights.mkdir()
        for part in MODELS:
            model = f"umxhq_{part}.onnx"
            shutil.copyfile(models / model, weights / model)
        shutil.copyfile(openunmix_license, weights / "Open-Unmix-MIT-LICENSE.txt")
        shutil.copyfile(conversion_license, weights / "Open-Unmix-ONNX-MIT-LICENSE.txt")
        (destination / "NOTICE.txt").write_text(
            "BeatBlocks Studio includes native ONNX Runtime and Open-Unmix UMX-HQ models.\n\n"
            f"ONNX Runtime {ORT_VERSION}, Microsoft, MIT\n"
            f"https://github.com/microsoft/onnxruntime/releases/tag/v{ORT_VERSION}\n"
            "See ONNX-Runtime-LICENSE.txt and ONNX-Runtime-ThirdPartyNotices.txt.\n\n"
            "Original UMX-HQ weights, Open-Unmix / SigSep, MIT\n"
            "https://zenodo.org/records/3370489\n\n"
            "ONNX conversion and distributed checkpoints, Santiago Quiroz, MIT\n"
            "https://github.com/santiquiroz/port-openunmix-onnx/releases/tag/models-v1.0\n"
            "See both MIT notices in the models folder.\n",
            encoding="utf-8",
        )
        if private_redist:
            for name in vc_files(architecture):
                shutil.copyfile(private_redist / name, destination / name)
            (destination / PRIVATE_QA_MARKER).write_text(
                "Internal QA payload with app-local Visual C++ DLLs. Do not distribute.\n", encoding="utf-8"
            )
        destination.rename(final)
    return final


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--architecture", choices=ORT_ARCHIVES, required=True)
    parser.add_argument("--ort-zip", type=Path, required=True)
    parser.add_argument("--models", type=Path, required=True)
    parser.add_argument("--openunmix-license", type=Path, required=True)
    parser.add_argument("--conversion-license", type=Path, required=True)
    parser.add_argument("--install-root", type=Path, required=True)
    parser.add_argument("--private-redist", type=Path, help="App-local VC++ DLLs for an internal QA run only.")
    inputs = parser.parse_args()
    print(stage(inputs.architecture, inputs.ort_zip, inputs.models, inputs.openunmix_license,
                inputs.conversion_license, inputs.install_root, inputs.private_redist))
