"""Build bounded WebP pet packs from pinned, explicitly mapped local artwork.

python tools/build_pet_assets.py --help
Image conversion requires tools/pet_assets_requirements.txt. No network access,
app storage writes, artwork edits, or publishing are performed by this tool.
"""
from __future__ import annotations

import argparse
import hashlib
import io
import json
import math
from pathlib import Path, PurePosixPath
import re
import shutil
import sys
import tempfile
import zipfile

SCHEMA = 1
STATES = ("idle", "resting", "sleeping", "sad")
ID = re.compile(r"[a-z][a-zA-Z0-9-]*\Z")
SHA256 = re.compile(r"[0-9a-f]{64}\Z")
MAX_ATLAS_PIXELS = 4096 * 4096
MAX_SOURCE_BYTES = 32 * 1024 * 1024


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def encoded(value: object) -> bytes:
    return (json.dumps(value, ensure_ascii=False, sort_keys=True,
                       separators=(",", ":"), allow_nan=False) + "\n").encode()


def decode_json(raw: bytes) -> dict:
    def unique(pairs):
        result = {}
        for key, value in pairs:
            require(key not in result, f"Duplicate JSON key: {key}")
            result[key] = value
        return result
    result = json.loads(raw, object_pairs_hook=unique)
    require(isinstance(result, dict), "Expected JSON object")
    return result


def load_json(path: Path) -> dict:
    return decode_json(path.read_bytes())


def integer(value: object, minimum: int, maximum: int, name: str) -> int:
    require(type(value) is int and minimum <= value <= maximum, f"Invalid {name}: {value}")
    return value


def identity_parts(identity: str) -> tuple[str, str, str]:
    parts = identity.split("/")
    require(len(parts) == 3 and all(ID.fullmatch(p) for p in parts),
            f"Invalid identity: {identity}")
    species, stage, skin = parts
    require(stage in ("egg", "juvenile", "growing", "adult"), f"Invalid stage: {identity}")
    require((stage == "egg") == (skin == "base"), f"Invalid egg skin: {identity}")
    return species, stage, skin


def source_path(root: Path, value: str) -> Path:
    require(isinstance(value, str) and "\\" not in value, "Invalid source path")
    relative = PurePosixPath(value)
    require(value and not relative.is_absolute() and
            all(part not in (".", "..", "") for part in value.split("/")),
            f"Unsafe source path: {value}")
    path = (root / relative).resolve()
    require(path.is_relative_to(root.resolve()) and path.is_file(),
            f"Source missing or outside art root: {value}")
    return path


def sheet_identity(key: str) -> str:
    parts = key.split("/")
    require(len(parts) == 4 and ID.fullmatch(parts[-1]), f"Invalid sheet: {key}")
    identity = "/".join(parts[:3])
    identity_parts(identity)
    return identity


def validate(source: dict, requirements: dict, root: Path) -> dict:
    require(source.get("schemaVersion") == SCHEMA and
            requirements.get("schemaVersion") == SCHEMA, "Unsupported source schema")
    expected = requirements["identities"]
    require(isinstance(expected, dict) and expected, "Empty requirements")
    identities, sheets, plans = source["identities"], source["sheets"], source["plans"]
    require(set(identities) == set(expected), "Identity matrix does not match app catalog")
    for identity, actions in expected.items():
        identity_parts(identity)
        require(isinstance(actions, list) and actions and len(set(actions)) == len(actions)
                and all(isinstance(a, str) and ID.fullmatch(a) for a in actions),
                f"Invalid action requirements: {identity}")
    used = set()
    source_bytes = 0
    for key, sheet in sheets.items():
        require(sheet_identity(key) in identities, f"Unknown sheet identity: {key}")
        frame = integer(sheet["frameSize"], 1, 1024, "source frame size")
        columns = integer(sheet["columns"], 1, 16, "columns")
        count = integer(sheet["frameCount"], 1, 256, "frame count")
        width, height = frame * columns, frame * math.ceil(count / columns)
        require(width * height <= MAX_ATLAS_PIXELS, f"Oversized source atlas: {key}")
        require(isinstance(sheet["sha256"], str) and SHA256.fullmatch(sheet["sha256"]),
                f"Invalid source hash: {key}")
        path = source_path(root, sheet["path"])
        require(path.stat().st_size <= MAX_SOURCE_BYTES, f"Oversized source file: {key}")
        raw = path.read_bytes()
        require(digest(raw) == sheet["sha256"], f"Source hash mismatch: {key}")
        source_bytes += len(raw)

    def pose(ref: dict, identity: str, timed: bool = True):
        key = ref["sheet"]
        require(key in sheets, f"Missing sheet: {key}")
        # No cross-species, cross-stage or cross-skin substitutes.
        require(sheet_identity(key) == identity, f"Mixed identity in {identity}: {key}")
        integer(ref["frame"], 0, sheets[key]["frameCount"] - 1, "frame index")
        if timed:
            integer(ref["ms"], 1, 10000, "frame duration")
        used.add(key)

    for key, plan in plans.items():
        identity = plan["identity"]
        require(identity in identities, f"Unknown plan identity: {key}")
        require(ID.fullmatch(plan["action"]) and plan["fromState"] in STATES,
                f"Invalid action/state: {key}")
        require(key == f'{identity}/{plan["action"]}/{plan["fromState"]}', f"Invalid plan key: {key}")
        integer(plan["cycles"], 1, 12, "loop count")
        require(type(plan["repeatable"]) is bool and plan["endState"] in
                (*STATES, "hatched", "hatchedPreview", "crackedPreview"), f"Invalid terminal state: {key}")
        frames = []
        for section in ("enter", "cycle", "exit"):
            require(isinstance(plan[section], list) and len(plan[section]) <= 256,
                    f"Invalid {section}: {key}")
            for ref in plan[section]:
                pose(ref, identity)
            frames.extend(plan[section])
        require(frames, f"Empty animation: {key}")
        require(not plan["repeatable"] or plan["cycle"], f"Empty repeatable cycle: {key}")
        pose(plan["endpoint"], identity)
        require(plan["endpoint"] == frames[-1], f"Endpoint is not final pose: {key}")

    missing = {}
    for identity, item in identities.items():
        pose(item["preview"], identity, timed=False)
        bindings = item["bindings"]
        require(isinstance(bindings, dict), f"Invalid bindings: {identity}")
        states = ("idle",) if identity_parts(identity)[1] == "egg" else STATES
        for action, variants in bindings.items():
            require(ID.fullmatch(action) and set(variants) == set(states),
                    f"Incomplete transition variants: {identity}/{action}")
            for state, key in variants.items():
                require(key in plans and plans[key]["identity"] == identity and
                        plans[key]["fromState"] == state, f"Invalid binding: {identity}/{action}/{state}")
                if action == "hatch":
                    require(plans[key]["endState"] != "crackedPreview",
                            f"Cracked egg is not complete hatching: {identity}")
        absent = sorted(set(expected[identity]) - set(bindings))
        if absent:
            missing[identity] = absent
    return {"identityCount": len(identities), "sourceSheetCount": len(sheets),
            "usedSheetCount": len(used), "sourceBytes": source_bytes,
            "missingActions": missing, "complete": not missing,
            "usedSheets": sorted(used)}


def webp(image, *, quality: int, method: int) -> bytes:
    buffer = io.BytesIO()
    image.save(buffer, format="WEBP", quality=quality, method=method, exact=True)
    return buffer.getvalue()


def resized(image, size: int):
    from PIL import Image
    # Work per cell to avoid bleeding into a neighbouring animal. Premultiplied
    # alpha prevents transparent white RGB from creating a pale fringe.
    return image.convert("RGBa").resize((size, size), Image.Resampling.LANCZOS).convert("RGBA")


def zip_entry(archive: zipfile.ZipFile, name: str, raw: bytes, *, compress=False):
    info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
    info.create_system = 3
    info.external_attr = 0o100644 << 16
    info.compress_type = zipfile.ZIP_DEFLATED if compress else zipfile.ZIP_STORED
    archive.writestr(info, raw)


def build(source_file: Path, requirements_file: Path, art_root: Path, output: Path,
          *, mode="draft", frame_size=256, quality=80, webp_method=3,
          approved_source_sha256: str | None = None,
          max_pack_bytes=12 * 1024 * 1024) -> dict:
    from PIL import Image, features, __version__ as pillow_version
    require(features.check("webp"), "Pillow was built without WebP support")
    require(mode in ("draft", "release"), "Invalid build mode")
    require(frame_size in (160, 256), "Animation frame size must be 160 or 256")
    integer(quality, 1, 100, "WebP quality")
    integer(webp_method, 0, 6, "WebP method")
    integer(max_pack_bytes, 1024, 128 * 1024 * 1024, "pack budget")
    output = output.resolve()
    require(not output.exists(), "Output exists; use a new version directory")
    source_raw, requirements_raw = source_file.read_bytes(), requirements_file.read_bytes()
    source, requirements = decode_json(source_raw), decode_json(requirements_raw)
    report = validate(source, requirements, art_root)
    source_sha = digest(source_raw)
    if mode == "release":
        require(report["complete"], f'Incomplete actions in {len(report["missingActions"])} identities')
        require(approved_source_sha256 == source_sha, "Artwork approval must match this exact source manifest SHA-256")
    config = {"schemaVersion": SCHEMA, "frameSize": frame_size, "quality": quality,
              "pillow": pillow_version, "webp": features.version("webp"),
              "chunkFrames": 4, "webpMethod": webp_method, "mode": mode,
              "maxPackBytes": max_pack_bytes,
              "builderSha256": digest(Path(__file__).read_bytes())}
    version = digest(encoded({**config, "source": source_sha,
                              "requirements": digest(requirements_raw)}))[:20]
    output.parent.mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix=f".{output.name}-", dir=output.parent))
    try:
        previews = {}
        pack_groups = {}
        for identity in sorted(source["identities"]):
            species, _, skin = identity_parts(identity)
            pack_groups.setdefault(f"{species}/{skin}", []).append(identity)
        packages = {}
        for pack_id, identity_ids in sorted(pack_groups.items()):
            entries = {}
            atlas_map = {}
            relevant_sheets = [key for key in report["usedSheets"] if sheet_identity(key) in identity_ids]
            for key in relevant_sheets:
                sheet = source["sheets"][key]
                raw = source_path(art_root, sheet["path"]).read_bytes()
                require(digest(raw) == sheet["sha256"], f"Source changed during build: {key}")
                size, columns, count = sheet["frameSize"], sheet["columns"], sheet["frameCount"]
                with Image.open(io.BytesIO(raw)) as original:
                    require(original.format == "PNG" and original.size ==
                            (size * columns, size * math.ceil(count / columns)),
                            f"Source dimensions/format do not match manifest: {key}")
                    require("A" in original.getbands(), f"Source must have alpha: {key}")
                    image = original.convert("RGBA")
                frames = []
                for index in range(count):
                    x, y = index % columns * size, index // columns * size
                    frames.append(image.crop((x, y, x + size, y + size)))
                identity = sheet_identity(key)
                preview = source["identities"][identity]["preview"]
                if preview["sheet"] == key:
                    preview_raw = webp(resized(frames[preview["frame"]], 256),
                                       quality=quality, method=webp_method)
                    preview_path = f"previews/{identity}.webp"
                    destination = staging / preview_path
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    destination.write_bytes(preview_raw)
                    previews[identity] = {"path": preview_path, "bytes": len(preview_raw),
                                          "sha256": digest(preview_raw), "width": 256, "height": 256}
                chunks = []
                # Four-frame chunks keep a 256 px animation decode at 1 MiB,
                # even if the original atlas contains 16 or 32 full poses.
                for start in range(0, count, 4):
                    length = min(4, count - start)
                    width, height = frame_size * 2, frame_size * math.ceil(length / 2)
                    chunk = Image.new("RGBA", (width, height))
                    for cell, frame in enumerate(frames[start:start + length]):
                        chunk.paste(resized(frame, frame_size),
                                    (cell % 2 * frame_size, cell // 2 * frame_size))
                    chunk_raw = webp(chunk, quality=quality, method=webp_method)
                    chunk_name = f"images/{key.replace('/', '-')}-{start:03d}.webp"
                    entries[chunk_name] = chunk_raw
                    chunks.append({"path": chunk_name, "firstFrame": start, "frameCount": length,
                                   "width": width, "height": height, "columns": 2,
                                   "bytes": len(chunk_raw), "sha256": digest(chunk_raw),
                                   "decodedBytes": width * height * 4})
                atlas_map[key] = {"frameSize": frame_size, "frameCount": count, "chunks": chunks}
            package = {"schemaVersion": SCHEMA, "version": version, "id": pack_id,
                       "status": mode, "sheets": atlas_map,
                       "identities": {key: source["identities"][key] for key in identity_ids},
                       "plans": {key: value for key, value in source["plans"].items()
                                 if value["identity"] in identity_ids}}
            entries["pack.json"] = encoded(package)
            archive_path = staging / "current-pack.zip"
            with zipfile.ZipFile(archive_path, "w") as archive:
                for name, raw in sorted(entries.items()):
                    zip_entry(archive, name, raw, compress=name.endswith(".json"))
            archive_bytes = archive_path.stat().st_size
            require(archive_bytes <= max_pack_bytes, f"Pack exceeds budget: {pack_id} ({archive_bytes} bytes)")
            archive_sha = digest(archive_path.read_bytes())
            relative = f"packs/{pack_id}-{archive_sha[:16]}.zip"
            destination = staging / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            archive_path.rename(destination)
            species, skin = pack_id.split("/")
            packages[pack_id] = {"path": relative, "sha256": archive_sha, "bytes": archive_bytes,
                                 "expandedBytes": sum(len(v) for v in entries.values()),
                                 "entryCount": len(entries),
                                 "dependencies": [] if skin == "base" else [f"{species}/base"],
                                 "identities": identity_ids}
            print(f"{pack_id}: {archive_bytes / 1024:.0f} KiB", flush=True)
        require(set(previews) == set(source["identities"]), "Missing static previews")
        report.pop("usedSheets")
        report.update({"status": mode, "sourceSha256": source_sha,
                       "requirementsSha256": digest(requirements_raw), "version": version,
                       "buildConfig": config, "previewsBytes": sum(p["bytes"] for p in previews.values()),
                       "downloadBytes": sum(p["bytes"] for p in packages.values()),
                       "packCount": len(packages), "maxChunkDecodedBytes": frame_size * frame_size * 16,
                       "artApproved": mode == "release"})
        manifest = {"schemaVersion": SCHEMA, "version": version, "status": mode,
                    "sourceSha256": source_sha, "previews": previews, "packs": packages}
        manifest_raw = encoded(manifest)
        (staging / "manifest.json").write_bytes(manifest_raw)
        (staging / "manifest.sha256").write_text(digest(manifest_raw) + "\n")
        (staging / "report.json").write_bytes(encoded(report))
        # Never replace an existing release; the caller selects a fresh version.
        require(not output.exists(), "Output appeared while building")
        staging.rename(output)
        return report
    finally:
        if staging.exists():
            shutil.rmtree(staging)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path)
    parser.add_argument("--requirements", required=True, type=Path)
    parser.add_argument("--art-root", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--mode", choices=("draft", "release"), default="draft")
    parser.add_argument("--frame-size", type=int, choices=(160, 256), default=256)
    parser.add_argument("--quality", type=int, default=80)
    parser.add_argument("--webp-method", type=int, choices=range(7), default=3)
    parser.add_argument("--max-pack-mib", type=int, default=12)
    parser.add_argument("--approved-source-sha256")
    args = parser.parse_args()
    try:
        report = build(args.source, args.requirements, args.art_root, args.output,
                       mode=args.mode, frame_size=args.frame_size, quality=args.quality,
                       webp_method=args.webp_method,
                       approved_source_sha256=args.approved_source_sha256,
                       max_pack_bytes=args.max_pack_mib * 1024 * 1024)
        print(json.dumps(report, ensure_ascii=False, indent=2))
        return 0
    except (ValueError, KeyError, TypeError, OSError) as error:
        print(f"Pet asset build failed: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
