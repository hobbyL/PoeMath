from __future__ import annotations

import hashlib
import json
from pathlib import Path
import tempfile
import sys
import threading
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from editor_server import Handler, LocalServer, PetWorkbench, WorkbenchError, review_identity_sort_key, safe_identity, strict_json


class PetWorkbenchFixture(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.workbench = PetWorkbench(self.root)
        source = self.workbench.source
        requirements = self.workbench.requirements
        source.parent.mkdir(parents=True, exist_ok=True)
        requirements.write_text('{"schemaVersion":1}', encoding="utf-8")
        source.write_text(json.dumps({"schemaVersion": 1, "identities": {"mouse/egg/base": {}}}), encoding="utf-8")
        source_hash = hashlib.sha256(source.read_bytes()).hexdigest()
        requirements_hash = hashlib.sha256(requirements.read_bytes()).hexdigest()
        self.identity = "mouse/egg/base"
        self.draft = self.workbench.known_draft
        self.draft.mkdir(parents=True)
        manifest = {
            "schemaVersion": 1,
            "version": "fixture",
            "status": "draft",
            "sourceSha256": source_hash,
            "previews": {self.identity: {"path": "previews/mouse/egg/base.webp", "bytes": 1, "sha256": "0" * 64}},
            "packs": {},
        }
        manifest_raw = json.dumps(manifest, separators=(",", ":")).encode()
        (self.draft / "manifest.json").write_bytes(manifest_raw)
        (self.draft / "manifest.sha256").write_text(hashlib.sha256(manifest_raw).hexdigest(), encoding="ascii")
        report = {
            "status": "draft", "sourceSha256": source_hash,
            "requirementsSha256": requirements_hash, "complete": True,
            "identityCount": 1, "packCount": 0, "artApproved": False,
        }
        (self.draft / "report.json").write_text(json.dumps(report), encoding="utf-8")
        self.source_hash = source_hash
        self.requirements_hash = requirements_hash
        self.draft_key = self.workbench._valid_build(self.draft, source_hash, requirements_hash)["key"]

    def tearDown(self):
        self.temp.cleanup()


class IdentityAndApprovalTests(PetWorkbenchFixture):
    def test_review_identity_order_groups_themes_and_orders_each_species_stages(self):
        identities = [
            "mouse/adult/mythic",
            "mouse/adult/adventure",
            "mouse/growing/adventure",
            "mouse/egg/base",
            "mouse/juvenile/adventure",
            "cat/adult/mythic",
            "cat/egg/base",
            "cat/adult/adventure",
            "cat/growing/adventure",
            "cat/juvenile/adventure",
        ]
        self.assertEqual(sorted(identities, key=review_identity_sort_key), [
            "cat/egg/base",
            "mouse/egg/base",
            "cat/juvenile/adventure",
            "cat/growing/adventure",
            "cat/adult/adventure",
            "mouse/juvenile/adventure",
            "mouse/growing/adventure",
            "mouse/adult/adventure",
            "cat/adult/mythic",
            "mouse/adult/mythic",
        ])

    def test_identity_parser_rejects_traversal_and_mismatched_egg_skin(self):
        self.assertEqual(safe_identity("mouse/adult/adventure"), ("mouse", "adult", "adventure"))
        for value in ("../egg/base", "mouse/egg/adventure", "mouse/adult/base", "mouse/unknown/base"):
            with self.subTest(value=value), self.assertRaises(WorkbenchError):
                safe_identity(value)

    def test_json_reader_rejects_duplicate_fields(self):
        with self.assertRaisesRegex(WorkbenchError, "重复字段"):
            strict_json(b'{"sha":"one","sha":"two"}', "fixture")

    def test_approval_requires_all_identities_and_current_sha(self):
        incomplete = {
            "sourceSha256": self.source_hash,
            "draftBuildKey": self.draft_key,
            "reviewer": "审核人",
            "reviewedIdentities": [],
            "confirm": True,
        }
        with self.assertRaisesRegex(WorkbenchError, "全部资源身份"):
            self.workbench.approve(incomplete)

        complete = {**incomplete, "reviewedIdentities": [self.identity]}
        result = self.workbench.approve(complete)
        self.assertTrue(result["valid"])
        self.assertTrue(self.workbench.status()["approval"]["valid"])

        self.workbench.source.write_text(self.workbench.source.read_text() + "\n", encoding="utf-8")
        self.assertFalse(self.workbench.status()["approval"]["valid"])

    def test_approval_requires_explicit_operator_confirmation(self):
        payload = {
            "sourceSha256": self.source_hash,
            "draftBuildKey": self.draft_key,
            "reviewer": "审核人",
            "reviewedIdentities": [self.identity],
            "confirm": False,
        }
        with self.assertRaisesRegex(WorkbenchError, "确认框"):
            self.workbench.approve(payload)

    def test_review_preview_verifies_size_and_sha256(self):
        preview = self.draft / "previews/mouse/egg/base.webp"
        preview.parent.mkdir(parents=True)
        raw = b"preview"
        preview.write_bytes(raw)
        manifest_path = self.draft / "manifest.json"
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        manifest["previews"][self.identity] = {
            "path": "previews/mouse/egg/base.webp",
            "bytes": len(raw),
            "sha256": hashlib.sha256(raw).hexdigest(),
        }
        manifest_raw = json.dumps(manifest, separators=(",", ":")).encode()
        manifest_path.write_bytes(manifest_raw)
        (self.draft / "manifest.sha256").write_text(hashlib.sha256(manifest_raw).hexdigest(), encoding="ascii")

        self.assertEqual(self.workbench.review_file(self.draft_key, self.identity), (raw, "image/webp"))
        preview.write_bytes(b"tamper!")
        with self.assertRaisesRegex(WorkbenchError, "SHA-256"):
            self.workbench.review_file(self.draft_key, self.identity)

    def test_candidate_is_rejected_if_source_changes_during_packaging(self):
        release = self.workbench.work_root / "pet-asset-build"
        release.mkdir(parents=True)
        manifest = json.loads((self.draft / "manifest.json").read_text(encoding="utf-8"))
        manifest["status"] = "release"
        manifest_raw = json.dumps(manifest, separators=(",", ":")).encode()
        (release / "manifest.json").write_bytes(manifest_raw)
        (release / "manifest.sha256").write_text(hashlib.sha256(manifest_raw).hexdigest(), encoding="ascii")
        (release / "report.json").write_text(json.dumps({
            "status": "release", "sourceSha256": self.source_hash,
            "requirementsSha256": self.requirements_hash, "complete": True,
            "identityCount": 1, "packCount": 0, "artApproved": True,
        }), encoding="utf-8")
        _, releases, _, _ = self.workbench._builds(force_hash=True)
        self.workbench.approve({
            "sourceSha256": self.source_hash,
            "draftBuildKey": self.draft_key,
            "reviewer": "审核人",
            "reviewedIdentities": [self.identity],
            "confirm": True,
        })
        job = {"id": "a" * 32, "log": []}

        def fake_command(_job, command):
            if "package" in command:
                Path(command[-1]).write_bytes(b"zip fixture")
                self.workbench.source.write_text(self.workbench.source.read_text(encoding="utf-8") + "\n", encoding="utf-8")

        with patch.object(self.workbench, "_command", side_effect=fake_command):
            with self.assertRaisesRegex(WorkbenchError, "发生变化"):
                self.workbench._package(job, {"buildKey": releases[0]["key"], "catalog": {"schemaVersion": 1}})


class LoopbackHttpTests(PetWorkbenchFixture):
    def setUp(self):
        super().setUp()
        self.server = LocalServer(("127.0.0.1", 0), Handler, self.workbench)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.url = f"http://127.0.0.1:{self.server.server_port}"

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=2)
        super().tearDown()

    def test_status_is_loopback_and_does_not_enable_cross_origin_reads(self):
        with urlopen(f"{self.url}/api/status") as response:
            status = json.loads(response.read())
            self.assertEqual(response.status, 200)
            self.assertNotIn("Access-Control-Allow-Origin", response.headers)
        self.assertEqual(status["source"]["sha256"], self.source_hash)
        self.assertEqual(status["draft"]["key"], self.draft_key)

    def test_review_preview_is_served_through_the_workbench_route(self):
        preview = self.draft / "previews/mouse/egg/base.webp"
        preview.parent.mkdir(parents=True)
        raw = b"preview"
        preview.write_bytes(raw)
        manifest_path = self.draft / "manifest.json"
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        manifest["previews"][self.identity] = {
            "path": "previews/mouse/egg/base.webp",
            "bytes": len(raw),
            "sha256": hashlib.sha256(raw).hexdigest(),
        }
        manifest_raw = json.dumps(manifest, separators=(",", ":")).encode()
        manifest_path.write_bytes(manifest_raw)
        (self.draft / "manifest.sha256").write_text(hashlib.sha256(manifest_raw).hexdigest(), encoding="ascii")

        with urlopen(f"{self.url}/api/review/{self.draft_key}/preview?identity={self.identity}") as response:
            self.assertEqual(response.status, 200)
            self.assertEqual(response.headers.get_content_type(), "image/webp")
            self.assertEqual(response.read(), raw)

    def test_post_rejects_another_site_origin(self):
        request = Request(
            f"{self.url}/api/review/approve",
            data=b"{}",
            headers={"Content-Type": "application/json", "Origin": "http://attacker.example"},
            method="POST",
        )
        with self.assertRaises(HTTPError) as raised:
            urlopen(request)
        self.assertEqual(raised.exception.code, 400)
        self.assertIn("其他网站", raised.exception.read().decode("utf-8"))


if __name__ == "__main__":
    unittest.main()
