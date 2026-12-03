import copy
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
import zipfile

from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from build_pet_assets import build, digest, encoded, load_json, validate


class PetAssetBuildTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        # Each cell is visibly different, with transparent white RGB around
        # coloured shapes. Tests check the actual decoded exported pixels.
        image = Image.new("RGBA", (64, 64), (255, 255, 255, 0))
        draw = ImageDraw.Draw(image)
        for i, color in enumerate(((240, 30, 10), (10, 230, 30), (10, 40, 230), (230, 30, 200))):
            x, y = i % 2 * 32, i // 2 * 32
            draw.rectangle((x + 8, y + 8, x + 23, y + 23), fill=(*color, 255))
        image.save(self.root / "original.png")
        sha = digest((self.root / "original.png").read_bytes())
        self.source = {"schemaVersion": 1, "sheets": {}, "identities": {}, "plans": {}}
        self.requirements = {"schemaVersion": 1, "identities": {}}
        for identity in ("mouse/egg/base", "mouse/juvenile/adventure", "mouse/juvenile/playful"):
            key = identity + "/shell"
            self.source["sheets"][key] = {"path": "original.png", "sha256": sha,
                "frameSize": 32, "frameCount": 4, "columns": 2}
            bindings = {}
            for state in (("idle",) if "/egg/" in identity else ("idle", "resting", "sleeping", "sad")):
                plan_key = identity + "/idle/" + state
                frames = [{"sheet": key, "frame": i, "ms": (i + 1) * 70} for i in range(4)]
                self.source["plans"][plan_key] = {"identity": identity, "action": "idle",
                    "fromState": state, "enter": frames[:1], "cycle": frames[1:3], "exit": frames[3:],
                    "endpoint": frames[-1], "endState": state, "cycles": 3, "repeatable": True}
                bindings[state] = plan_key
            self.source["identities"][identity] = {"preview": {"sheet": key, "frame": 2},
                "bindings": {"idle": bindings}}
            self.requirements["identities"][identity] = ["idle"]
        self.source_file = self.root / "source.json"
        self.requirements_file = self.root / "requirements.json"
        self.save()

    def save(self):
        self.source_file.write_bytes(encoded(self.source))
        self.requirements_file.write_bytes(encoded(self.requirements))

    def run_build(self, name="out", **kwargs):
        return build(self.source_file, self.requirements_file, self.root, self.root / name, **kwargs)

    def test_real_export_preserves_frames_timing_alpha_and_shared_base(self):
        report = self.run_build()
        manifest = load_json(self.root / "out/manifest.json")
        self.assertEqual(report["identityCount"], 3)
        self.assertEqual(report["packCount"], 3)
        self.assertEqual(report["maxChunkDecodedBytes"], 1048576)
        self.assertFalse(report["artApproved"])
        self.assertEqual(set(manifest["previews"]), set(self.source["identities"]))
        for identity, preview in manifest["previews"].items():
            data = (self.root / "out" / preview["path"]).read_bytes()
            self.assertEqual(digest(data), preview["sha256"])
            with Image.open(io.BytesIO(data)) as decoded:
                # Frame 2 is blue, not the first cell or the whole source sheet.
                r, g, b, a = decoded.convert("RGBA").getpixel((128, 128))
                self.assertGreater(b, 200)
                self.assertLess(r, 40)
                self.assertEqual(a, 255)
                self.assertEqual(decoded.convert("RGBA").getpixel((0, 0))[3], 0)
        for pack_id, pack in manifest["packs"].items():
            raw = (self.root / "out" / pack["path"]).read_bytes()
            self.assertEqual(digest(raw), pack["sha256"])
            self.assertEqual(len(raw), pack["bytes"])
            with zipfile.ZipFile(io.BytesIO(raw)) as archive:
                data = json.loads(archive.read("pack.json"))
                self.assertEqual(len(archive.infolist()), pack["entryCount"])
                self.assertEqual(sum(f.file_size for f in archive.infolist()), pack["expandedBytes"])
                identity = next(iter(data["identities"]))
                key = f"{identity}/idle/idle"
                self.assertEqual(data["plans"][key], self.source["plans"][key])
                self.assertTrue(all(s.startswith(identity + "/") for s in data["sheets"]))
                if pack_id != "mouse/base":
                    self.assertEqual(pack["dependencies"], ["mouse/base"])
                    self.assertNotIn("mouse/egg/base", data["identities"])
                for sheet in data["sheets"].values():
                    for chunk in sheet["chunks"]:
                        chunk_raw = archive.read(chunk["path"])
                        self.assertEqual(digest(chunk_raw), chunk["sha256"])
                        with Image.open(io.BytesIO(chunk_raw)) as decoded:
                            self.assertEqual(decoded.size, (512, 512))
                            self.assertEqual(decoded.convert("RGBA").getpixel((0, 0))[3], 0)

    def test_reproducible_and_does_not_overwrite_or_edit_source(self):
        before = (self.root / "original.png").read_bytes()
        self.run_build("first")
        self.run_build("second")
        files = [p.relative_to(self.root / "first") for p in (self.root / "first").rglob("*") if p.is_file()]
        for file in files:
            self.assertEqual((self.root / "first" / file).read_bytes(), (self.root / "second" / file).read_bytes())
        with self.assertRaisesRegex(ValueError, "Output exists"):
            self.run_build("first")
        self.assertEqual((self.root / "original.png").read_bytes(), before)

    def test_missing_action_remains_missing_in_draft_and_blocks_release(self):
        self.requirements["identities"]["mouse/juvenile/adventure"].append("yawn")
        self.save()
        result = self.run_build()
        self.assertEqual(result["missingActions"], {"mouse/juvenile/adventure": ["yawn"]})
        with self.assertRaisesRegex(ValueError, "Incomplete actions"):
            self.run_build("release", mode="release", approved_source_sha256=digest(self.source_file.read_bytes()))
        self.assertFalse((self.root / "release").exists())

    def test_release_requires_matching_artwork_approval(self):
        with self.assertRaisesRegex(ValueError, "approval"):
            self.run_build(mode="release", approved_source_sha256="0" * 64)
        report = self.run_build(mode="release", approved_source_sha256=digest(self.source_file.read_bytes()))
        self.assertTrue(report["artApproved"])

    def test_invalid_sources_rejected_before_any_output(self):
        for change, message in (
            (lambda s: s["sheets"]["mouse/egg/base/shell"].update(path="../outside.png"), "Unsafe source"),
            (lambda s: s["sheets"]["mouse/egg/base/shell"].update(sha256="0" * 64), "hash mismatch"),
            (lambda s: s["plans"]["mouse/egg/base/idle/idle"]["enter"][0].update(frame=9), "frame index"),
            (lambda s: s["plans"]["mouse/egg/base/idle/idle"]["enter"][0].update(ms=0), "frame duration"),
            (lambda s: s["plans"]["mouse/egg/base/idle/idle"]["enter"][0].update(sheet="mouse/juvenile/playful/shell"), "Mixed identity"),
        ):
            with self.subTest(message=message):
                source = copy.deepcopy(self.source)
                change(source)
                with self.assertRaisesRegex(ValueError, message):
                    validate(source, self.requirements, self.root)
        self.assertFalse((self.root / "out").exists())

    def test_bad_dimensions_and_budget_leave_no_partial_pack(self):
        self.source["sheets"]["mouse/egg/base/shell"]["frameSize"] = 16
        self.save()
        with self.assertRaisesRegex(ValueError, "dimensions"):
            self.run_build()
        self.assertFalse((self.root / "out").exists())
        self.assertFalse(list(self.root.glob(".out-*")))
        self.source["sheets"]["mouse/egg/base/shell"]["frameSize"] = 32
        self.save()
        with self.assertRaisesRegex(ValueError, "budget"):
            self.run_build(max_pack_bytes=1024)
        self.assertFalse((self.root / "out").exists())

    def test_cracked_shell_cannot_satisfy_hatching(self):
        identity = "mouse/egg/base"
        self.source["identities"][identity]["bindings"]["hatch"] = {"idle": identity + "/idle/idle"}
        self.source["plans"][identity + "/idle/idle"]["endState"] = "crackedPreview"
        with self.assertRaisesRegex(ValueError, "not complete hatching"):
            validate(self.source, self.requirements, self.root)

    def test_duplicate_json_keys_cannot_hide_a_missing_entry(self):
        self.source_file.write_text('{"schemaVersion":1,"schemaVersion":2}')
        with self.assertRaisesRegex(ValueError, "Duplicate JSON key"):
            load_json(self.source_file)


if __name__ == "__main__":
    unittest.main()
