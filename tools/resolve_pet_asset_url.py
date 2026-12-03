"""Resolve the fixed HTTPS root and signing key used by the runtime catalog."""
import hashlib
import os
from pathlib import Path
import re
import urllib.parse


def main():
    raw = Path("assets/pets/manifest.json").read_bytes()
    manifest = __import__("json").loads(raw)
    source = Path("lib/domain/pet/pet_assets.dart").read_text()
    pinned = re.search(r"bundledSha256\s*=\s*'([0-9a-f]{64})'", source)
    if not pinned or hashlib.sha256(raw).hexdigest() != pinned.group(1):
        raise ValueError("Bundled pet bootstrap manifest does not match its app pin")

    override = os.environ.get("PET_ASSET_BASE_URL", "").strip().rstrip("/")
    base = os.environ.get("ALIYUN_OSS_APP_UPDATE_DOWNLOAD_BASE_URL", "").rstrip("/")
    prefix = os.environ.get("ALIYUN_OSS_PET_ASSET_PREFIX", "poemath/pets").strip("/")
    url = override or (f"{base}/{prefix}" if base else "")
    public_key = os.environ.get("PET_CATALOG_PUBLIC_KEY_HEX", "").strip()
    if url:
        parsed = urllib.parse.urlsplit(url)
        if (parsed.scheme != "https" or not parsed.netloc or parsed.username
                or parsed.query or parsed.fragment):
            raise ValueError("Pet catalog URL must be public HTTPS")
        if not re.fullmatch(r"(?:[0-9a-fA-F]{2}){32}", public_key):
            raise ValueError("PET_CATALOG_PUBLIC_KEY_HEX must be a 32-byte Ed25519 public key")
        url += "/"
    elif public_key and not re.fullmatch(r"(?:[0-9a-fA-F]{2}){32}", public_key):
        raise ValueError("Invalid PET_CATALOG_PUBLIC_KEY_HEX")

    if os.environ.get("GITHUB_ENV"):
        with open(os.environ["GITHUB_ENV"], "a") as output:
            output.write(f"PET_ASSET_BASE_URL={url}\n")
            output.write(f"PET_CATALOG_PUBLIC_KEY_HEX={public_key}\n")
    print("Pet catalog bootstrap and runtime signing configuration verified"
          if url else "No OSS root configured; bundled previews remain available")


if __name__ == "__main__":
    main()
