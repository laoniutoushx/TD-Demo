import hashlib
import json
import struct
import unittest
from subprocess import TimeoutExpired
from unittest.mock import patch

from pathlib import Path
from tempfile import TemporaryDirectory

from check_m4_content import STALE_TARGET, excluded_dependencies, runtime_inputs, pose_violations, uid_violations, model_changes, fingerprint_assets, asset_changes

from run_m4_campaign import (capture_profile, evaluate, main, native_failures, verify_export, ROSTERS, REGULAR,
                             EXTREME, world_coverage, parity_failures)
from export_m4_windows import sha256, restore_terrain_cache
from run_m4_round import commands, joint_passed, gates, eligible, proof_references
from m4_pack import verify_pack
from m4_trace import WORLD_ABI, compare_state_proofs, compare_campaign_proofs
from run_pressure import pair_differences, strike_failures, joint_profile_flags, joint_profile_failures


def joint_fixture(profile="candidate"):
    data = {}
    for mode in ("move", "combat", "fullscreen-skill"):
        for clock in ("free", "single-step"):
            name = f"scale-{mode}-1000-{clock}-joint"
            pairs = [dict(pair=i, order=order, comparable=True)
                     for i, order in enumerate(("AB", "BA", "AB"), 1)]
            data[name] = dict(release_passed=True, pairs=pairs, profile=profile)
            if mode == "fullscreen-skill":
                data[name + "-repeat"] = dict(valid=True, phase3_passed=True)
    return data


class ResourceGate(unittest.TestCase):
    def test_contracts_before_export(self):
        stages = dict(commands(Path("candidate")))
        self.assertEqual(list(stages)[:2], ["contracts", "export"])
        self.assertEqual(stages["contracts"][0], "run_m4_contracts.py")

    def test_pool_evidence_is_required(self):
        flags = ["--unit-pool"]
        report = dict(movement_pool_growths=0, vital_pool_growths=0,
                      visual_roster_growths=0, roster_growths=0, control_pool_growths=0, cleanup_pool_growths=0, movement_row_delta=0,
                      workload={"unit_rig_reuses": 1})
        self.assertFalse(native_failures(report, flags))
        spatial_flags = flags + ["--native-spatial"]
        spatial = dict(report, native_classes=["TDSpatialQuery"])
        self.assertTrue(native_failures(spatial, spatial_flags))
        self.assertFalse(native_failures(dict(spatial, spatial_pool_growths=0), spatial_flags))
        self.assertTrue(native_failures(dict(spatial, spatial_pool_growths=1), spatial_flags))
        for key in report:
            missing = report.copy()
            del missing[key]
            self.assertTrue(native_failures(missing, flags), key)
            if key != "workload":
                self.assertTrue(native_failures(dict(report, **{key: 1}), flags), key)
        self.assertTrue(native_failures(dict(report, workload={"unit_rig_reuses": 0}), flags))

    def test_terrain_restore(self):
        with TemporaryDirectory() as directory:
            path = Path(directory) / "uid_cache.bin"
            existing = b"res://tower.tres"
            raw = struct.pack("<IQI", 1, 42, len(existing)) + existing
            path.write_bytes(raw)
            key = "res://terrain/data.hterrain"
            self.assertEqual(restore_terrain_cache(path, {key: "87"}), [key])
            repaired = path.read_bytes()
            self.assertEqual(repaired, struct.pack("<I", 2) + raw[4:] +
                             struct.pack("<QI", 87, len(key)) + key.encode())
            self.assertEqual(restore_terrain_cache(path, {key: 87}), [])
            with self.assertRaises(ValueError):
                restore_terrain_cache(path, {key: 42})
            self.assertEqual(repaired, path.read_bytes())

    def test_joint_requires_all_pairs_and_repeats(self):
        data = joint_fixture()
        self.assertTrue(joint_passed(data))
        self.assertFalse(joint_passed(data, "default"))
        name = "scale-fullscreen-skill-1000-free-joint-repeat"
        repeat = data.pop(name)
        self.assertFalse(joint_passed(data))
        data[name] = dict(repeat, phase3_passed=False)
        self.assertFalse(joint_passed(data))
        data[name] = repeat
        data["scale-move-1000-free-joint"]["pairs"].pop()
        self.assertFalse(joint_passed(data))

    def test_opt_in_production_is_distinct_from_shipped_default(self):
        self.assertEqual(capture_profile(["--", "--m4-tick-trace"]), "default")
        self.assertEqual(capture_profile(["--", "--combat-profile=production"]), "production")
        self.assertEqual(capture_profile(["--combat-profile=manual"]), "diagnostic")

    def test_production_reaches_contracts_and_joint_B(self):
        full = dict(commands(Path("out"), True, dict(regular="left", extreme="right")))
        self.assertIn("--production", full["contracts"])
        for args in full.values():
            self.assertNotIn("--combat-profile=candidate", args)
            self.assertNotIn("--m4-candidate", args)
        self.assertEqual(full["joint"][full["joint"].index("--m4-profile") + 1], "default")
        fields = joint_profile_flags(("--enemy-count=1000",), "default")
        self.assertNotIn("--movement-kernel", fields)
        self.assertFalse(any(f.startswith("--combat-profile=") for f in fields))
        self.assertIn("--combat-profile=candidate", joint_profile_flags((), "candidate"))
        policy = dict(abi=WORLD_ABI, profile="default", native_failure="")
        sample = dict(pressure=dict(runtime=policy, physics_hz=60, configured_enemies=1000,
                                    phase2_variants=dict(native_vat_peak=904)))
        self.assertFalse(joint_profile_failures(sample, "default", "scale-move"))
        self.assertTrue(joint_profile_failures(sample, "candidate", "scale-move"))
        self.assertTrue(joint_profile_failures(sample, "default", "scale-fullscreen-skill"))

    def test_frozen_proof_references(self):
        files = {f".godot/{label}/arbitrary.bin{suffix}": "sha"
                 for label in ("regular", "extreme") for suffix in (".events", ".events.jsonl", ".proof")}
        refs = proof_references(files)
        self.assertEqual(refs["regular"].name, "arbitrary.bin")
        files[".godot/regular/second.bin.proof"] = "sha"
        with self.assertRaisesRegex(ValueError, "unique"):
            proof_references(files)
        self.assertEqual(refs, proof_references(files, refs["regular"]))
        del files[".godot/extreme/arbitrary.bin.events"]
        with self.assertRaisesRegex(ValueError, "Missing frozen"):
            proof_references(files, refs["regular"])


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
                           scenario=EXTREME, roster=ROSTERS[EXTREME], refill_limit=64, seed=20260401,
                           tower_activity=[dict(tower=name, actions={"scheduled": 1}) for name in list(ROSTERS[EXTREME]) * 3],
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

    def test_tiers_are_independent(self):
        plan = dict(commands(Path("candidate"), references=dict(regular="a", extreme="b")))
        results = {name: {"passed": not name.startswith("extreme-")} for name in plan}
        self.assertFalse(eligible("extreme-development-soak", results))
        self.assertTrue(eligible("regular-development-soak", results))
        joint = joint_fixture()
        self.assertEqual(gates(results, joint), dict(motion=True, campaign=True, regular=True, extreme=False,
                                                  lightning=True, content_ready=True, all_tiers=False))
        results["regular-parity"]["passed"] = False
        self.assertFalse(gates(results, joint)["content_ready"])
        results["regular-parity"]["passed"] = True
        del joint["scale-fullscreen-skill-1000-free-joint-repeat"]
        self.assertFalse(gates(results, joint)["content_ready"])
        self.assertTrue(gates(results, joint)["motion"])
        joint = joint_fixture()
        results["regular-development-soak"]["passed"] = False
        self.assertFalse(gates(results, joint)["content_ready"])
        self.assertTrue(gates(results, joint)["motion"])
        results["story2-release"]["passed"] = False
        self.assertFalse(gates(results, joint)["campaign"])
        for name, args in commands(Path("default"), production=True):
            if name.startswith(("regular-", "extreme-", "story")):
                self.assertNotIn("--combat-profile=candidate", args)

    def test_duplicate_ledger_fields(self):
        from run_m4_campaign import unique_report_fields
        with self.assertRaises(ValueError):
            json.loads('{"parts":{"hits":{"native":3,"native":4}}}', object_pairs_hook=unique_report_fields)

    def test_world_coverage_excludes_warmup_and_rejects_partial_migration(self):
        roster = dict(members=1000, actors_live=100, handles_live=900, actor_admissions=200,
                      ordinary_actor_admissions=0, actor_retirements=100, handle_admissions=1500,
                      handle_retirements=600)
        proxies = dict(created=500, parked=0, same_life_reuses=0, acquire_reasons={"radius": 500}, released=480, active=20, nodes=30, held_by_script=10,
                       released_vat=100, observed_vat=30, weak_vat=80,
                       pending={"vat": 6, "grace": 2, "queued": 1, "unknown": 0, "other": 1},
                       vat_observers={"combat_reference": 30}, other_children={"VFX": 1},
                       owners={"no_script_state": 10, "target/slow": 10, "scope/area": 15},
                       retained=0, retained_owners={}, orphan_control_targets=0,
                       peak_active=20, peak_nodes=30)
        before = dict(live=1000, node_free=900, ordinary=900, spawned=1700, retired=700, reused=200,
                      roster=roster, proxies=proxies, fallback_counts={"actor_hooks": 200},
                      free_rows=500, slot_count=1500, script_hits=10, rejected=0,
                      hits=1000, kills=400, leases=100, expirations=30, growths=2, fallbacks=0)
        after = dict(before, spawned=2200, retired=1200, reused=700, hits=8000, kills=900, leases=2200,
                     roster=dict(roster, actor_admissions=210, actor_retirements=110,
                                 handle_admissions=1990, handle_retirements=1090),
                     proxies=dict(proxies, created=610, acquire_reasons={"radius": 550, "terminal": 60}, released=590, released_vat=120, peak_active=105, peak_nodes=120,
                                  observed_vat=36, vat_observers={"combat_reference": 32, "scope/legacy": 4},
                                  retained=8, retained_owners={"target/slow": 5, "scope/area": 8}),
                     fallback_counts={"actor_hooks": 208, "special_tick": 2},
                     expirations=1330)
        report = dict(self.report, world_start=before, world=after, native_classes=["TDCombatWorld"],
                      initial_live=1000, live=1000, runtime=dict(profile="default", abi=WORLD_ABI, native_failure=""))
        flags = ["--", "--m4-tick-trace"]
        self.assertTrue(world_coverage(report)["failures"])
        parts = dict(hits=dict(native=7000, elite=0, boss=0, proxy=0),
                     kills=dict(native=500, elite=0, boss=0),
                     expirations=dict(numeric=1300, actor=0, alias=0, control=0,
                                      script=0, retired_during_expiry=0, retained_slot=0))
        report["combat_coverage"] = dict(version=1, pending=0, parts=parts)
        for hits in (dict(parts["hits"], ordinary_actor=0), dict(parts["hits"], elite=-1),
                     dict(parts["hits"], elite=True), dict(parts["hits"], native=6999, elite=1),
                     dict(parts["hits"], boss=1), dict(native=7000)):
            broken = dict(report, combat_coverage=dict(report["combat_coverage"], parts=dict(parts, hits=hits)))
            self.assertTrue(world_coverage(broken)["failures"])
        self.assertFalse(native_failures(report, flags))
        coverage = world_coverage(report)
        self.assertEqual(coverage["delta"]["hits"], 7000)
        self.assertEqual(coverage["roster"]["handle_admissions"], 490)
        self.assertEqual(coverage["proxies"]["created"], 110)
        self.assertEqual(coverage["proxies"]["acquire_reasons"], {"radius": 50, "terminal": 60})
        self.assertEqual(coverage["proxies"]["peak_nodes"], 120)
        self.assertEqual(coverage["proxies"]["released_vat"], 20)
        self.assertEqual(coverage["proxies"]["pending"]["grace"], 2)
        self.assertEqual(coverage["proxies"]["vat_observers"], {"combat_reference": 2, "scope/legacy": 4})
        self.assertEqual(coverage["proxies"]["retained_owners_top_groups"], {"target/slow": 5})
        self.assertEqual(coverage["proxies"]["retained_owners"], {"scope/area": 8})
        self.assertTrue(native_failures(dict(report, world=dict(after, proxies=dict(
            after["proxies"], orphan_control_targets=1))), flags))
        self.assertTrue(native_failures(dict(report, world=dict(after, proxies=dict(
            after["proxies"], pending=dict(proxies["pending"], grace=1, unknown=1)))), flags))
        self.assertEqual(coverage["freelist"], dict(slots=1500, free=500, reused=500, new_rows=0))
        self.assertEqual(coverage["fallback_counts"], {"actor_hooks": 8, "special_tick": 2})
        self.assertEqual(coverage["native_hit_fraction"], 1.0)
        self.assertEqual(coverage["handle_admission_fraction"], 0.98)
        story = dict(world=dict(after, script_hits=0), battle_kills=901,
                     combat_coverage=dict(version=1, pending=0, parts=dict(kills=dict(native=900, elite=0, boss=1))))
        self.assertFalse(world_coverage(story, story=True)["failures"])
        self.assertTrue(native_failures(dict(report, runtime=dict(report["runtime"], abi=WORLD_ABI - 1)), flags))
        self.assertTrue(native_failures(report, ["--combat-profile=candidate"]))
        for key in before:
            broken = after.copy()
            del broken[key]
            self.assertTrue(native_failures(dict(report, world=broken), flags), key)
        for key, value in dict(spawned=1200, retired=900, hits=8001, kills=899, ordinary=-1,
                               node_free=1, reused=200, leases=100, expirations=1300,
                               free_rows=501, slot_count=1499, script_hits=11, rejected=1,
                               roster=dict(after["roster"], ordinary_actor_admissions=1),
                               proxies=dict(after["proxies"], peak_nodes=20),
                               fallback_counts={"actor_hooks": 199},
                               growths=3, fallbacks=1, live=True).items():
            self.assertTrue(native_failures(dict(report, world=dict(after, **{key: value})), flags), key)
        for section in ("roster", "proxies"):
            broken = {**after, section: {**after[section]}}
            broken[section]["handle_retirements" if section == "roster" else "released"] += 1
            self.assertTrue(native_failures(dict(report, world=broken), flags))

    def test_fixed_parity_never_certifies_a_short_or_different_replay(self):
        report = dict(self.report, ticks=600, display="headless", runtime=dict(profile="candidate", abi=WORLD_ABI,
                                                                                 native_failure=""))
        trace = dict(parity=dict(passed=True), physics=dict(ticks=600), ticks=600)
        self.assertFalse(parity_failures(report, trace, EXTREME, "candidate"))
        self.assertTrue(parity_failures(report, trace, REGULAR, "candidate"))
        self.assertTrue(parity_failures(report, trace, EXTREME, "default"))
        self.assertTrue(parity_failures(dict(report, ticks=1), trace, EXTREME, "candidate"))
        self.assertTrue(parity_failures(report, dict(trace, parity={}), EXTREME, "candidate"))

    def test_ordered_events_cannot_be_replaced_by_equal_counts(self):
        with TemporaryDirectory() as folder:
            a, b = Path(folder) / "previous", Path(folder) / "current"
            for base in (a, b):
                for ext in (".proof", ".events"):
                    Path(str(base) + ext).write_bytes(b"a" * 64)
                Path(str(base) + ".events.jsonl").write_text('[]\n[["hit",1],["hit",2]]\n')
            self.assertTrue(compare_campaign_proofs(a, b, 2)["passed"])
            Path(str(b) + ".events.jsonl").write_text('[]\n[["hit",2],["hit",1]]\n')
            report = compare_campaign_proofs(a, b, 2)
            self.assertFalse(report["passed"])
            self.assertEqual(report["first_event_fields"]["tick"], 2)
            Path(str(a) + ".events").write_bytes(b"b")
            with self.assertRaises(ValueError):
                compare_campaign_proofs(a, b, 2)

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
        vitals = dict(native_classes=["TDCombatWorld"], vitals_expected=1000, native_vitals=999)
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

    def test_regular_is_a_separate_workload(self):
        regular = dict(self.report, scenario=REGULAR, roster=ROSTERS[REGULAR], tower_types=6, refill_limit=8,
                       tower_activity=[dict(tower=name, actions={"scheduled": 1}) for name in list(ROSTERS[REGULAR]) * 5])
        regular["workload"].update(splash_queries=8, splash_candidates=820, area_entries=45)
        self.assertFalse(evaluate(regular, self.trace, True, True, REGULAR))
        self.assertTrue(evaluate(regular, self.trace, True, True, EXTREME))
        self.assertTrue(evaluate(dict(regular, roster={"one": 30}), self.trace, True, True, REGULAR))
        regular["workload"]["splash_queries"] = 0
        self.assertTrue(evaluate(regular, self.trace, True, True, REGULAR))


if __name__ == "__main__":
    unittest.main()
