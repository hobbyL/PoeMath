"""Loopback-only HTTP bridge for the local pet asset workbench.

The browser can review files but cannot run the existing image builders or read
arbitrary local paths. This server exposes only the fixed project inputs and a
small set of allow-listed operations; it never publishes to OSS or GitHub.
"""
from __future__ import annotations

from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hashlib
import json
import mimetypes
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import tempfile
import threading
import time
import uuid
import webbrowser
import zipfile

ROOT = Path(__file__).resolve().parents[2]
EDITOR_ROOT = ROOT / "tools/pet_catalog"
ART_ROOT = ROOT / "docs/pet-design-2026-11-26"
SOURCE = ART_ROOT / "art-export-source-v13-tiger-upright.json"
REQUIREMENTS = ART_ROOT / "app-asset-requirements-v7.json"
KNOWN_DRAFT = ART_ROOT / "asset-build-v13-tiger-upright"
WORK_ROOT = ROOT / "docs/pet-assets-working/initial"
APPROVAL_FILE = WORK_ROOT / "art-approval.json"
MAX_JSON_BYTES = 1_000_000
MAX_MANIFEST_BYTES = 4_000_000
MAX_PACK_JSON_BYTES = 8_000_000
MAX_REVIEW_CHUNK_BYTES = 12 * 1024 * 1024
SHA256_RE = re.compile(r"[0-9a-f]{64}\Z")
SAFE_ID_RE = re.compile(r"[a-z][a-zA-Z0-9-]{0,47}\Z")
SAFE_BUILD_RE = re.compile(r"[a-f0-9]{16}\Z")
REVIEW_STAGE_ORDER = {"egg": 0, "juvenile": 1, "growing": 2, "adult": 3}
REVIEW_SKIN_ORDER = {"base": 0, "adventure": 1, "mythic": 2, "playful": 3}


class WorkbenchError(ValueError):
    pass


def file_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def strict_json(raw: bytes, label: str, limit: int = MAX_JSON_BYTES) -> dict:
    if len(raw) > limit:
        raise WorkbenchError(f"{label} 超过大小限制")

    def unique_pairs(pairs):
        value = {}
        for key, item in pairs:
            if key in value:
                raise WorkbenchError(f"{label} 含有重复字段：{key}")
            value[key] = item
        return value

    try:
        result = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_pairs)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise WorkbenchError(f"{label} 不是有效的 UTF-8 JSON") from error
    if not isinstance(result, dict):
        raise WorkbenchError(f"{label} 顶层必须是对象")
    return result


def safe_identity(value: str) -> tuple[str, str, str]:
    parts = value.split("/")
    if len(parts) != 3 or not all(SAFE_ID_RE.fullmatch(part) for part in (parts[0], parts[2])):
        raise WorkbenchError("资源身份编号无效")
    if parts[1] not in {"egg", "juvenile", "growing", "adult"}:
        raise WorkbenchError("资源成长阶段无效")
    if (parts[1] == "egg") != (parts[2] == "base"):
        raise WorkbenchError("资源身份的阶段和皮肤不匹配")
    return parts[0], parts[1], parts[2]


def review_identity_sort_key(value: str) -> tuple[int, str, str, int]:
    species, stage, skin = safe_identity(value)
    return REVIEW_SKIN_ORDER.get(skin, len(REVIEW_SKIN_ORDER)), skin, species, REVIEW_STAGE_ORDER[stage]


class PetWorkbench:
    def __init__(self, root: Path = ROOT):
        self.root = root.resolve()
        self.art_root = self.root / ART_ROOT.relative_to(ROOT)
        self.source = self.root / SOURCE.relative_to(ROOT)
        self.requirements = self.root / REQUIREMENTS.relative_to(ROOT)
        self.known_draft = self.root / KNOWN_DRAFT.relative_to(ROOT)
        self.work_root = self.root / WORK_ROOT.relative_to(ROOT)
        self.approval_file = self.root / APPROVAL_FILE.relative_to(ROOT)
        self._jobs: dict[str, dict] = {}
        self._active_job: str | None = None
        self._job_lock = threading.RLock()
        self._pack_cache: dict[tuple[str, str], dict] = {}
        self._input_hash_cache: dict[tuple, tuple[str, str]] = {}
        self._build_cache_key: tuple | None = None
        self._build_cache_value: tuple[list[dict], list[dict], str, str] | None = None

    def _input_hashes(self, *, force: bool = False) -> tuple[str, str]:
        signatures = []
        for path in (self.source, self.requirements):
            if not path.is_file() or path.is_symlink():
                raise WorkbenchError(f"找不到固定素材输入：{path.relative_to(self.root)}")
            stat = path.stat()
            signatures.append((str(path), stat.st_ino, stat.st_size, stat.st_mtime_ns))
        cache_key = tuple(signatures)
        if not force and cache_key in self._input_hash_cache:
            return self._input_hash_cache[cache_key]
        hashes = (file_sha256(self.source), file_sha256(self.requirements))
        self._input_hash_cache = {cache_key: hashes}
        return hashes

    def _source(self) -> dict:
        return strict_json(self.source.read_bytes(), "源素材清单", 32 * 1024 * 1024)

    def _expected_identities(self) -> list[str]:
        identities = self._source().get("identities")
        if not isinstance(identities, dict) or not identities:
            raise WorkbenchError("源素材清单没有身份资源")
        values = sorted(identities)
        for identity in values:
            safe_identity(identity)
        return values

    def _output_dirs(self) -> list[Path]:
        paths = [self.known_draft]
        if self.work_root.exists():
            paths.extend(self.work_root.glob("pet-asset-draft-*"))
            paths.extend(self.work_root.glob("pet-asset-build*"))
        return paths

    def _valid_build(self, path: Path, source_hash: str, requirements_hash: str) -> dict | None:
        try:
            resolved = path.resolve(strict=True)
            allowed = self.work_root.resolve() if self.work_root.exists() else self.work_root.resolve()
            if not (resolved == self.known_draft.resolve() or resolved.is_relative_to(allowed)):
                return None
            if path.is_symlink() or not resolved.is_dir():
                return None
            report_path, manifest_path, checksum_path = (
                resolved / "report.json", resolved / "manifest.json", resolved / "manifest.sha256")
            if any(item.is_symlink() or not item.is_file() for item in (report_path, manifest_path, checksum_path)):
                return None
            report = strict_json(report_path.read_bytes(), "build report", MAX_JSON_BYTES)
            manifest_raw = manifest_path.read_bytes()
            if len(manifest_raw) > MAX_MANIFEST_BYTES:
                return None
            manifest = strict_json(manifest_raw, "asset manifest", MAX_MANIFEST_BYTES)
            checksum = checksum_path.read_text(encoding="ascii").strip()
            if checksum != hashlib.sha256(manifest_raw).hexdigest():
                return None
            mode = report.get("status")
            if (report.get("sourceSha256") != source_hash or
                    report.get("requirementsSha256") != requirements_hash or
                    report.get("complete") is not True or
                    manifest.get("sourceSha256") != source_hash or
                    manifest.get("status") != mode or mode not in {"draft", "release"}):
                return None
            if mode == "release" and report.get("artApproved") is not True:
                return None
            if not isinstance(manifest.get("previews"), dict) or not isinstance(manifest.get("packs"), dict):
                return None
            if len(manifest["previews"]) != report.get("identityCount"):
                return None
            key = hashlib.sha256(str(resolved.relative_to(self.root)).encode()).hexdigest()[:16]
            return {
                "key": key,
                "path": resolved,
                "relativePath": resolved.relative_to(self.root).as_posix(),
                "name": resolved.name,
                "mode": mode,
                "version": report.get("version"),
                "sourceSha256": source_hash,
                "identityCount": report.get("identityCount"),
                "packCount": report.get("packCount"),
                "downloadBytes": report.get("downloadBytes"),
                "manifest": manifest,
                "report": report,
            }
        except (OSError, KeyError, TypeError, WorkbenchError, ValueError):
            return None

    def _builds(self, *, force_hash: bool = False) -> tuple[list[dict], list[dict], str, str]:
        source_hash, requirements_hash = self._input_hashes(force=force_hash)
        paths = self._output_dirs()
        file_state = []
        for path in paths:
            try:
                directory = path.stat()
                values = [(directory.st_ino, directory.st_mtime_ns)]
                for name in ("report.json", "manifest.json", "manifest.sha256"):
                    stat = (path / name).stat()
                    values.append((stat.st_size, stat.st_mtime_ns))
                file_state.append((str(path), tuple(values)))
            except OSError:
                file_state.append((str(path), None))
        cache_key = (source_hash, requirements_hash, tuple(file_state))
        if not force_hash and cache_key == self._build_cache_key and self._build_cache_value is not None:
            return self._build_cache_value
        drafts, releases = [], []
        for path in paths:
            item = self._valid_build(path, source_hash, requirements_hash)
            if item is None:
                continue
            (releases if item["mode"] == "release" else drafts).append(item)
        drafts.sort(key=lambda item: (item["path"].stat().st_mtime_ns, item["relativePath"]), reverse=True)
        releases.sort(key=lambda item: (item["path"].stat().st_mtime_ns, item["relativePath"]), reverse=True)
        result = (drafts, releases, source_hash, requirements_hash)
        self._build_cache_key = cache_key
        self._build_cache_value = result
        return result

    def _approval(self, source_hash: str, requirements_hash: str, identities: list[str], draft_key: str | None) -> dict:
        try:
            record = strict_json(self.approval_file.read_bytes(), "审核记录", 128 * 1024)
        except (OSError, WorkbenchError):
            return {"valid": False, "reviewer": None, "confirmedAt": None}
        reviewed = record.get("reviewedIdentities")
        valid = (
            record.get("schemaVersion") == 1 and
            record.get("sourceSha256") == source_hash and
            record.get("requirementsSha256") == requirements_hash and
            record.get("draftBuildKey") == draft_key and
            isinstance(record.get("reviewer"), str) and bool(record["reviewer"].strip()) and
            isinstance(reviewed, list) and all(isinstance(item, str) for item in reviewed) and
            len(reviewed) == len(identities) and
            set(reviewed) == set(identities)
        )
        return {"valid": bool(valid), "reviewer": record.get("reviewer"),
                "confirmedAt": record.get("confirmedAt"),
                "reviewedCount": len(reviewed) if isinstance(reviewed, list) else 0}

    def status(self) -> dict:
        drafts, releases, source_hash, requirements_hash = self._builds()
        identities = self._expected_identities()
        draft = drafts[0] if drafts else None
        release = releases[0] if releases else None
        approval = self._approval(source_hash, requirements_hash, identities, draft["key"] if draft else None)
        with self._job_lock:
            active = self._jobs.get(self._active_job or "")
            active_view = self._public_job(active) if active and active["status"] in {"queued", "running"} else None
        return {
            "source": {"name": self.source.name, "path": self.source.relative_to(self.root).as_posix(),
                       "sha256": source_hash, "requirementsSha256": requirements_hash,
                       "identityCount": len(identities)},
            "draft": self._public_build(draft),
            "release": self._public_build(release),
            "approval": approval,
            "job": active_view,
        }

    @staticmethod
    def _public_build(item: dict | None) -> dict | None:
        if item is None:
            return None
        return {key: item[key] for key in (
            "key", "relativePath", "name", "mode", "version", "sourceSha256",
            "identityCount", "packCount", "downloadBytes")}

    @staticmethod
    def _public_job(job: dict | None) -> dict | None:
        if job is None:
            return None
        return {key: job[key] for key in ("id", "kind", "status", "message", "log")}

    def _resolve_build(self, key: str, mode: str | None = None) -> dict:
        if not SAFE_BUILD_RE.fullmatch(key):
            raise WorkbenchError("资源构建编号无效")
        drafts, releases, _, _ = self._builds()
        found = next((item for item in drafts + releases if item["key"] == key), None)
        if found is None or (mode is not None and found["mode"] != mode):
            raise WorkbenchError("资源构建不存在，或已因源清单变化而失效")
        return found

    def review_index(self, key: str) -> dict:
        build = self._resolve_build(key, "draft")
        catalog = strict_json((self.root / "tools/pet_catalog/bootstrap.json").read_bytes(), "bootstrap catalog")
        species_names = {item["id"]: item["displayName"] for item in catalog.get("species", [])}
        skin_names = {item["id"]: item["displayName"] for item in catalog.get("skins", [])}
        identities = []
        for identity in sorted(build["manifest"]["previews"], key=review_identity_sort_key):
            species, stage, skin = safe_identity(identity)
            identities.append({
                "id": identity,
                "species": species,
                "speciesName": species_names.get(species, species),
                "stage": stage,
                "skin": skin,
                "skinName": "基础外观" if skin == "base" else skin_names.get(skin, skin),
                "previewUrl": f"/api/review/{key}/preview?identity={identity}",
            })
        return {"key": key, "sourceSha256": build["sourceSha256"], "identities": identities}

    def asset_manifest(self, key: str) -> dict:
        return self._resolve_build(key, "release")["manifest"]

    def _pack(self, build: dict, species: str, skin: str) -> dict:
        pack_id = f"{species}/{skin}"
        cache_key = (build["key"], pack_id)
        if cache_key in self._pack_cache:
            return self._pack_cache[cache_key]
        descriptor = build["manifest"]["packs"].get(pack_id)
        if not isinstance(descriptor, dict):
            raise WorkbenchError("动画资源包不存在")
        relative = descriptor.get("path")
        if not isinstance(relative, str) or not relative.startswith("packs/") or ".." in PurePosixPath(relative).parts:
            raise WorkbenchError("动画资源路径无效")
        archive_path = build["path"] / relative
        if archive_path.is_symlink() or not archive_path.is_file():
            raise WorkbenchError("动画资源包文件缺失")
        if archive_path.stat().st_size != descriptor.get("bytes") or file_sha256(archive_path) != descriptor.get("sha256"):
            raise WorkbenchError("动画资源包 SHA-256 校验失败")
        try:
            with zipfile.ZipFile(archive_path) as archive:
                info = archive.getinfo("pack.json")
                if info.file_size > MAX_PACK_JSON_BYTES:
                    raise WorkbenchError("动画数据超过大小限制")
                pack = strict_json(archive.read(info), "动画 pack.json", MAX_PACK_JSON_BYTES)
        except (OSError, zipfile.BadZipFile, KeyError) as error:
            raise WorkbenchError("动画资源包无法读取") from error
        if pack.get("id") != pack_id or not isinstance(pack.get("identities"), dict):
            raise WorkbenchError("动画资源包身份不匹配")
        self._pack_cache[cache_key] = pack
        if len(self._pack_cache) > 3:
            self._pack_cache.pop(next(iter(self._pack_cache)))
        return pack

    def review_identity(self, key: str, identity: str) -> dict:
        build = self._resolve_build(key, "draft")
        species, stage, skin = safe_identity(identity)
        if identity not in build["manifest"]["previews"]:
            raise WorkbenchError("找不到这项预览资源")
        pack = self._pack(build, species, "base" if stage == "egg" else skin)
        item = pack["identities"].get(identity)
        if not isinstance(item, dict) or not isinstance(item.get("bindings"), dict):
            raise WorkbenchError("动画包缺少该身份的动作映射")
        plans = {}
        for action, variants in item["bindings"].items():
            if not SAFE_ID_RE.fullmatch(action) or not isinstance(variants, dict):
                raise WorkbenchError("动作映射格式无效")
            plans[action] = {}
            for state_name, plan_key in variants.items():
                plan = pack["plans"].get(plan_key)
                if not isinstance(plan, dict) or plan.get("identity") != identity:
                    raise WorkbenchError(f"缺少有效动画：{identity}/{action}/{state_name}")
                plans[action][state_name] = plan
        return {"identity": identity, "frameSize": 256, "bindings": item["bindings"], "plans": plans}

    def review_file(self, key: str, identity: str, *, sheet: str | None = None, frame: int | None = None) -> tuple[bytes, str]:
        build = self._resolve_build(key, "draft")
        species, stage, skin = safe_identity(identity)
        if identity not in build["manifest"]["previews"]:
            raise WorkbenchError("找不到这项资源")
        if sheet is None:
            item = build["manifest"]["previews"][identity]
            relative, expected_size, expected_hash = item["path"], item["bytes"], item["sha256"]
            if (not isinstance(relative, str) or ".." in PurePosixPath(relative).parts or
                    not relative.startswith("previews/")):
                raise WorkbenchError("资源路径无效")
            path = build["path"] / relative
            if path.is_symlink() or not path.is_file():
                raise WorkbenchError("资源文件大小校验失败")
            raw = path.read_bytes()
            if len(raw) != expected_size or len(raw) > MAX_REVIEW_CHUNK_BYTES:
                raise WorkbenchError("资源文件大小校验失败")
            if hashlib.sha256(raw).hexdigest() != expected_hash:
                raise WorkbenchError("资源文件 SHA-256 校验失败")
            return raw, "image/webp"
        else:
            if not re.fullmatch(r"[a-z][a-zA-Z0-9/-]{1,191}", sheet):
                raise WorkbenchError("动画图集编号无效")
            pack = self._pack(build, species, "base" if stage == "egg" else skin)
            descriptor = pack.get("sheets", {}).get(sheet)
            if not isinstance(descriptor, dict) or type(frame) is not int or frame < 0 or frame >= descriptor.get("frameCount", 0):
                raise WorkbenchError("动画帧不存在")
            chunk = next((item for item in descriptor.get("chunks", [])
                          if item.get("firstFrame", -1) <= frame < item.get("firstFrame", -1) + item.get("frameCount", 0)), None)
            if chunk is None:
                raise WorkbenchError("动画帧所在图集分块缺失")
            relative, expected_size, expected_hash = chunk["path"], chunk["bytes"], chunk["sha256"]
            if (not isinstance(relative, str) or ".." in PurePosixPath(relative).parts or
                    not relative.startswith("images/") or type(expected_size) is not int or
                    not 0 < expected_size <= MAX_REVIEW_CHUNK_BYTES):
                raise WorkbenchError("动画资源路径或大小无效")
            pack_descriptor = build["manifest"]["packs"][f"{species}/{'base' if stage == 'egg' else skin}"]
            archive_path = build["path"] / pack_descriptor["path"]
            try:
                with zipfile.ZipFile(archive_path) as archive:
                    info = archive.getinfo(relative)
                    if info.file_size != expected_size or info.file_size > MAX_REVIEW_CHUNK_BYTES:
                        raise WorkbenchError("动画图集大小校验失败")
                    raw = archive.read(info)
            except (OSError, zipfile.BadZipFile, KeyError) as error:
                raise WorkbenchError("动画图集无法读取") from error
            if hashlib.sha256(raw).hexdigest() != expected_hash:
                raise WorkbenchError("动画图集 SHA-256 校验失败")
            return raw, "image/webp"

    def approve(self, payload: dict) -> dict:
        drafts, _, source_hash, requirements_hash = self._builds(force_hash=True)
        identities = self._expected_identities()
        reviewer = payload.get("reviewer")
        reviewed = payload.get("reviewedIdentities")
        draft_key = payload.get("draftBuildKey")
        if payload.get("sourceSha256") != source_hash:
            raise WorkbenchError("源素材 SHA-256 已变化，请重新检查并审核")
        if not isinstance(reviewer, str) or not reviewer.strip() or len(reviewer.strip()) > 80:
            raise WorkbenchError("请填写操作者姓名（最多 80 个字符）")
        if payload.get("confirm") is not True:
            raise WorkbenchError("请勾选本人已完成审阅的确认框")
        if (not isinstance(reviewed, list) or not all(isinstance(item, str) for item in reviewed) or
                len(reviewed) != len(identities) or set(reviewed) != set(identities)):
            raise WorkbenchError("必须逐项完成全部资源身份的审核")
        if not isinstance(draft_key, str) or not any(item["key"] == draft_key for item in drafts):
            raise WorkbenchError("审阅用草稿不存在或与当前源素材不匹配")
        record = {
            "schemaVersion": 1,
            "sourceSha256": source_hash,
            "requirementsSha256": requirements_hash,
            "draftBuildKey": draft_key,
            "reviewer": reviewer.strip(),
            "confirmedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "reviewedIdentities": identities,
        }
        self.work_root.mkdir(parents=True, exist_ok=True)
        temporary = self.approval_file.with_suffix(".json.pending")
        temporary.write_text(json.dumps(record, ensure_ascii=False, sort_keys=True, indent=2) + "\n", encoding="utf-8")
        os.replace(temporary, self.approval_file)
        return {"valid": True, "reviewer": record["reviewer"], "confirmedAt": record["confirmedAt"],
                "reviewedCount": len(identities), "sourceSha256": source_hash}

    def _next_output(self, prefix: str, source_hash: str) -> Path:
        self.work_root.mkdir(parents=True, exist_ok=True)
        stem = f"{prefix}-{source_hash[:8]}"
        candidate = self.work_root / stem
        suffix = 2
        while candidate.exists():
            candidate = self.work_root / f"{stem}-{suffix}"
            suffix += 1
        return candidate

    def start_job(self, kind: str, payload: dict) -> dict:
        if kind not in {"draft", "release", "package"}:
            raise WorkbenchError("不支持的本地操作")
        with self._job_lock:
            if self._active_job and self._jobs.get(self._active_job, {}).get("status") in {"queued", "running"}:
                raise WorkbenchError("上一个本地任务仍在运行，请等待完成")
            job_id = uuid.uuid4().hex
            job = {"id": job_id, "kind": kind, "status": "queued", "message": "等待本地任务", "log": [], "result": None, "error": None}
            self._jobs[job_id] = job
            self._active_job = job_id
        thread = threading.Thread(target=self._run_job, args=(job, payload), daemon=True)
        thread.start()
        return self._public_job(job)

    def _log(self, job: dict, message: str) -> None:
        message = message.strip()
        if not message:
            return
        with self._job_lock:
            job["message"] = message
            job["log"].append(message[:500])
            job["log"] = job["log"][-30:]

    def _command(self, job: dict, args: list[str]) -> None:
        if shutil.which("uv") is None:
            raise WorkbenchError("找不到 uv。请先安装项目要求的 uv 环境，再重新打开工作台。")
        self._log(job, "启动本地素材工具")
        inherited = os.environ
        allowed_environment = {
            "PATH", "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "TMP", "TEMP",
            "LANG", "LC_ALL", "XDG_CACHE_HOME", "UV_CACHE_DIR", "SSL_CERT_FILE",
            "SSL_CERT_DIR", "SYSTEMROOT", "WINDIR", "APPDATA", "LOCALAPPDATA", "USERPROFILE",
        }
        child_environment = {key: value for key, value in inherited.items() if key in allowed_environment}
        child_environment["PYTHONUNBUFFERED"] = "1"
        process = subprocess.Popen(
            args, cwd=self.root, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace", bufsize=1,
            env=child_environment,
        )
        assert process.stdout is not None
        for line in process.stdout:
            self._log(job, line)
        code = process.wait()
        if code != 0:
            detail = "\n".join(job["log"][-5:])
            raise WorkbenchError(f"本地工具执行失败（退出码 {code}）。{detail}")

    def _run_job(self, job: dict, payload: dict) -> None:
        with self._job_lock:
            job["status"] = "running"
            job["message"] = "正在执行"
        try:
            if job["kind"] == "draft":
                result = self._build_draft(job, payload)
            elif job["kind"] == "release":
                result = self._build_release(job, payload)
            else:
                result = self._package(job, payload)
            with self._job_lock:
                job["result"] = result
                job["status"] = "succeeded"
                job["message"] = result.get("message", "完成")
        except Exception as error:  # Keep the server alive and surface a useful local error.
            with self._job_lock:
                job["status"] = "failed"
                job["error"] = str(error)
                job["message"] = str(error)
                job["log"].append(str(error)[:500])

    def _build_draft(self, job: dict, payload: dict) -> dict:
        source_hash, _ = self._input_hashes(force=True)
        if payload.get("sourceSha256") != source_hash:
            raise WorkbenchError("源素材 SHA-256 与页面显示不一致，请刷新状态")
        drafts, _, _, _ = self._builds(force_hash=True)
        if drafts:
            return {"message": "找到与当前源素材匹配的草稿，可直接开始审阅", "build": self._public_build(drafts[0])}
        output = self._next_output("pet-asset-draft", source_hash)
        command = [
            "uv", "run", "--with-requirements", "tools/pet_assets_requirements.txt",
            "python3", "tools/build_pet_assets.py", "--source", str(self.source),
            "--requirements", str(self.requirements), "--art-root", str(self.art_root),
            "--output", str(output), "--mode", "draft", "--frame-size", "256",
        ]
        self._command(job, command)
        final_source_hash, _ = self._input_hashes(force=True)
        if final_source_hash != source_hash:
            raise WorkbenchError("源素材在草稿构建期间发生变化，请刷新并重新构建")
        builds, _, _, _ = self._builds(force_hash=True)
        found = next((item for item in builds if item["path"] == output.resolve()), None)
        if found is None:
            raise WorkbenchError("草稿生成完成，但输出没有通过 SHA-256 和报告检查")
        return {"message": "审阅用草稿已生成", "build": self._public_build(found)}

    def _build_release(self, job: dict, payload: dict) -> dict:
        drafts, releases, source_hash, requirements_hash = self._builds(force_hash=True)
        identities = self._expected_identities()
        if payload.get("sourceSha256") != source_hash:
            raise WorkbenchError("源素材 SHA-256 已变化，请重新检查并审核")
        approval = self._approval(source_hash, requirements_hash, identities, drafts[0]["key"] if drafts else None)
        if not approval["valid"]:
            raise WorkbenchError("还没有针对当前草稿和源 SHA-256 的完整本人审核记录")
        if releases:
            return {"message": "找到已通过当前审核记录的正式资源目录", "build": self._public_build(releases[0])}
        output = self.work_root / "pet-asset-build"
        if output.exists():
            output = self._next_output("pet-asset-build", source_hash)
        command = [
            "uv", "run", "--with-requirements", "tools/pet_assets_requirements.txt",
            "python3", "tools/build_pet_assets.py", "--source", str(self.source),
            "--requirements", str(self.requirements), "--art-root", str(self.art_root),
            "--output", str(output), "--mode", "release", "--frame-size", "256",
            "--approved-source-sha256", source_hash,
        ]
        self._command(job, command)
        final_source_hash, _ = self._input_hashes(force=True)
        if final_source_hash != source_hash:
            raise WorkbenchError("源素材在正式构建期间发生变化，请重新审核")
        _, builds, _, _ = self._builds(force_hash=True)
        found = next((item for item in builds if item["path"] == output.resolve()), None)
        if found is None:
            raise WorkbenchError("正式构建结束，但目录未通过源 SHA-256 和构建报告检查")
        return {"message": "正式资源目录已生成并通过检查", "build": self._public_build(found)}

    def _package(self, job: dict, payload: dict) -> dict:
        # Re-read the current snapshot after resolving the exact release artifact.
        _, current_releases, source_hash, requirements_hash = self._builds(force_hash=True)
        build_key = payload.get("buildKey")
        build = self._resolve_build(build_key, "release") if isinstance(build_key, str) else None
        if build is None or build not in current_releases:
            raise WorkbenchError("当前没有可用于打包的正式资源目录")
        identities = self._expected_identities()
        drafts, _, source_hash, requirements_hash = self._builds(force_hash=True)
        approval = self._approval(source_hash, requirements_hash, identities, drafts[0]["key"] if drafts else None)
        if not approval["valid"] or build["sourceSha256"] != source_hash:
            raise WorkbenchError("正式资源审核已失效，请重新审阅当前源素材")
        catalog = payload.get("catalog")
        if not isinstance(catalog, dict):
            raise WorkbenchError("目录数据格式无效")
        catalog_raw = (json.dumps(catalog, ensure_ascii=False, separators=(",", ":"), allow_nan=False) + "\n").encode()
        if len(catalog_raw) > MAX_JSON_BYTES:
            raise WorkbenchError("伙伴目录超过大小限制")
        job_id = job["id"]
        output = self.work_root / f"pet-assets-candidate-{job_id[:8]}.zip"
        with tempfile.TemporaryDirectory(prefix="pet-assets-catalog-") as temp:
            catalog_path = Path(temp) / "catalog.json"
            catalog_path.write_bytes(catalog_raw)
            command = [
                "uv", "run", "--with-requirements", "tools/pet_catalog_requirements.txt",
                "python3", "tools/pet_catalog.py", "package", str(catalog_path),
                str(build["path"]), str(output),
            ]
            self._command(job, command)
            self._log(job, "正在对候选 ZIP 执行正式发布器校验")
            self._command(job, [
                "uv", "run", "--with-requirements", "tools/pet_catalog_requirements.txt",
                "python3", "tools/pet_catalog.py", "validate", str(output),
            ])
        final_drafts, _, final_source_hash, final_requirements_hash = self._builds(force_hash=True)
        final_approval = self._approval(
            final_source_hash,
            final_requirements_hash,
            self._expected_identities(),
            final_drafts[0]["key"] if final_drafts else None,
        )
        if (final_source_hash != source_hash or final_requirements_hash != requirements_hash or
                build["sourceSha256"] != final_source_hash or not final_approval["valid"]):
            raise WorkbenchError("打包期间源素材或审核记录发生变化，候选 ZIP 不可用")
        return {"message": "候选 ZIP 已生成并通过正式发布器校验", "fileName": "pet-assets-candidate.zip",
                "bytes": output.stat().st_size, "downloadUrl": f"/api/download/{job_id}",
                "relativePath": output.relative_to(self.root).as_posix()}

    def job(self, job_id: str) -> dict:
        if not re.fullmatch(r"[a-f0-9]{32}", job_id):
            raise WorkbenchError("本地任务编号无效")
        with self._job_lock:
            job = self._jobs.get(job_id)
            if job is None:
                raise WorkbenchError("找不到本地任务。页面刷新后可重新检查构建状态。")
            result = self._public_job(job)
            result["result"] = job["result"]
            result["error"] = job["error"]
            return result

    def download(self, job_id: str) -> tuple[Path, str]:
        with self._job_lock:
            job = self._jobs.get(job_id)
            if job is None or job.get("kind") != "package" or job.get("status") != "succeeded":
                raise WorkbenchError("候选 ZIP 尚未生成")
            result = job.get("result") or {}
        relative = result.get("relativePath")
        if not isinstance(relative, str):
            raise WorkbenchError("候选 ZIP 文件记录无效")
        candidate = self.root / relative
        if candidate.is_symlink():
            raise WorkbenchError("候选 ZIP 文件不存在")
        path = candidate.resolve()
        if not path.is_relative_to(self.work_root.resolve()) or not path.is_file():
            raise WorkbenchError("候选 ZIP 文件不存在")
        return path, result.get("fileName", "pet-assets-candidate.zip")


class LocalServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address, handler, workbench: PetWorkbench):
        super().__init__(address, handler)
        self.workbench = workbench


class Handler(BaseHTTPRequestHandler):
    server: LocalServer

    def log_message(self, fmt, *args):
        print("[pet-workbench] " + (fmt % args))

    def _headers(self, content_type: str = "application/json; charset=utf-8", *, length: int | None = None):
        self.send_header("Content-Type", content_type)
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy", "default-src 'self'; img-src 'self' data: blob:; connect-src 'self'; style-src 'self'; script-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'")
        if length is not None:
            self.send_header("Content-Length", str(length))

    def _json(self, value: object, status: int = 200):
        raw = json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self._headers(length=len(raw))
        self.end_headers()
        self.wfile.write(raw)

    def _bytes(self, raw: bytes, mime: str, status: int = 200, disposition: str | None = None):
        self.send_response(status)
        self._headers(mime, length=len(raw))
        if disposition:
            self.send_header("Content-Disposition", disposition)
        self.end_headers()
        self.wfile.write(raw)

    def _file(self, path: Path, mime: str, disposition: str | None = None):
        self.send_response(200)
        self._headers(mime, length=path.stat().st_size)
        if disposition:
            self.send_header("Content-Disposition", disposition)
        self.end_headers()
        with path.open("rb") as stream:
            shutil.copyfileobj(stream, self.wfile, length=1024 * 1024)

    def _validate_host(self):
        host = self.headers.get("Host", "")
        if host not in {f"127.0.0.1:{self.server.server_port}", f"localhost:{self.server.server_port}"}:
            raise WorkbenchError("只允许通过本机工作台访问")

    def _validate_origin(self):
        self._validate_host()
        origin = self.headers.get("Origin")
        if origin and origin not in {f"http://127.0.0.1:{self.server.server_port}", f"http://localhost:{self.server.server_port}"}:
            raise WorkbenchError("拒绝来自其他网站的本地请求")

    def _body(self) -> dict:
        content_type = self.headers.get("Content-Type", "").split(";", 1)[0].strip().lower()
        if content_type != "application/json":
            raise WorkbenchError("请求必须使用 JSON")
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError as error:
            raise WorkbenchError("请求长度无效") from error
        if not 1 <= length <= MAX_JSON_BYTES:
            raise WorkbenchError("请求大小超过限制")
        return strict_json(self.rfile.read(length), "本地请求")

    def do_GET(self):
        try:
            self._validate_host()
            from urllib.parse import parse_qs, unquote, urlsplit
            parsed = urlsplit(self.path)
            path = unquote(parsed.path)
            query = parse_qs(parsed.query, strict_parsing=False)
            if path == "/favicon.ico":
                self.send_response(204)
                self.end_headers()
            elif path == "/" or path == "/editor.html":
                file = EDITOR_ROOT / "editor.html"
                self._bytes(file.read_bytes(), "text/html; charset=utf-8")
            elif path in {"/editor.css", "/editor.js", "/editor_core.js", "/editor_workbench.js"}:
                file = EDITOR_ROOT / path.lstrip("/")
                self._bytes(file.read_bytes(), mimetypes.guess_type(file.name)[0] or "text/plain")
            elif path == "/api/status":
                self._json(self.server.workbench.status())
            elif path.startswith("/api/job/"):
                self._json(self.server.workbench.job(path.rsplit("/", 1)[-1]))
            elif path.startswith("/api/download/"):
                file, filename = self.server.workbench.download(path.rsplit("/", 1)[-1])
                self._file(file, "application/zip", disposition=f'attachment; filename="{filename}"')
            elif path.startswith("/api/assets/") and path.endswith("/manifest"):
                key = path.split("/")[3]
                self._json(self.server.workbench.asset_manifest(key))
            elif path.startswith("/api/review/"):
                parts = path.strip("/").split("/")
                if len(parts) < 3:
                    raise WorkbenchError("审核资源路径无效")
                key = parts[2]
                if len(parts) == 3:
                    self._json(self.server.workbench.review_index(key))
                elif len(parts) == 4 and parts[3] == "identity":
                    identity = query.get("identity", [""])[0]
                    self._json(self.server.workbench.review_identity(key, identity))
                elif len(parts) == 4 and parts[3] == "preview":
                    raw, mime = self.server.workbench.review_file(key, query.get("identity", [""])[0])
                    self._bytes(raw, mime)
                elif len(parts) == 4 and parts[3] == "frame":
                    identity = query.get("identity", [""])[0]
                    sheet = query.get("sheet", [""])[0]
                    try:
                        frame = int(query.get("frame", [""])[0])
                    except ValueError as error:
                        raise WorkbenchError("动画帧编号无效") from error
                    raw, mime = self.server.workbench.review_file(key, identity, sheet=sheet, frame=frame)
                    self._bytes(raw, mime)
                else:
                    raise WorkbenchError("审核资源不存在")
            else:
                self.send_error(404)
        except WorkbenchError as error:
            self._json({"error": str(error)}, 400)
        except (OSError, ValueError) as error:
            self._json({"error": str(error)}, 500)

    def do_POST(self):
        try:
            self._validate_origin()
            from urllib.parse import urlsplit
            path = urlsplit(self.path).path
            payload = self._body()
            if path == "/api/review/approve":
                self._json(self.server.workbench.approve(payload))
            elif path == "/api/build/draft":
                self._json({"job": self.server.workbench.start_job("draft", payload)}, 202)
            elif path == "/api/build/release":
                self._json({"job": self.server.workbench.start_job("release", payload)}, 202)
            elif path == "/api/package":
                self._json({"job": self.server.workbench.start_job("package", payload)}, 202)
            else:
                self.send_error(404)
        except WorkbenchError as error:
            self._json({"error": str(error)}, 400)
        except (OSError, ValueError, TypeError) as error:
            self._json({"error": str(error)}, 500)


def main() -> None:
    workbench = PetWorkbench()
    # Read fixed inputs before opening the browser so setup issues are visible in Terminal.
    snapshot = workbench.status()
    server = LocalServer(("127.0.0.1", 0), Handler, workbench)
    url = f"http://127.0.0.1:{server.server_port}/"
    print("小伙伴资源工作台已启动，只接受本机连接。")
    print(f"打开页面：{url}")
    print(f"源素材 SHA-256：{snapshot['source']['sha256']}")
    print("关闭此终端窗口即可停止工作台。")
    webbrowser.open(url)
    try:
        server.serve_forever(poll_interval=0.5)
    except KeyboardInterrupt:
        print("正在关闭小伙伴资源工作台…")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
