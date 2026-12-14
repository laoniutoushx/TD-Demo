"""Static combat content inventory checks. No renderer or Godot required."""
import tempfile
import unittest
from pathlib import Path

from check_m4_content import spec_violations


class SpecGate(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.root = Path(d.name)
        self.effects = self.root / "System/combat/effects"
        self.effects.mkdir(parents=True)
        (self.effects / "basic.gd").touch()
        self.basic = "res://System/combat/effects/basic.gd"
        self.specs = dict(schema=1, enemies=1, buffs=1, groups=1, modifiers=1,
                          effect_families={self.basic: "hit"}, effect_instances={self.basic: 1},
                          script_buffs=["legacy"], legacy_shields=["legacy"])

    def errors(self):
        return spec_violations(self.root, {"combat_specs": self.specs})

    def test_complete_inventory(self):
        self.assertEqual(self.errors(), [])
        self.specs["groups"] = 0
        self.assertIn("incomplete", self.errors()[0])

    def test_unreferenced_effect_cannot_bypass_registry(self):
        (self.effects / "other").mkdir()
        (self.effects / "other/proposed.gd").touch()
        self.assertEqual(self.errors(), ["res://System/combat/effects/other/proposed.gd missing execution family"])

    def test_invalid_family_stale_path_and_empty_rows(self):
        self.specs["effect_families"][self.basic] = "unknown"
        self.specs["effect_families"]["res://gone.gd"] = "status"
        self.specs["effect_instances"][self.basic] = 0
        self.assertCountEqual(self.errors(), [f"{self.basic} invalid execution family",
                                              "res://gone.gd registered effect missing",
                                              f"{self.basic} unknown or empty effect instance"])

    def test_legacy_shield_stays_script_owned(self):
        self.specs["script_buffs"] = []
        self.assertEqual(self.errors(), ["legacy legacy shield lacks script ownership"])


if __name__ == "__main__":
    unittest.main()
