import hashlib
import json
import struct
import unittest
from subprocess import TimeoutExpired
from unittest.mock import patch

from pathlib import Path
from tempfile import TemporaryDirectory

from check_m4_content import STALE_TARGET, excluded_dependencies, runtime_inputs, pose_violations, uid_violations, model_changes, fingerprint_assets, asset_changes

from run_m4_campaign import evaluate, main, native_failures, verify_export
from export_m4_windows import sha256
from m4_pack import verify_pack
from m4_trace import compare_state_proofs
from run_pressure import pair_differences, strike_failures


class ResourceGate(unittest.TestCase):
    def test_indirect_runtime_inputs(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            initial = {"project.godot", "Main.tscn", "System/combat/buff_service.gd",
                       "native/flight_step/hud_geometry.hpp", "native/flight_step/SConstruct",
                       "addons/visual/material.gdshader"}
            for name in initial | {"tests/probe.gd", ".godot/artifact.gd"}:
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"v1")
            self.assertEqual(runtime_inputs(root), sorted("res://" + n for n in initial))
            before, errors = fingerprint_assets(root, runtime_inputs(root))
            self.assertFalse(errors)
            (root / "System/combat/buff_service.gd").write_bytes(b"v2")
            after, errors = fingerprint_assets(root, runtime_inputs(root))
            self.assertFalse(errors)
            self.assertEqual(asset_changes(dict(sha256=before), dict(sha256=after)),
                             {"res://System/combat/buff_service.gd": "changed"})

    def test_excluded_indirect_dependency(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "export_presets.cfg").write_text(
                '[preset.0]\nname="Windows Desktop"\nexclude_filter="docs/*,asset_lab/*"\n'
                '[preset.1]\nname="Other"\nexclude_filter="render_v10/*"\n', "utf8")
            tree = "res://asset_lab/styles/tree_2_style_0.tscn"
            self.assertEqual(excluded_dependencies(root, [tree, "res://render_v10/scenery_layout.tscn"]), [tree])

    def test_dependency_inventory(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            texture = root / "A.png"
            texture.write_bytes(b"1234")
            (root / "A.png.import").write_bytes(b"import")
            paths = ["res://A.png"]
            before, errors = fingerprint_assets(root, paths)
            self.assertEqual(errors, [])
            self.assertEqual(set(before), {"res://A.png", "res://A.png.import"})
            texture.write_bytes(b"4321")
            (root / "A.png.import").unlink()
            (root / "A.png.uid").write_bytes(b"uid")
            after, errors = fingerprint_assets(root, paths)
            self.assertEqual(errors, [])
            self.assertEqual(asset_changes(dict(sha256=before), dict(sha256=after)), {
                "res://A.png": "changed", "res://A.png.import": "removed", "res://A.png.uid": "added"})
            invalid = ["res://a.png", "res://../A.png", "res://C:/A.png", "missing"]
            self.assertEqual(fingerprint_assets(root, invalid), ({}, invalid))

    def test_model_inventory(self):
        old = dict(passed=True, models={"unit": {"triangles": 4}, "boss": {}})
        self.assertEqual(model_changes(old, old), {})
        new = dict(models={"unit": {"triangles": 8}, "minion": {}})
        self.assertEqual(model_changes(old, new), {
            "unit": {"triangles": {"before": 4, "after": 8}}, "boss": "removed", "minion": "added"})
        with self.assertRaises(ValueError):
            model_changes(dict(old, negative_test=True), new)

    def test_uid_fallback(self):
        warning = "WARNING: invalid UID: uid://abc - using text path instead: res://model.glb"
        with TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "model.glb"
            source.touch()
            metadata = root / "model.glb.import"
            metadata.write_text('[remap]\nuid="uid://abc"\n')
            self.assertEqual(uid_violations(root, [warning]), [])
            metadata.write_text('[remap]\nuid="uid://def"\n')
            self.assertEqual(uid_violations(root, [warning]), [warning])
            metadata.write_text('[remap]\nuid="uid://abc"\n')
            source.unlink()
            self.assertEqual(uid_violations(root, [warning]), [warning])


class CampaignGate(unittest.TestCase):
    def setUp(self):
        self.report = dict(reason="finished", trace_error=0, release=True, display="windows",
                           renderer="forward_plus", quality="high", size="(1920, 1080)", vsync=False,
                           physics_hz=60, arch="x86_64", adapter="NVIDIA GeForce RTX 3060", target=1000,
                           towers=30, tower_types=10, ticks=36000, kills=500, peak_leases=1200,
                           selection_updates=600, reinforcements=500, wave=29, start_wave=11,
                           workload=dict(damaging_hits=7000, skill_releases=80, buff_expirations=1300,
                                         skill_area_queries=300, skill_area_candidates=80000, completed_attacks=1700))
        self.trace = dict(work_totals=dict(damaging_hits=7000, skill_area_queries=300, skill_area_candidates=80000,
                                           buff_expirations=1300, kills=500, reinforcements=500),
                          live_in_band_fraction=0.96, timing_failures=[], frame_peaks=dict(
            draws=250, gpu_ms=6.5, hits=1500, area_queries=3, area_candidates=5000,
            expirations=1000, reinforcements=61, kills=58))

    def test_lightning_pair_work(self):
        def record():
            return dict(pressure=dict(configured_enemies=1000, workload=dict(damaging_hits=1000)),
                        steps=dict(scale=dict(event_state_sha256="same",
                               staggered_vfx=dict(all_cues_played=True, enqueued_total=1000,
                                                  started_total=1000, post_drain_queue_depth=0))))
        records = {"A": record(), "B": record()}
        b = records["B"]
        b["pressure"]["workload"].update(damage_batch_flushes=98, staggered_cues_started=998)
        self.assertEqual(pair_differences("scale-fullscreen-skill", records), [])
        b["pressure"]["workload"]["damaging_hits"] = 999
        self.assertIn("workload", pair_differences("scale-fullscreen-skill", records))
        b["steps"]["scale"]["staggered_vfx"]["started_total"] = 999
        self.assertIn("B did not play all configured strikes", pair_differences("scale-fullscreen-skill", records))
        b["steps"]["scale"]["event_state_sha256"] = "different"
        self.assertIn("event_state_sha256", pair_differences("scale-fullscreen-skill", records))

    def test_state_proof_boundary(self):
        with TemporaryDirectory() as directory:
            left, right = Path(directory) / "left", Path(directory) / "right"
            left.write_bytes(b"a" * 96)
            right.write_bytes(b"a" * 96)
            self.assertIsNone(compare_state_proofs(left, right, 3))
            right.write_bytes(b"a" * 32 + b"b" + b"a" * 63)
            self.assertEqual(compare_state_proofs(left, right, 3), 2)
            right.write_bytes(b"a" * 95)
            with self.assertRaises(ValueError):
                compare_state_proofs(left, right, 3)

    def test_full_strike_playback(self):
        flags = ["--stream-strikes", "--stream-strike-contacts", "--repeat-interval=120"]
        visual = dict(enqueued_total=4000, started_total=4000, recycled_total=4000,
                      max_per_frame=12, stream_bursts=12000, stream_particles=264000,
                      end_queue_depth=1500, post_drain_queue_depth=0)
        pressure = dict(configured_enemies=1000)
        self.assertFalse(strike_failures(visual, pressure, flags))
        for key in visual.keys() - {"end_queue_depth"}:
            with self.subTest(field=key):
                self.assertTrue(strike_failures(dict(visual, **{key: visual[key] + 1}), pressure, flags))

    def test_recovery_terrain_mapping(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            inventory, pack = root / "inventory.json", root / "test.pck"
            terrain = "res://assets/data.hterrain"
            mapping = {terrain: "8980678274887184241"}
            data = dict(passed=True, dependencies=[terrain], runtime_inputs=[], terrain_uids=mapping)
            inventory.write_text(json.dumps(data))
            table = bytearray(struct.pack("<I", 2))
            blob = bytearray()
            for name, payload in ((terrain[6:].encode(), b"terrain"), (b".godot/uid_cache.bin", bytes(4))):
                table.extend(struct.pack("<I", len(name)) + name)
                table.extend(struct.pack("<QQ16sI", len(blob), len(payload), hashlib.md5(payload).digest(), 0))
                blob.extend(payload)
            pack.write_bytes(struct.pack("<4s5IQQ", b"GDPC", 4, 4, 7, 2, 2, 40, 40 + len(blob)) + blob + table)
            before = pack.read_bytes()
            with self.assertRaisesRegex(ValueError, "missing terrain UID"):
                verify_pack(pack, inventory)
            self.assertEqual(before, pack.read_bytes())
            self.assertFalse(verify_pack(pack, inventory, build_recovery=True)["missing"])
            after = pack.read_bytes()
            self.assertEqual(after[40:40 + len(blob)], blob)
            verify_pack(pack, inventory, build_recovery=True)
            self.assertEqual(after, pack.read_bytes())
            mapping[terrain] = "10"
            inventory.write_text(json.dumps(data))
            with self.assertRaisesRegex(ValueError, "conflicting"):
                verify_pack(pack, inventory, build_recovery=True)
            self.assertEqual(after, pack.read_bytes())

    def test_export_evidence(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            game = root / "game"
            (game / "native-flight").mkdir(parents=True)
            console = game / "TD-Demo.console.exe"
            manifest = root / "manifest.json"
            self.assertTrue(verify_export(console)[1])
            hashes = {}
            for name in (console.name, "TD-Demo.exe", "TD-Demo.pck",
                         "native-flight/flight_step.dll", "native-flight/flight_step.gdextension"):
                payload = b"v1"
                if name.endswith(".pck"):
                    uri = b"item.remap"
                    remap = b'path="res://item.res"'
                    header = struct.pack("<4s5IQQ", b"GDPC", 4, 4, 7, 2, 2, 40, 42 + len(remap))
                    payload = (header + remap + b"v1" + struct.pack("<II", 2, len(uri)) + uri
                               + struct.pack("<QQ16sII", 0, len(remap), b"", 0, 8)
                               + b"item.res" + struct.pack("<QQ16sI", len(remap), 2, b"", 0))
                (game / name).write_bytes(payload)
                hashes[name] = sha256(game / name)
            inventory = root / "content" / "inventory.json"
            inventory.parent.mkdir()
            inventory.write_text(json.dumps(dict(passed=True, dependencies=["res://item"], runtime_inputs=[])))
            data = dict(sha256=hashes, clean_export=True, export_errors=[], inventory_sha256=sha256(inventory),
                        coverage=dict(entries=2, required=1, missing=[]))
            manifest.write_text(json.dumps(data), encoding="utf8")
            self.assertFalse(verify_export(console)[1])
            original = inventory.read_bytes()
            inventory.write_bytes(original.replace(b"item", b"missing"))
            self.assertIn("invalid Windows pack coverage", verify_export(console)[1])
            inventory.write_bytes(original)
            pck = game / "TD-Demo.pck"
            original_pack = pck.read_bytes()
            for broken in (original_pack.replace(b"res://item.res", b"res://lost.res"), original_pack[:-1]):
                pck.write_bytes(broken)
                hashes[pck.name] = sha256(pck)
                manifest.write_text(json.dumps(data), encoding="utf8")
                self.assertTrue(verify_export(console)[1])
            pck.write_bytes(original_pack)
            hashes[pck.name] = sha256(pck)
            manifest.write_text(json.dumps(dict(data, export_errors=["resource leak"])), encoding="utf8")
            self.assertIn("unclean Windows export", verify_export(console)[1])
            manifest.write_text(json.dumps(data), encoding="utf8")
            (game / "TD-Demo.pck").write_bytes(b"v2")
            self.assertTrue(verify_export(console)[1])
            (game / "TD-Demo.pck").unlink()
            self.assertTrue(verify_export(console)[1])

    def test_native_evidence(self):
        self.assertTrue(native_failures({}, ["--native-bursts"]))
        self.assertFalse(native_failures({"workload": {"native_burst_candidates": 16}}, ["--native-bursts"]))
        self.assertTrue(native_failures({"workload": {"native_magic_hits": 1}}, ["--native-spell"]))
        self.assertFalse(native_failures({"workload": {"native_spell_hits": 1}}, ["--native-spell"]))
        flags = ["--native-corridor", "--native-ranges"]
        self.assertEqual(len(native_failures({}, flags)), 2)
        self.assertFalse(native_failures(dict(native_classes=["TDCorridor"], peaks=dict(native_range_rows=5)), flags))
        vitals = dict(native_classes=["TDCombatVitals"], vitals_expected=1000, native_vitals=999)
        self.assertTrue(native_failures(vitals, ["--native-vitals"]))
        vitals["native_vitals"] = 1000
        self.assertFalse(native_failures(vitals, ["--native-vitals"]))
        timeline = dict(native_classes=["TDBuffTimeline"])
        self.assertTrue(native_failures(timeline, ["--native-buff-timeline"]))
        timeline["native_timeline"] = True
        self.assertFalse(native_failures(timeline, ["--native-buff-timeline"]))

    def test_timeout_writes_failure_report(self):
        with TemporaryDirectory() as folder, patch("sys.argv", ["runner", "--output", folder]), \
                patch("run_m4_campaign.subprocess.run", side_effect=TimeoutExpired("game", 600)), \
                patch("builtins.print"):
            self.assertEqual(main(), 1)
            report = json.loads((Path(folder) / "summary.json").read_text(encoding="utf8"))
            self.assertIn("campaign timeout", report["failures"])
            self.assertFalse(report["release_soak_passed"])

    def test_release_requires_all_evidence(self):
        self.assertEqual(evaluate(self.report, self.trace, True, True), [])
        for change in [dict(release=False), dict(arch="arm64"), dict(ticks=35999), dict(physics_hz=30),
                       dict(reinforcements=0), dict(adapter=""), dict(workload={}), dict(wave=11)]:
            self.assertTrue(evaluate(dict(self.report, **change), self.trace, True, True))
        for change in [dict(work_totals={}), dict(frame_peaks={}), dict(live_in_band_fraction=0.94), dict(timing_failures=["max"])]:
            self.assertTrue(evaluate(self.report, dict(self.trace, **change), True, True))

    def test_pose_lint_covers_buff_services(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            service = root / "System/combat/buff_service.gd"
            service.parent.mkdir(parents=True)
            service.write_text("var pos = (target as Node3D).global_position", encoding="utf8")
            self.assertEqual(len(pose_violations(root)), 1)
            service.write_text("var pos = WorldPose.position_of(target)", encoding="utf8")
            self.assertFalse(pose_violations(root))

    def test_target_pose_lint(self):
        for line in ("enemy.global_position", "(target as Node).add_child(fx)", "target_unit.add_child(fx)", 'u.get(&"global_transform")'):
            self.assertRegex(line, STALE_TARGET)
        for line in ("WorldPose.position_of(enemy)", "WorldPose.attach_visual(target, fx)", "fx.global_position"):
            self.assertNotRegex(line, STALE_TARGET)

    def test_short_run_reports_stalls(self):
        self.trace["timing_failures"] = ["max", "p95", "incomplete_soak"]
        self.assertEqual(evaluate(self.report, self.trace, False, True), ["max", "p95"])
        self.assertIn("incomplete_soak", evaluate(self.report, self.trace, True, True))


if __name__ == "__main__":
    unittest.main()
