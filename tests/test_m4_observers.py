"""Enforce observer write boundaries in gameplay code."""
from pathlib import Path
import re
import unittest


class ObserverWrites(unittest.TestCase):
    def test_mutations_use_observer_api(self):
        root = Path(__file__).resolve().parents[1]
        forbidden = re.compile(
            r'(?:health_changed|hud_state_changed|system_vitals_signal\(\))\.(?:dis)?connect\('
            r'|(?:dis)?connect\(\s*&?["\x27](?:health_changed|hud_state_changed)["\x27]'
            r'|(?:set|remove)_meta\(\s*&?["\x27](?:invulnerable|physical_immune|magic_immune)["\x27]'
            r'|(?:temporary_shields|legacy_evasion_rolls|take_damage_callback_list)'
            r'(?:\.(?:erase|append|clear|remove_at)\(|\[[^\]]+\]\s*[-+*/]?=(?!=))')
        violations = []
        for folder in ("System", "Unit", "Components", "Scripts", "Content"):
            for path in (root / folder).rglob("*.gd"):
                if path.relative_to(root).as_posix() in ("System/combat/unit_runtime.gd", "Scripts/base/BaseUnit.gd"):
                    continue
                for i, line in enumerate(path.read_text(encoding="utf-8-sig").splitlines(), 1):
                    if forbidden.search(line.partition("#")[0]):
                        violations.append(f"{path.relative_to(root)}:{i}")
        self.assertEqual([], violations)
