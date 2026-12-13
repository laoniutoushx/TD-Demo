"""Exercise release decisions without launching the renderer."""

import hashlib
import unittest

from run_pressure import m3_failures


class ReleaseChecks(unittest.TestCase):
    def setUp(self):
        self.pairs = [{"pair": i, "comparable": True} for i in (1, 2, 3)]
        self.sample = {
            "phase3_passed": True,
            "pressure": {"render_p99_ms": 22, "avg_physics_steps": 1.15},
            "steps": {
                "scale": {"event_state_sha256": hashlib.sha256(b"impact").hexdigest()},
                "segments": {
                    "damage_resolution": {"peak": 8},
                    "fullscreen_buff_acquire": {"peak": 8},
                    "control_callbacks": {"peak": 5},
                    "fullscreen_cast": {"peak": 25},
                    "buff_expiry": {"peak": 5},
                    "enemy_simulation": {"mean": 2},
                    "enemy_effects_tick": {"mean": 0.15},
                },
            },
        }

    def failures(self, fullscreen=True):
        return m3_failures(self.pairs, [self.sample] * 3, fullscreen)

    def test_inclusive_limits(self):
        self.assertFalse(self.failures())
        self.assertFalse(self.failures(False))

    def test_control_callbacks_do_not_cover_all_expiration_work(self):
        self.sample["steps"]["segments"]["buff_expiry"]["peak"] = 5.001
        self.assertIn("buff_expiry", self.failures()[0])

    def test_missing_effects_measurement(self):
        del self.sample["steps"]["segments"]["enemy_effects_tick"]
        self.assertTrue(self.failures(False))

    def test_empty_history(self):
        self.sample["steps"]["scale"]["event_state_sha256"] = hashlib.sha256().hexdigest()
        self.assertTrue(self.failures())

    def test_unmatched_pair(self):
        self.pairs[1]["comparable"] = False
        self.assertTrue(self.failures())

    def test_unstable_frames(self):
        self.sample["pressure"]["render_p99_ms"] = 22.01
        self.assertTrue(self.failures())


if __name__ == "__main__":
    unittest.main()
