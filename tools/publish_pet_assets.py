"""Validate/publish immutable pet packs using the app's existing Aliyun OSS.

Dry run: python3 tools/publish_pet_assets.py <asset-build-directory>
Publish: same command with --upload, using the existing ALIYUN_OSS_* variables.
The app's pinned manifest must match. No image source files are published.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import urllib.error
import urllib.parse
import urllib.request

REPO = Path(__file__).resolve().parent.parent


def validate(root: Path) -> tuple[dict, list[Path]]:
    raw = (root / "manifest.json").read_bytes()
    bundled = (REPO / "assets/pets/manifest.json").read_bytes()
    if raw != bundled:
        raise ValueError("Export manifest differs from the app-pinned manifest")
    manifest = json.loads(raw)
    files = []
    for entry in manifest["packs"].values():
        relative = entry["path"]
        if not re.fullmatch(r"packs/[a-z]+/[a-z]+-[a-f0-9]+\.zip", relative):
            raise ValueError("Unsafe pack path")
        path = root / relative
        raw = path.read_bytes()
        if len(raw) != entry["bytes"] or hashlib.sha256(raw).hexdigest() != entry["sha256"]:
            raise ValueError(f"Pack checksum mismatch: {relative}")
        files.append(path)
    return manifest, files


def remote_bytes(url: str, maximum: int) -> bytes | None:
    try:
        with urllib.request.urlopen(url, timeout=30) as response:
            raw = response.read(maximum + 1)
            if len(raw) > maximum:
                raise ValueError("Existing remote object exceeds expected size")
            return raw
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--upload", action="store_true")
    args = parser.parse_args()
    root = args.directory.resolve()
    manifest, files = validate(root)
    prefix = os.environ.get("ALIYUN_OSS_PET_ASSET_PREFIX", "poemath/pets").strip("/")
    if not re.fullmatch(r"[a-zA-Z0-9_-]+(?:/[a-zA-Z0-9_-]+)*", prefix):
        raise ValueError("Invalid pet asset prefix")
    prefix += "/" + manifest["version"]
    print(json.dumps({"version": manifest["version"], "packs": len(files),
                      "bytes": sum(p.stat().st_size for p in files),
                      "ossPrefix": prefix, "upload": args.upload}, ensure_ascii=False))
    if not args.upload:
        return
    names = ["ALIYUN_OSS_ENDPOINT", "ALIYUN_OSS_BUCKET", "ALIYUN_OSS_ACCESS_KEY_ID",
             "ALIYUN_OSS_ACCESS_KEY_SECRET", "ALIYUN_OSS_APP_UPDATE_DOWNLOAD_BASE_URL"]
    missing = [name for name in names if not os.environ.get(name)]
    if missing:
        raise ValueError("Missing configuration names: " + ", ".join(missing))
    ossutil = shutil.which("ossutil")
    if not ossutil:
        raise ValueError("ossutil is required (same version as the Android release workflow)")
    base = os.environ[names[-1]].rstrip("/")
    uri = urllib.parse.urlsplit(base)
    if uri.scheme != "https" or not uri.netloc or uri.username or uri.query or uri.fragment:
        raise ValueError("Download base must use public HTTPS")
    bucket = os.environ["ALIYUN_OSS_BUCKET"]
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{1,61}[a-z0-9]", bucket):
        raise ValueError("Invalid bucket name")
    # A private, short-lived config avoids exposing credentials in process args.
    with tempfile.TemporaryDirectory(prefix="poemath-pet-oss-") as temporary:
        config = Path(temporary) / "ossutilconfig"
        values = {"endpoint": os.environ[names[0]], "accessKeyID": os.environ[names[2]],
                  "accessKeySecret": os.environ[names[3]]}
        if any("\n" in value or "\r" in value for value in values.values()):
            raise ValueError("Invalid OSS configuration")
        config.write_text("[Credentials]\nlanguage=EN\n" +
                          "".join(f"{key}={value}\n" for key, value in values.items()))
        config.chmod(0o600)
        # Publish the manifest last, once every immutable pack is verified.
        for path in [*files, root / "manifest.json"]:
            relative = path.relative_to(root).as_posix()
            raw = path.read_bytes()
            url = f"{base}/{prefix}/{relative}"
            existing = remote_bytes(url, len(raw))
            if existing is not None:
                if hashlib.sha256(existing).digest() != hashlib.sha256(raw).digest():
                    raise ValueError(f"Refusing to overwrite immutable object: {relative}")
                continue
            subprocess.run([ossutil, "cp", str(path), f"oss://{bucket}/{prefix}/{relative}",
                            "-c", str(config), "--retry-times", "5"], check=True)
            content_type = "application/json" if relative.endswith(".json") else "application/zip"
            subprocess.run([ossutil, "set-meta", f"oss://{bucket}/{prefix}/{relative}",
                            f"Cache-Control:public,max-age=31536000,immutable#Content-Type:{content_type}",
                            "-c", str(config), "-f"], check=True)
            if remote_bytes(url, len(raw)) != raw:
                raise ValueError(f"Public download verification failed: {relative}")
    print(f"PET_ASSET_BASE_URL={base}/{prefix}/")


if __name__ == "__main__":
    main()
