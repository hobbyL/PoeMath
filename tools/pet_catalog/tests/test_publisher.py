import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
import zipfile
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import pet_catalog


class PetCatalogPublisherTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.image = Path("assets/pets/previews/tiger-juvenile-adventure.webp").read_bytes()
        self.catalog = {
            "schemaVersion": 1,
            "generation": 0,
            "minimumClientCapability": 1,
            "species": [{
                "id": "otter", "displayName": "小水獭", "priceInStars": 100,
                "isListed": True, "movementStyle": "ground",
                "actionLabels": {"greet": "打招呼", "affection": "摸摸", "move": "划水"},
            }],
            "skins": [
                {"id": "adventure", "displayName": "冒险伙伴", "priceInStars": 0, "isListed": True},
                {"id": "aurora", "displayName": "极光", "priceInStars": 80, "isListed": True},
            ],
        }
        self.manifest = {"schemaVersion": 1, "version": "test-v1", "status": "published",
                         "previews": {}, "packs": {}}
        self.files = {}
        for stage, skin in [("egg", "base"), *[(stage, skin) for stage in
                ("juvenile", "growing", "adult") for skin in ("adventure", "aurora")]]:
            identity = f"otter/{stage}/{skin}"
            path = f"previews/{identity}.webp"
            self.manifest["previews"][identity] = {
                "path": path, "bytes": len(self.image),
                "sha256": hashlib.sha256(self.image).hexdigest(), "width": 256, "height": 256,
            }
            self.files[path] = self.image
        pack_specs = {
            "otter/base": ["otter/egg/base"],
            "otter/adventure": [f"otter/{stage}/adventure" for stage in ("juvenile", "growing", "adult")],
            "otter/aurora": [f"otter/{stage}/aurora" for stage in ("juvenile", "growing", "adult")],
        }
        for pack_id, identities in pack_specs.items():
            pack = f"pack bytes: {pack_id}".encode()
            path = f"packs/otter/{pack_id.split('/')[1]}.zip"
            self.manifest["packs"][pack_id] = {
                "path": path, "bytes": len(pack), "sha256": hashlib.sha256(pack).hexdigest(),
                "expandedBytes": 100, "entryCount": 1, "identities": identities,
                "dependencies": [],
            }
            self.files[path] = pack
        self._write_directory(self.root)

    def _write_directory(self, root):
        root.mkdir(parents=True, exist_ok=True)
        (root / "catalog.json").write_text(json.dumps(self.catalog, ensure_ascii=False))
        (root / "manifest.json").write_text(json.dumps(self.manifest, ensure_ascii=False))
        for relative, raw in self.files.items():
            path = root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(raw)

    def test_valid_directory_and_release_zip_are_content_verified(self):
        catalog, manifest, files, catalog_raw, manifest_raw, temp = pet_catalog.load_candidate(self.root, 4)
        self.assertIsNone(temp)
        self.assertEqual(catalog["generation"], 4)
        self.assertEqual(len(manifest["previews"]), 7)
        self.assertEqual(len(files), 10)

        archive_path = self.root.parent / "candidate.zip"
        with zipfile.ZipFile(archive_path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for path in self.root.rglob("*"):
                if path.is_file():
                    archive.write(path, path.relative_to(self.root).as_posix())
        extracted = None
        try:
            zip_catalog, _, zip_files, _, _, extracted = pet_catalog.load_candidate(archive_path, 5)
            self.assertEqual(zip_catalog["generation"], 5)
            self.assertEqual(set(zip_files), set(files))
        finally:
            if extracted is not None:
                extracted.cleanup()

    def test_package_command_writes_only_referenced_candidate_objects(self):
        catalog_path = self.root / "catalog-source.json"
        catalog_path.write_text(json.dumps(self.catalog, ensure_ascii=False))
        output = self.root / "packaged-candidate.zip"

        pet_catalog.package_candidate(catalog_path, self.root, output)
        catalog, manifest, files, _, _, extracted = pet_catalog.load_candidate(output, 3)
        try:
            self.assertEqual(catalog["generation"], 3)
            self.assertEqual(set(files), set(self.files))
            with zipfile.ZipFile(output) as archive:
                self.assertEqual(
                    set(archive.namelist()),
                    {"catalog.json", "manifest.json", *self.files},
                )
        finally:
            if extracted is not None:
                extracted.cleanup()

    def test_rejects_duplicate_fields_bad_hash_and_missing_listed_asset(self):
        with self.assertRaisesRegex(ValueError, "Duplicate JSON key"):
            pet_catalog.validate_catalog(b'{"schemaVersion":1,"schemaVersion":1}', 1)
        self.manifest["packs"]["otter/adventure"]["sha256"] = "0" * 64
        (self.root / "manifest.json").write_text(json.dumps(self.manifest))
        with self.assertRaisesRegex(ValueError, "checksum mismatch"):
            pet_catalog.load_candidate(self.root, 1)
        self.manifest["packs"]["otter/adventure"]["sha256"] = hashlib.sha256(
            self.files[self.manifest["packs"]["otter/adventure"]["path"]]
        ).hexdigest()
        del self.manifest["previews"]["otter/adult/aurora"]
        (self.root / "manifest.json").write_text(json.dumps(self.manifest))
        with self.assertRaisesRegex(ValueError, "missing its preview"):
            pet_catalog.load_candidate(self.root, 1)

    def test_draft_asset_build_cannot_be_validated_or_packaged_for_release(self):
        draft_manifest = json.loads(json.dumps(self.manifest))
        draft_manifest["status"] = "draft"
        raw = json.dumps(draft_manifest).encode()

        with self.assertRaisesRegex(ValueError, "release-approved"):
            pet_catalog.validate_manifest(raw, self.catalog)

        (self.root / "manifest.json").write_bytes(raw)
        with self.assertRaisesRegex(ValueError, "release-approved"):
            pet_catalog.load_candidate(self.root, 1)

    def test_rejects_zip_slip_and_extra_zip_payload(self):
        archive_path = self.root.parent / "unsafe.zip"
        with zipfile.ZipFile(archive_path, "w") as archive:
            archive.writestr("../outside", b"no")
        with self.assertRaisesRegex(ValueError, "Unsafe ZIP path"):
            pet_catalog.load_candidate(archive_path, 1)

    def test_rollback_keeps_newer_product_ids_as_unlisted_tombstones(self):
        target = json.loads(json.dumps(self.catalog))
        current = json.loads(json.dumps(target))
        current["species"].append({
            "id": "fox", "displayName": "小狐狸", "priceInStars": 150,
            "isListed": True, "movementStyle": "ground",
            "actionLabels": {"greet": "打招呼", "affection": "摸摸", "move": "走走"},
        })
        restored = pet_catalog.merge_rollback(target, current, 9)
        fox = next(item for item in restored["species"] if item["id"] == "fox")
        self.assertFalse(fox["isListed"])
        self.assertEqual(fox["priceInStars"], 150)
        self.assertEqual(restored["generation"], 9)

    def test_rollback_keeps_newer_tombstone_asset_references(self):
        target_manifest = json.loads(json.dumps(self.manifest))
        current_manifest = json.loads(json.dumps(target_manifest))
        descriptor = {
            "path": "previews/fox/adult/adventure.webp",
            "bytes": len(self.image),
            "sha256": hashlib.sha256(self.image).hexdigest(),
            "width": 256,
            "height": 256,
        }
        current_manifest["previews"]["fox/adult/adventure"] = descriptor
        current_path = self.root / "newer-preview.webp"
        current_path.write_bytes(self.image)
        target_files = {item["path"]: self.root / item["path"]
                        for item in target_manifest["previews"].values()}
        current_files = {**target_files, descriptor["path"]: current_path}

        restored, files = pet_catalog.merge_rollback_assets(
            target_manifest,
            target_files,
            current_manifest,
            current_files,
        )

        self.assertIn("fox/adult/adventure", restored["previews"])
        self.assertEqual(files[descriptor["path"]].read_bytes(), self.image)

    def test_soft_unlisting_must_keep_existing_assets(self):
        previous_catalog = json.loads(json.dumps(self.catalog))
        previous_manifest = json.loads(json.dumps(self.manifest))
        next_catalog = json.loads(json.dumps(self.catalog))
        next_manifest = json.loads(json.dumps(self.manifest))
        next_catalog["skins"][1]["isListed"] = False
        del next_manifest["previews"]["otter/adult/aurora"]

        with self.assertRaisesRegex(ValueError, "lost historical assets"):
            pet_catalog.verify_historical_asset_continuity(
                previous_catalog,
                previous_manifest,
                next_catalog,
                next_manifest,
            )

    def test_signed_pointer_binds_generation_and_both_file_hashes(self):
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

        key = Ed25519PrivateKey.from_private_bytes(bytes(range(32)))
        pointer = pet_catalog.sign_pointer(7, b"catalog", b"manifest", key)
        payload = pet_catalog.verify_pointer(pointer, key.public_key())
        self.assertEqual(payload["generation"], 7)
        self.assertEqual(payload["catalogSha256"], hashlib.sha256(b"catalog").hexdigest())
        with self.assertRaisesRegex(ValueError, "signature"):
            envelope = json.loads(pointer)
            signature = envelope["signature"]
            envelope["signature"] = ("A" if signature[0] != "A" else "B") + signature[1:]
            pet_catalog.verify_pointer(json.dumps(envelope).encode(), key.public_key())

    def test_existing_immutable_object_still_receives_cache_metadata(self):
        local = self.root / "existing-object.bin"
        local.write_bytes(b"same immutable bytes")
        calls = []
        with mock.patch.object(pet_catalog.shutil, "which", return_value="ossutil"), \
                mock.patch.object(pet_catalog, "_remote", side_effect=[local.read_bytes(), local.read_bytes()]), \
                mock.patch.object(pet_catalog.subprocess, "run", side_effect=lambda args, **kwargs: calls.append(args)):
            pet_catalog._upload_object(
                {"base": "https://assets.example", "prefix": "poemath/pets", "bucket": "poemath"},
                self.root / "ossutilconfig",
                local,
                "catalog/generations/1/sample.bin",
                "application/octet-stream",
            )

        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][1], "set-meta")
        self.assertIn("--update", calls[0])

    def test_pointer_is_uploaded_last_and_never_on_immutable_upload_failure(self):
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

        private = Ed25519PrivateKey.from_private_bytes(bytes(range(32)))
        config = {
            "base": "https://assets.example",
            "prefix": "poemath/pets",
            "bucket": "poemath",
            "private": private,
            "public": private.public_key(),
        }
        remote = {}
        uploaded = []
        pointer_url = "https://assets.example/poemath/pets/catalog/pointer.json"

        def upload(_config, _oss_config, local, key, _content_type, *, mutable=False):
            uploaded.append(key)
            if "fail" in key:
                raise RuntimeError("synthetic immutable upload failure")
            remote[f"https://assets.example/poemath/pets/{key}"] = local.read_bytes()

        common_patches = [
            mock.patch.object(pet_catalog, "_environment", return_value=config),
            mock.patch.object(pet_catalog, "active_generation", return_value=(0, None, None, None)),
            mock.patch.object(pet_catalog, "verify_continuity"),
            mock.patch.object(pet_catalog, "verify_historical_asset_continuity"),
            mock.patch.object(pet_catalog, "_oss_config", return_value=self.root / "oss-config"),
            mock.patch.object(pet_catalog, "_remote", side_effect=lambda url, _maximum: remote.get(url)),
            mock.patch.object(pet_catalog, "_upload_object", side_effect=upload),
        ]
        with common_patches[0], common_patches[1], common_patches[2], common_patches[3], \
                common_patches[4], common_patches[5], common_patches[6]:
            pet_catalog.publish(self.root)

        self.assertEqual(uploaded[-1], "catalog/pointer.json")
        self.assertGreater(len(uploaded), 3)

        uploaded.clear()

        def fail_first(_config, _oss_config, _local, key, _content_type, *, mutable=False):
            uploaded.append(key)
            raise RuntimeError("synthetic immutable upload failure")

        with mock.patch.object(pet_catalog, "_environment", return_value=config), \
                mock.patch.object(pet_catalog, "active_generation", return_value=(0, None, None, None)), \
                mock.patch.object(pet_catalog, "verify_continuity"), \
                mock.patch.object(pet_catalog, "verify_historical_asset_continuity"), \
                mock.patch.object(pet_catalog, "_oss_config", return_value=self.root / "oss-config"), \
                mock.patch.object(pet_catalog, "_remote", side_effect=lambda url, _maximum: None), \
                mock.patch.object(pet_catalog, "_upload_object", side_effect=fail_first):
            with self.assertRaisesRegex(RuntimeError, "synthetic immutable"):
                pet_catalog.publish(self.root)

        self.assertNotIn("catalog/pointer.json", uploaded)

    def test_readback_failure_never_uploads_the_active_pointer(self):
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

        private = Ed25519PrivateKey.from_private_bytes(bytes(range(32)))
        config = {
            "base": "https://assets.example",
            "prefix": "poemath/pets",
            "bucket": "poemath",
            "private": private,
            "public": private.public_key(),
        }
        remote = {}
        uploaded = []

        def upload(_config, _oss_config, local, key, _content_type, *, mutable=False):
            uploaded.append(key)
            remote[f"https://assets.example/poemath/pets/{key}"] = local.read_bytes()

        def read_remote(url, _maximum):
            if url.endswith("/catalog/generations/1/catalog.json"):
                return b"read-back mismatch"
            return remote.get(url)

        with mock.patch.object(pet_catalog, "_environment", return_value=config), \
                mock.patch.object(pet_catalog, "active_generation", return_value=(0, None, None, None)), \
                mock.patch.object(pet_catalog, "verify_continuity"), \
                mock.patch.object(pet_catalog, "verify_historical_asset_continuity"), \
                mock.patch.object(pet_catalog, "_oss_config", return_value=self.root / "oss-config"), \
                mock.patch.object(pet_catalog, "_remote", side_effect=read_remote), \
                mock.patch.object(pet_catalog, "_upload_object", side_effect=upload):
            with self.assertRaisesRegex(ValueError, "Catalog read-back failed"):
                pet_catalog.publish(self.root)

        self.assertTrue(uploaded)
        self.assertNotIn("catalog/pointer.json", uploaded)

    def test_signing_failure_happens_before_any_oss_upload(self):
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

        private = Ed25519PrivateKey.from_private_bytes(bytes(range(32)))
        config = {
            "base": "https://assets.example",
            "prefix": "poemath/pets",
            "bucket": "poemath",
            "private": private,
            "public": private.public_key(),
        }
        with mock.patch.object(pet_catalog, "_environment", return_value=config), \
                mock.patch.object(pet_catalog, "active_generation", return_value=(0, None, None, None)), \
                mock.patch.object(pet_catalog, "verify_continuity"), \
                mock.patch.object(pet_catalog, "verify_historical_asset_continuity"), \
                mock.patch.object(pet_catalog, "sign_pointer", side_effect=ValueError("synthetic signing failure")), \
                mock.patch.object(pet_catalog, "_upload_object") as upload:
            with self.assertRaisesRegex(ValueError, "synthetic signing failure"):
                pet_catalog.publish(self.root)

        upload.assert_not_called()


if __name__ == "__main__":
    unittest.main()
