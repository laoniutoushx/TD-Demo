"""Guard the cross-language boundaries of the World adapter."""
from pathlib import Path
import re
import unittest

from m4_trace import WORLD_ABI


ROOT = Path(__file__).resolve().parents[1]
NATIVE = ROOT / "native/flight_step"


class CombatProtocol(unittest.TestCase):
    def test_runtime_versions_match(self):
        runtime = (ROOT / "System/combat/combat_runtime.gd").read_text("utf8")
        extension = (NATIVE / "flight_step.cpp").read_text("utf8")
        self.assertIn(f"const ABI := {WORLD_ABI}", runtime)
        self.assertIn(f"runtime_abi() const {{ return {WORLD_ABI};", extension)
        for name in ("TDImpactRefreshRequest", "TDImpactRefreshResult", "TDDamageCommand", "TDDamageSpanRequest", "TDDamageSpanResult", "TDHitVisualBuffer"):
            self.assertIn(f'&"{name}"', runtime)
            self.assertIn(f"register_class<{name}>()", extension)

    def test_no_positional_damage_api(self):
        forbidden = re.compile(r"\b(?:apply_damage_span|apply_damage_batch_(?:packed|curses)|row_state)\b")
        paths = [NATIVE / "combat_bindings.hpp", NATIVE / "combat_world.hpp"]
        paths.extend((ROOT / "System").rglob("*.gd"))
        for path in paths:
            self.assertIsNone(forbidden.search(path.read_text("utf8")), str(path))

    def test_world_owns_one_store(self):
        world = (NATIVE / "combat_world.hpp").read_text("utf8")
        self.assertIn("TDCombatWorld : public RefCounted", world)
        self.assertNotRegex(world, r"\bCombatTable\s+\w+\s*;")
        self.assertNotIn("Ref<TDCombatVitals>", (NATIVE / "strike_span.hpp").read_text("utf8"))

    def test_no_native_script_reflection(self):
        reflection = re.compile(r"->\s*(?:get|set|call|callv|callp|get_indexed|set_indexed)\s*\(")
        for path in NATIVE.rglob("*"):
            relative = path.relative_to(NATIVE)
            if "third_party" in relative.parts or path.suffix not in {".hpp", ".cpp", ".h", ".cc", ".inl"}:
                continue
            sites = reflection.findall(path.read_text("utf8"))
            self.assertFalse(sites, str(relative))

    def test_interleaved_release_limits(self):
        from compare_combat_releases import measure
        samples = {"A": [10, 10, 12], "B": [10.5, 10.5, 12]}
        self.assertTrue(measure(samples, "skills", 10)["passed"])
        self.assertFalse(measure(samples, "skills", 9.9)["passed"])
        samples["B"][0] = 10.6
        self.assertFalse(measure(samples, "skills", 11)["passed"])

    def test_retired_paths(self):
        runtime = (ROOT / "System/combat/combat_runtime.gd").read_text("utf8")
        self.assertNotIn("meteor_trial", runtime)
        self.assertNotIn("--m4-meteor", runtime)
        self.assertNotIn("managed-skill-projectiles", runtime)
        self.assertNotIn("TDCombatVitals", runtime)
        self.assertNotIn("TDCombatVitals", (NATIVE / "flight_step.cpp").read_text("utf8"))
        self.assertNotIn("entt", (NATIVE / "combat_entities.cpp").read_text("utf8").lower())
        self.assertFalse((NATIVE / "third_party/entt/entt.hpp").exists())
