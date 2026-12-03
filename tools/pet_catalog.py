"""Validate, publish, and roll back signed remote pet catalog generations.

Candidate ZIP layout:
  catalog.json
  manifest.json
  previews/... referenced by manifest.json
  packs/... referenced by manifest.json

Publishing never deletes an object. Immutable generation files are uploaded and
read back before the single mutable signed pointer is replaced.
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import tempfile
import urllib.error
import urllib.parse
import urllib.request
import zipfile

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import (
    Ed25519PrivateKey,
    Ed25519PublicKey,
)

REPO = Path(__file__).resolve().parents[1]
MAX_RELEASE_ZIP = 1_900_000_000
MAX_UNCOMPRESSED = 4_000_000_000
MAX_FILES = 25_000
MAX_CATALOG_BYTES = 1_000_000
MAX_MANIFEST_BYTES = 4_000_000
MAX_PREVIEW_BYTES = 12 * 1024 * 1024
MAX_PACK_BYTES = 32 * 1024 * 1024
MAX_PRICE = 1_000_000
SAFE_ID = re.compile(r"^[a-z][a-z0-9-]{0,47}$")
SAFE_PREFIX = re.compile(r"^[A-Za-z0-9_-]+(?:/[A-Za-z0-9_-]+)*$")
KNOWN_ACTIONS = {
    "greet", "affection", "move", "sit", "lieDown", "yawn", "sleep",
    "expression", "jump", "roll", "turn", "celebrate",
}
BASE_ACTIONS = {"greet", "affection", "move"}
STAGES = {"egg", "juvenile", "growing", "adult"}
BOOTSTRAP_MANIFEST = REPO / "assets/pets/manifest.json"
BOOTSTRAP_CATALOG = REPO / "tools/pet_catalog/bootstrap.json"


def strict_json(raw: bytes, *, label: str) -> dict:
    def unique_pairs(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError(f"Duplicate JSON key in {label}: {key}")
            result[key] = value
        return result

    try:
        value = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_pairs)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ValueError(f"Invalid UTF-8 JSON in {label}") from error
    if not isinstance(value, dict):
        raise ValueError(f"{label} root must be an object")
    return value


def exact_keys(value: dict, expected: set[str], label: str) -> None:
    if set(value) != expected:
        raise ValueError(f"{label} fields are incomplete or unknown")


def product_id(value: object, label: str) -> str:
    if not isinstance(value, str) or not SAFE_ID.fullmatch(value):
        raise ValueError(f"Invalid permanent product ID: {label}")
    return value


def display_name(value: object, label: str) -> str:
    if (not isinstance(value, str) or not value.strip() or len(value) > 96
            or any(ord(char) < 32 or ord(char) == 127 for char in value)):
        raise ValueError(f"Invalid display name: {label}")
    return value.strip()


def bounded_int(value: object, minimum: int, maximum: int, label: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or not minimum <= value <= maximum:
        raise ValueError(f"Out-of-range integer: {label}")
    return value


def safe_relative_path(value: object, label: str) -> str:
    if not isinstance(value, str) or not value or "\\" in value or "\x00" in value:
        raise ValueError(f"Unsafe {label} path")
    path = PurePosixPath(value)
    if path.is_absolute() or any(part in {"", ".", ".."} for part in value.split("/")):
        raise ValueError(f"Unsafe {label} path")
    return path.as_posix()


def validate_catalog(raw: bytes, generation: int) -> dict:
    if len(raw) > MAX_CATALOG_BYTES:
        raise ValueError("Catalog exceeds the size limit")
    catalog = strict_json(raw, label="catalog.json")
    exact_keys(catalog, {"schemaVersion", "generation", "minimumClientCapability", "species", "skins"}, "catalog")
    if catalog["schemaVersion"] != 1:
        raise ValueError("Unsupported catalog schema")
    bounded_int(generation, 1, 1 << 62, "generation")
    bounded_int(catalog["minimumClientCapability"], 1, 1000, "minimumClientCapability")
    if not isinstance(catalog["species"], list) or not 1 <= len(catalog["species"]) <= 256:
        raise ValueError("Invalid species list")
    if not isinstance(catalog["skins"], list) or not 1 <= len(catalog["skins"]) <= 256:
        raise ValueError("Invalid skin list")

    species_ids, skin_ids = set(), set()
    for item in catalog["species"]:
        if not isinstance(item, dict):
            raise ValueError("Species item must be an object")
        exact_keys(item, {"id", "displayName", "priceInStars", "isListed", "movementStyle", "actionLabels"}, "species item")
        item["id"] = product_id(item["id"], "species.id")
        item["displayName"] = display_name(item["displayName"], "species.displayName")
        bounded_int(item["priceInStars"], 1, MAX_PRICE, "species.priceInStars")
        if not isinstance(item["isListed"], bool):
            raise ValueError("species.isListed must be boolean")
        if item["movementStyle"] not in {"ground", "flight", "shortFlight", "slither"}:
            raise ValueError("Unsupported species movement style")
        labels = item["actionLabels"]
        if not isinstance(labels, dict) or not BASE_ACTIONS.issubset(labels):
            raise ValueError("Species must define greet, affection, and move actions")
        if not set(labels).issubset(KNOWN_ACTIONS):
            raise ValueError("Unsupported species action")
        for action, label in labels.items():
            labels[action] = display_name(label, f"actionLabels.{action}")
        if item["id"] in species_ids:
            raise ValueError("Duplicate species ID")
        species_ids.add(item["id"])

    for item in catalog["skins"]:
        if not isinstance(item, dict):
            raise ValueError("Skin item must be an object")
        exact_keys(item, {"id", "displayName", "priceInStars", "isListed"}, "skin item")
        item["id"] = product_id(item["id"], "skin.id")
        item["displayName"] = display_name(item["displayName"], "skin.displayName")
        minimum = 0 if item["id"] == "adventure" else 1
        bounded_int(item["priceInStars"], minimum, MAX_PRICE, "skin.priceInStars")
        if not isinstance(item["isListed"], bool):
            raise ValueError("skin.isListed must be boolean")
        if item["id"] in skin_ids:
            raise ValueError("Duplicate skin ID")
        skin_ids.add(item["id"])
    if species_ids & skin_ids:
        raise ValueError("Species and skin IDs must not overlap")
    base = [item for item in catalog["skins"] if item["id"] == "adventure"]
    if len(base) != 1 or base[0]["priceInStars"] != 0 or not base[0]["isListed"]:
        raise ValueError("The free adventure base skin must remain listed at zero stars")
    catalog["generation"] = generation
    return catalog


def _identity(value: object) -> tuple[str, str, str]:
    if not isinstance(value, str):
        raise ValueError("Invalid asset identity")
    parts = value.split("/")
    if len(parts) != 3:
        raise ValueError("Invalid asset identity")
    species = product_id(parts[0], "identity.species")
    if parts[1] not in STAGES:
        raise ValueError("Invalid asset stage")
    skin = "base" if parts[1] == "egg" and parts[2] == "base" else product_id(parts[2], "identity.skin")
    if parts[1] == "egg" and skin != "base":
        raise ValueError("Egg identities must use base skin")
    if parts[1] != "egg" and skin == "base":
        raise ValueError("Non-egg identities need a product skin")
    return species, parts[1], skin


def validate_manifest(raw: bytes, catalog: dict) -> tuple[dict, dict[str, tuple[str, int, str]]]:
    if len(raw) > MAX_MANIFEST_BYTES:
        raise ValueError("Asset manifest exceeds the size limit")
    manifest = strict_json(raw, label="manifest.json")
    if set(manifest) not in (
        {"schemaVersion", "version", "status", "previews", "packs"},
        {"schemaVersion", "version", "status", "previews", "packs", "sourceSha256"},
    ):
        raise ValueError("manifest fields are incomplete or unknown")
    if "sourceSha256" in manifest:
        _hash(manifest["sourceSha256"], "manifest.sourceSha256")
    if manifest["schemaVersion"] != 1 or not isinstance(manifest["version"], str):
        raise ValueError("Unsupported asset manifest")
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", manifest["version"]):
        raise ValueError("Invalid asset manifest version")
    if (
        not isinstance(manifest["status"], str)
        or manifest["status"] not in {"release", "published"}
    ):
        raise ValueError("Asset manifest must be release-approved, not draft")
    species_ids = {item["id"] for item in catalog["species"]}
    skin_ids = {item["id"] for item in catalog["skins"]}
    expected_files: dict[str, tuple[str, int, str]] = {}
    previews = manifest["previews"]
    packs = manifest["packs"]
    if not isinstance(previews, dict) or len(previews) > 10_000 or not isinstance(packs, dict) or len(packs) > 10_000:
        raise ValueError("Invalid asset manifest maps")
    for identity, item in previews.items():
        species, stage, skin = _identity(identity)
        if species not in species_ids or stage != "egg" and skin not in skin_ids:
            raise ValueError("Preview references a product outside catalog")
        if not isinstance(item, dict):
            raise ValueError("Preview descriptor must be an object")
        exact_keys(item, {"path", "bytes", "sha256", "width", "height"}, "preview descriptor")
        path = safe_relative_path(item["path"], "preview")
        size = bounded_int(item["bytes"], 1, MAX_PREVIEW_BYTES, "preview.bytes")
        width = bounded_int(item["width"], 1, 1024, "preview.width")
        height = bounded_int(item["height"], 1, 1024, "preview.height")
        if width * height * 4 > 4 * 1024 * 1024 or not path.startswith("previews/") or not path.endswith(".webp"):
            raise ValueError("Invalid preview dimensions or format")
        digest = _hash(item["sha256"], "preview.sha256")
        _unique_file(expected_files, path, "image/webp", size, digest)
    for pack_id, item in packs.items():
        if not isinstance(item, dict):
            raise ValueError("Pack descriptor must be an object")
        exact_keys(item, {"path", "bytes", "sha256", "expandedBytes", "entryCount", "identities", "dependencies"}, "pack descriptor")
        pack_parts = pack_id.split("/")
        if len(pack_parts) != 2:
            raise ValueError("Invalid pack ID")
        pack_species = product_id(pack_parts[0], "pack.species")
        pack_skin = product_id(pack_parts[1], "pack.skin")
        if pack_species not in species_ids or pack_skin != "base" and pack_skin not in skin_ids:
            raise ValueError("Pack references a product outside catalog")
        path = safe_relative_path(item["path"], "pack")
        size = bounded_int(item["bytes"], 1, MAX_PACK_BYTES, "pack.bytes")
        bounded_int(item["expandedBytes"], 1, 32 * 1024 * 1024, "pack.expandedBytes")
        bounded_int(item["entryCount"], 1, 512, "pack.entryCount")
        digest = _hash(item["sha256"], "pack.sha256")
        if not path.startswith("packs/") or not path.endswith(".zip"):
            raise ValueError("Invalid pack path")
        identities = item["identities"]
        if not isinstance(identities, list) or not 1 <= len(identities) <= 3 or len(set(identities)) != len(identities):
            raise ValueError("Invalid pack identities")
        for identity in identities:
            species, stage, skin = _identity(identity)
            if species != pack_species or ("base" if stage == "egg" else skin) != pack_skin:
                raise ValueError("Pack identity mismatch")
            if identity not in previews:
                raise ValueError("Animation identity is missing its preview")
        dependencies = item["dependencies"]
        if not isinstance(dependencies, list) or len(set(dependencies)) != len(dependencies):
            raise ValueError("Invalid pack dependencies")
        if any(not isinstance(dep, str) or dep == pack_id for dep in dependencies):
            raise ValueError("Invalid pack dependency")
        _unique_file(expected_files, path, "application/zip", size, digest)
    for pack_id, item in packs.items():
        for dependency in item["dependencies"]:
            if dependency not in packs or packs[dependency]["dependencies"]:
                raise ValueError("Invalid pack dependency graph")

    listed_species = {item["id"] for item in catalog["species"] if item["isListed"]}
    listed_skins = {item["id"] for item in catalog["skins"] if item["isListed"]}
    for species in listed_species:
        if f"{species}/egg/base" not in previews:
            raise ValueError(f"Missing egg preview: {species}")
        for stage in {"juvenile", "growing", "adult"}:
            for skin in listed_skins:
                if f"{species}/{stage}/{skin}" not in previews:
                    raise ValueError(f"Missing listed product preview: {species}/{stage}/{skin}")
                if f"{species}/{skin}" not in packs:
                    raise ValueError(f"Missing listed product animation pack: {species}/{skin}")
    return manifest, expected_files


def _unique_file(files: dict, path: str, content_type: str, size: int, digest: str) -> None:
    previous = files.get(path)
    current = (content_type, size, digest)
    if previous is not None and previous != current:
        raise ValueError(f"Conflicting asset path: {path}")
    files[path] = current


def _hash(value: object, label: str) -> str:
    if not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{64}", value):
        raise ValueError(f"Invalid SHA-256: {label}")
    return value


def load_candidate(
    source: Path,
    generation: int,
    *,
    extraction_root: Path | None = None,
) -> tuple[dict, dict, dict[str, Path], bytes, bytes, tempfile.TemporaryDirectory | None]:
    """Load a ZIP or prepared directory without following ZIP paths or links."""
    if source.is_dir():
        root = source.resolve()
        catalog_path, manifest_path = root / "catalog.json", root / "manifest.json"
        catalog_raw, manifest_raw = catalog_path.read_bytes(), manifest_path.read_bytes()
        catalog = validate_catalog(catalog_raw, generation)
        manifest, expected = validate_manifest(manifest_raw, catalog)
        files = _resolve_candidate_files(root, expected)
        return catalog, manifest, files, canonical_json(catalog), manifest_raw, None
    if source.stat().st_size > MAX_RELEASE_ZIP:
        raise ValueError("Release candidate ZIP must be under 1.9 GB")
    with zipfile.ZipFile(source) as archive:
        infos = archive.infolist()
        if len(infos) > MAX_FILES:
            raise ValueError("Candidate contains too many entries")
        total = sum(info.file_size for info in infos)
        if total > MAX_UNCOMPRESSED:
            raise ValueError("Candidate exceeds the uncompressed size limit")
        names = set()
        for info in infos:
            name = safe_relative_path(info.filename.rstrip("/"), "ZIP")
            if info.is_dir():
                continue
            if name in names:
                raise ValueError(f"Duplicate ZIP entry: {name}")
            names.add(name)
            mode = info.external_attr >> 16
            if (mode & 0o170000) == 0o120000:
                raise ValueError("ZIP symbolic links are not allowed")
            if info.flag_bits & 0x1:
                raise ValueError("Encrypted ZIP entries are not allowed")
        catalog_raw = _read_zip_member(archive, "catalog.json", MAX_CATALOG_BYTES)
        manifest_raw = _read_zip_member(archive, "manifest.json", MAX_MANIFEST_BYTES)
        catalog = validate_catalog(catalog_raw, generation)
        manifest, expected = validate_manifest(manifest_raw, catalog)
        expected_names = set(expected) | {"catalog.json", "manifest.json"}
        if names != expected_names:
            raise ValueError("Candidate ZIP must contain only manifest-referenced assets")
        for name, (_, expected_size, _) in expected.items():
            if archive.getinfo(name).file_size != expected_size:
                raise ValueError(f"Candidate asset size mismatch: {name}")
        temp = None
        if extraction_root is None:
            temp = tempfile.TemporaryDirectory(prefix="poemath-pet-candidate-")
            root = Path(temp.name)
        else:
            root = extraction_root
            root.mkdir(parents=True, exist_ok=False)
        try:
            for name in expected:
                destination = root.joinpath(*PurePosixPath(name).parts)
                destination.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(name) as reader, destination.open("wb") as writer:
                    shutil.copyfileobj(reader, writer, length=1024 * 1024)
            for name, raw in (("catalog.json", canonical_json(catalog)), ("manifest.json", manifest_raw)):
                (root / name).write_bytes(raw)
            files = _resolve_candidate_files(root, expected)
            return catalog, manifest, files, canonical_json(catalog), manifest_raw, temp
        except BaseException:
            if temp is not None:
                temp.cleanup()
            elif extraction_root is not None:
                shutil.rmtree(extraction_root, ignore_errors=True)
            raise


def package_candidate(catalog_path: Path, assets_root: Path, output: Path) -> None:
    """Create the exact Release ZIP layout from a catalog and built asset tree."""
    catalog = validate_catalog(catalog_path.read_bytes(), 1)
    manifest_raw = (assets_root / "manifest.json").read_bytes()
    manifest, expected = validate_manifest(manifest_raw, catalog)
    root = assets_root.resolve()
    files = {}
    for relative, (_, size, digest) in expected.items():
        path = root
        for part in PurePosixPath(relative).parts:
            path = path / part
            if path.is_symlink():
                raise ValueError(f"Unsafe asset: {relative}")
        if not path.is_file():
            raise ValueError(f"Missing asset: {relative}")
        raw = path.read_bytes()
        if len(raw) != size or hashlib.sha256(raw).hexdigest() != digest:
            raise ValueError(f"Asset checksum mismatch: {relative}")
        files[relative] = path

    output = output.resolve()
    if output.exists():
        raise ValueError("Output already exists; choose a new candidate path")
    output.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=f".{output.name}-",
        suffix=".pending",
        dir=output.parent,
    )
    os.close(descriptor)
    temporary = Path(temporary_name)
    try:
        with zipfile.ZipFile(temporary, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
            archive.writestr("catalog.json", canonical_json(catalog))
            archive.writestr("manifest.json", manifest_raw)
            for relative, path in sorted(files.items()):
                archive.write(path, relative)
        *_, extracted = load_candidate(temporary, 1)
        if extracted is not None:
            extracted.cleanup()
        if temporary.stat().st_size > MAX_RELEASE_ZIP:
            raise ValueError("Release candidate ZIP must be under 1.9 GB")
        temporary.rename(output)
    finally:
        if temporary.exists():
            temporary.unlink()


def _read_zip_member(archive: zipfile.ZipFile, name: str, maximum: int) -> bytes:
    try:
        info = archive.getinfo(name)
    except KeyError as error:
        raise ValueError(f"Candidate is missing {name}") from error
    if info.file_size > maximum:
        raise ValueError(f"{name} exceeds the size limit")
    with archive.open(info) as reader:
        raw = reader.read(maximum + 1)
    if len(raw) > maximum:
        raise ValueError(f"{name} exceeds the size limit")
    return raw


def _resolve_candidate_files(root: Path, expected: dict) -> dict[str, Path]:
    files = {}
    referenced = set(expected)
    for relative, (content_type, size, digest) in expected.items():
        path = root
        safe_path = True
        for part in PurePosixPath(relative).parts:
            path = path / part
            if path.is_symlink():
                safe_path = False
                break
        if not safe_path or not path.is_file():
            raise ValueError(f"Missing or unsafe asset: {relative}")
        raw = path.read_bytes()
        if len(raw) != size or hashlib.sha256(raw).hexdigest() != digest:
            raise ValueError(f"Asset checksum mismatch: {relative}")
        files[relative] = path
    actual = {
        path.relative_to(root).as_posix()
        for path in root.rglob("*")
        if path.is_file() and path.name not in {"catalog.json", "manifest.json"}
    }
    if actual != referenced:
        raise ValueError("Candidate directory contains unreferenced or missing assets")
    return files


def canonical_json(value: dict) -> bytes:
    return (json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n").encode("utf-8")


def merge_rollback(target: dict, current: dict, generation: int) -> dict:
    """Restore target metadata while keeping newer identifiers as tombstones."""
    restored = json.loads(json.dumps(target))
    restored["generation"] = generation
    for collection in ("species", "skins"):
        by_id = {item["id"]: item for item in restored[collection]}
        for item in current[collection]:
            if item["id"] not in by_id:
                tombstone = dict(item)
                tombstone["isListed"] = False
                restored[collection].append(tombstone)
    return restored


def merge_rollback_assets(
    target_manifest: dict,
    target_files: dict[str, Path],
    current_manifest: dict,
    current_files: dict[str, Path],
) -> tuple[dict, dict[str, Path]]:
    """Retain asset keys absent from the rollback target for newer tombstones."""
    restored = json.loads(json.dumps(target_manifest))
    files = dict(target_files)
    for collection in ("previews", "packs"):
        for asset_id, descriptor in current_manifest[collection].items():
            if asset_id in restored[collection]:
                continue
            restored[collection][asset_id] = descriptor
            path = descriptor["path"]
            if path not in files:
                files[path] = current_files[path]
    return restored, files


def verify_historical_asset_continuity(
    previous_catalog: dict,
    previous_manifest: dict,
    next_catalog: dict,
    next_manifest: dict,
) -> None:
    """Soft-unlisted products keep every prior identity and pack descriptor."""
    next_species = {item["id"]: item for item in next_catalog["species"]}
    next_skins = {item["id"]: item for item in next_catalog["skins"]}
    previous_species = {item["id"] for item in previous_catalog["species"]}
    previous_skins = {item["id"] for item in previous_catalog["skins"]}
    for species_id in previous_species:
        item = next_species.get(species_id)
        if item is None:
            continue
        if not item["isListed"]:
            preview_ids = {
                identity for identity in previous_manifest["previews"]
                if identity.split("/")[0] == species_id
            }
            pack_ids = {
                pack_id for pack_id in previous_manifest["packs"]
                if pack_id.split("/")[0] == species_id
            }
            if not preview_ids.issubset(next_manifest["previews"]) or not pack_ids.issubset(next_manifest["packs"]):
                raise ValueError(f"Unlisted species lost historical assets: {species_id}")
    for skin_id in previous_skins - {"adventure"}:
        item = next_skins.get(skin_id)
        if item is None or item["isListed"]:
            continue
        preview_ids = {
            identity for identity in previous_manifest["previews"]
            if identity.split("/")[1] != "egg" and identity.split("/")[2] == skin_id
        }
        pack_ids = {
            pack_id for pack_id in previous_manifest["packs"]
            if pack_id.split("/")[1] == skin_id
        }
        if not preview_ids.issubset(next_manifest["previews"]) or not pack_ids.issubset(next_manifest["packs"]):
            raise ValueError(f"Unlisted skin lost historical assets: {skin_id}")


def decode_key(value: str) -> bytes:
    value = value.strip()
    try:
        if re.fullmatch(r"(?:[0-9a-fA-F]{2}){32}", value):
            return bytes.fromhex(value)
        raw = base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))
    except (ValueError, base64.binascii.Error) as error:
        raise ValueError("Invalid Ed25519 key encoding") from error
    if len(raw) != 32:
        raise ValueError("Ed25519 key must contain 32 bytes")
    return raw


def base64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def sign_pointer(generation: int, catalog_raw: bytes, manifest_raw: bytes, private_key: Ed25519PrivateKey) -> bytes:
    payload = canonical_json({
        "schemaVersion": 1,
        "generation": generation,
        "catalogSha256": hashlib.sha256(catalog_raw).hexdigest(),
        "manifestSha256": hashlib.sha256(manifest_raw).hexdigest(),
    })
    signature = private_key.sign(payload)
    return canonical_json({"payload": base64url(payload), "signature": base64url(signature)})


def verify_pointer(raw: bytes, public_key: Ed25519PublicKey) -> dict:
    envelope = strict_json(raw, label="pointer.json")
    exact_keys(envelope, {"payload", "signature"}, "pointer")
    try:
        payload_raw = base64.urlsafe_b64decode(envelope["payload"] + "=" * (-len(envelope["payload"]) % 4))
        signature = base64.urlsafe_b64decode(envelope["signature"] + "=" * (-len(envelope["signature"]) % 4))
        public_key.verify(signature, payload_raw)
    except (InvalidSignature, ValueError, TypeError) as error:
        raise ValueError("Active catalog pointer signature is invalid") from error
    payload = strict_json(payload_raw, label="pointer payload")
    exact_keys(payload, {"schemaVersion", "generation", "catalogSha256", "manifestSha256"}, "pointer payload")
    if payload["schemaVersion"] != 1:
        raise ValueError("Unsupported pointer schema")
    bounded_int(payload["generation"], 1, 1 << 62, "pointer.generation")
    _hash(payload["catalogSha256"], "pointer.catalogSha256")
    _hash(payload["manifestSha256"], "pointer.manifestSha256")
    return payload


def _environment() -> dict:
    names = (
        "ALIYUN_OSS_ENDPOINT", "ALIYUN_OSS_BUCKET", "ALIYUN_OSS_ACCESS_KEY_ID",
        "ALIYUN_OSS_ACCESS_KEY_SECRET", "ALIYUN_OSS_APP_UPDATE_DOWNLOAD_BASE_URL",
        "PET_CATALOG_SIGNING_KEY_HEX", "PET_CATALOG_PUBLIC_KEY_HEX",
    )
    missing = [name for name in names if not os.environ.get(name)]
    if missing:
        raise ValueError("Missing required environment values: " + ", ".join(missing))
    prefix = os.environ.get("ALIYUN_OSS_PET_ASSET_PREFIX", "poemath/pets").strip("/")
    if not SAFE_PREFIX.fullmatch(prefix):
        raise ValueError("Invalid pet asset prefix")
    base = os.environ[names[4]].rstrip("/")
    parsed = urllib.parse.urlsplit(base)
    if parsed.scheme != "https" or not parsed.netloc or parsed.username or parsed.query or parsed.fragment:
        raise ValueError("Public OSS download base must use HTTPS")
    bucket = os.environ[names[1]]
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{1,61}[a-z0-9]", bucket):
        raise ValueError("Invalid OSS bucket")
    private = Ed25519PrivateKey.from_private_bytes(decode_key(os.environ[names[5]]))
    public_bytes = decode_key(os.environ[names[6]])
    derived = private.public_key().public_bytes_raw()
    if derived != public_bytes:
        raise ValueError("Configured catalog public key does not match signing key")
    return {"base": base, "prefix": prefix, "bucket": bucket, "private": private,
            "public": Ed25519PublicKey.from_public_bytes(public_bytes)}


def _remote(url: str, maximum: int) -> bytes | None:
    try:
        request = urllib.request.Request(url, headers={"Cache-Control": "no-cache"})
        with urllib.request.urlopen(request, timeout=45) as response:
            raw = response.read(maximum + 1)
            if len(raw) > maximum:
                raise ValueError("Remote object exceeds the allowed size")
            return raw
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise


def active_generation(config: dict) -> tuple[int, dict | None, dict | None, bytes | None]:
    root = f"{config['base']}/{config['prefix']}/"
    pointer_url = root + "catalog/pointer.json"
    raw_pointer = _remote(pointer_url, 32 * 1024)
    if raw_pointer is None:
        return 0, None, None, None
    payload = verify_pointer(raw_pointer, config["public"])
    generation = payload["generation"]
    gen_root = f"{root}catalog/generations/{generation}/"
    catalog_raw = _remote(gen_root + "catalog.json", MAX_CATALOG_BYTES)
    manifest_raw = _remote(gen_root + "manifest.json", MAX_MANIFEST_BYTES)
    if catalog_raw is None or manifest_raw is None:
        raise ValueError("Active pointer references an incomplete generation")
    if hashlib.sha256(catalog_raw).hexdigest() != payload["catalogSha256"] or hashlib.sha256(manifest_raw).hexdigest() != payload["manifestSha256"]:
        raise ValueError("Active generation hash does not match signed pointer")
    catalog = validate_catalog(catalog_raw, generation)
    manifest, _ = validate_manifest(manifest_raw, catalog)
    return generation, catalog, manifest, raw_pointer


def verify_continuity(previous: dict | None, next_catalog: dict) -> None:
    if previous is None:
        bootstrap = strict_json(BOOTSTRAP_MANIFEST.read_bytes(), label="bootstrap manifest")
        bootstrap_species = {key.split("/")[0] for key in bootstrap["previews"]}
        bootstrap_skins = {key.split("/")[2] for key in bootstrap["previews"] if key.split("/")[1] != "egg"}
    else:
        bootstrap_species = {item["id"] for item in previous["species"]}
        bootstrap_skins = {item["id"] for item in previous["skins"]}
    next_species = {item["id"] for item in next_catalog["species"]}
    next_skins = {item["id"] for item in next_catalog["skins"]}
    if not bootstrap_species.issubset(next_species) or not bootstrap_skins.issubset(next_skins):
        raise ValueError("Catalog cannot remove a historical species or skin ID")


def _oss_config(config: dict, directory: Path) -> Path:
    values = {
        "endpoint": os.environ["ALIYUN_OSS_ENDPOINT"],
        "accessKeyID": os.environ["ALIYUN_OSS_ACCESS_KEY_ID"],
        "accessKeySecret": os.environ["ALIYUN_OSS_ACCESS_KEY_SECRET"],
    }
    if any("\n" in value or "\r" in value for value in values.values()):
        raise ValueError("Invalid OSS credential format")
    path = directory / "ossutilconfig"
    path.write_text("[Credentials]\nlanguage=EN\n" + "".join(f"{key}={value}\n" for key, value in values.items()))
    path.chmod(0o600)
    return path


def _upload_object(config: dict, oss_config: Path, local: Path, key: str, content_type: str, *, mutable: bool = False) -> None:
    ossutil = shutil.which("ossutil")
    if not ossutil:
        raise ValueError("ossutil is required for publishing")
    url = f"{config['base']}/{config['prefix']}/{key}"
    raw = local.read_bytes()
    existing = _remote(url, 32 * 1024 if mutable else max(len(raw), 1))
    object_uri = f"oss://{config['bucket']}/{config['prefix']}/{key}"
    if existing is not None and not mutable and existing != raw:
        raise ValueError(f"Refusing to overwrite immutable OSS object: {key}")
    if existing is None or mutable:
        subprocess.run([ossutil, "cp", str(local), object_uri, "-c", str(oss_config), "--retry-times", "5"], check=True)
    cache = "public,max-age=60,must-revalidate" if mutable else "public,max-age=31536000,immutable"
    metadata = f"Cache-Control:{cache}#Content-Type:{content_type}"
    subprocess.run([ossutil, "set-meta", object_uri, metadata, "--update", "-c", str(oss_config), "-f"], check=True)
    verified = _remote(url, len(raw))
    if verified != raw:
        raise ValueError(f"OSS read-back verification failed: {key}")


def _download_generation(config: dict, generation: int, directory: Path) -> tuple[dict, dict, dict[str, Path]]:
    root = f"{config['base']}/{config['prefix']}/catalog/generations/{generation}/"
    catalog_raw = _remote(root + "catalog.json", MAX_CATALOG_BYTES)
    manifest_raw = _remote(root + "manifest.json", MAX_MANIFEST_BYTES)
    if catalog_raw is None or manifest_raw is None:
        raise ValueError("Rollback target generation is unavailable")
    catalog = validate_catalog(catalog_raw, generation)
    manifest, expected = validate_manifest(manifest_raw, catalog)
    files = {}
    for path, (content_type, size, digest) in expected.items():
        raw = _remote(root + path, size)
        if raw is None or len(raw) != size or hashlib.sha256(raw).hexdigest() != digest:
            raise ValueError(f"Rollback target asset is missing or damaged: {path}")
        destination = directory.joinpath(*PurePosixPath(path).parts)
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(raw)
        files[path] = destination
    (directory / "manifest.json").write_bytes(manifest_raw)
    return catalog, manifest, files


def publish(candidate: Path, *, rollback_generation: int | None = None) -> None:
    config = _environment()
    generation, previous_catalog, previous_manifest, previous_pointer = active_generation(config)
    next_generation = generation + 1
    with tempfile.TemporaryDirectory(prefix="poemath-pet-publish-") as temporary:
        workspace = Path(temporary)
        if rollback_generation is None:
            catalog, manifest, files, catalog_raw, manifest_raw, candidate_temp = load_candidate(
                candidate,
                next_generation,
                extraction_root=workspace / "candidate",
            )
        else:
            candidate_temp = None
            if generation == 0 or rollback_generation < 1 or rollback_generation >= generation:
                raise ValueError("Rollback target must be an earlier published generation")
            target_dir = workspace / "target"
            target_dir.mkdir()
            target_catalog, manifest, files = _download_generation(config, rollback_generation, target_dir)
            assert previous_catalog is not None
            catalog = merge_rollback(target_catalog, previous_catalog, next_generation)
            catalog = validate_catalog(canonical_json(catalog), next_generation)
            assert previous_manifest is not None
            current_dir = workspace / "current"
            current_dir.mkdir()
            _, _, current_files = _download_generation(config, generation, current_dir)
            manifest, files = merge_rollback_assets(
                manifest,
                files,
                previous_manifest,
                current_files,
            )
            manifest_raw = canonical_json(manifest)
            validate_manifest(manifest_raw, catalog)
            catalog_raw = canonical_json(catalog)

        verify_continuity(previous_catalog, catalog)
        manifest, expected = validate_manifest(manifest_raw, catalog)
        if previous_catalog is None:
            historical_catalog = strict_json(BOOTSTRAP_CATALOG.read_bytes(), label="bootstrap catalog")
            historical_manifest = strict_json(BOOTSTRAP_MANIFEST.read_bytes(), label="bootstrap manifest")
        else:
            historical_catalog = previous_catalog
            historical_manifest = previous_manifest
        verify_historical_asset_continuity(
            historical_catalog,
            historical_manifest,
            catalog,
            manifest,
        )
        if set(path for path in files if path != "__temporary__") != set(expected):
            raise ValueError("Candidate asset set differs from manifest")
        for path, (content_type, size, digest) in expected.items():
            raw = files[path].read_bytes()
            if len(raw) != size or hashlib.sha256(raw).hexdigest() != digest:
                raise ValueError(f"Pre-publish asset validation failed: {path}")

        catalog_path = workspace / "catalog.json"
        manifest_path = workspace / "manifest.json"
        pointer_path = workspace / "pointer.json"
        catalog_path.write_bytes(catalog_raw)
        manifest_path.write_bytes(manifest_raw)
        pointer = sign_pointer(next_generation, catalog_raw, manifest_raw, config["private"])
        pointer_path.write_bytes(pointer)

        total_bytes = sum(path.stat().st_size for path in files.values() if path.is_file())
        print(json.dumps({"generation": next_generation, "species": len(catalog["species"]),
                          "skins": len(catalog["skins"]), "objects": len(files),
                          "bytes": total_bytes, "rollback": rollback_generation}, ensure_ascii=False))
        with tempfile.TemporaryDirectory(prefix="poemath-pet-oss-") as oss_temp:
            oss_config = _oss_config(config, Path(oss_temp))
            gen_prefix = f"catalog/generations/{next_generation}"
            for relative, path in files.items():
                content_type = expected[relative][0]
                _upload_object(config, oss_config, path, f"{gen_prefix}/{relative}", content_type)
            _upload_object(config, oss_config, manifest_path, f"{gen_prefix}/manifest.json", "application/json")
            _upload_object(config, oss_config, catalog_path, f"{gen_prefix}/catalog.json", "application/json")
            # Re-read all immutable metadata and assets before the mutable pointer.
            root = f"{config['base']}/{config['prefix']}/{gen_prefix}/"
            if _remote(root + "catalog.json", MAX_CATALOG_BYTES) != catalog_raw:
                raise ValueError("Catalog read-back failed")
            if _remote(root + "manifest.json", MAX_MANIFEST_BYTES) != manifest_raw:
                raise ValueError("Manifest read-back failed")
            for relative, path in files.items():
                if _remote(root + relative, expected[relative][1]) != path.read_bytes():
                    raise ValueError(f"Asset read-back failed: {relative}")
            current_after_upload = _remote(
                f"{config['base']}/{config['prefix']}/catalog/pointer.json", 32 * 1024
            )
            if current_after_upload != previous_pointer:
                raise ValueError("Active pointer changed during publication; refusing to overwrite")
            _upload_object(config, oss_config, pointer_path, "catalog/pointer.json", "application/json", mutable=True)
            if _remote(f"{config['base']}/{config['prefix']}/catalog/pointer.json", 32 * 1024) != pointer:
                raise ValueError("Active pointer read-back failed")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    validate_parser = subparsers.add_parser("validate", help="validate a candidate ZIP or directory")
    validate_parser.add_argument("candidate", type=Path)
    package_parser = subparsers.add_parser("package", help="create an exact candidate ZIP")
    package_parser.add_argument("catalog", type=Path)
    package_parser.add_argument("assets", type=Path)
    package_parser.add_argument("output", type=Path)
    publish_parser = subparsers.add_parser("publish", help="publish a candidate as a new generation")
    publish_parser.add_argument("candidate", type=Path)
    rollback_parser = subparsers.add_parser("rollback", help="publish an earlier snapshot as a new generation")
    rollback_parser.add_argument("generation", type=int)
    args = parser.parse_args()
    if args.command == "package":
        package_candidate(args.catalog, args.assets, args.output)
        print(json.dumps({"packaged": str(args.output), "valid": True}, ensure_ascii=False))
    elif args.command == "validate":
        with tempfile.TemporaryDirectory(prefix="poemath-pet-validate-") as temp:
            catalog, manifest, files, _, _, extracted = load_candidate(args.candidate, 1)
            print(json.dumps({"valid": True, "species": len(catalog["species"]),
                              "skins": len(catalog["skins"]), "packs": len(manifest["packs"]),
                              "previews": len(manifest["previews"]), "objects": len(files)}, ensure_ascii=False))
            if extracted is not None:
                extracted.cleanup()
    elif args.command == "publish":
        publish(args.candidate)
    else:
        publish(Path(), rollback_generation=args.generation)


if __name__ == "__main__":
    main()
