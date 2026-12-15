import unittest

from report_cpu_detail import summarize, validate


class CpuDetailTests(unittest.TestCase):
    def setUp(self):
        self.detail = dict(errors=0, hits={"id|primary|/level/skills": 2}, rows=[
            dict(path=path, us=total, self_us=own, calls=1) for path, total, own in [
                ("/level", 1010, 10), ("/level/skills", 1000, 30),
                ("/level/skills/effect:test", 970, 770),
                ("/level/skills/effect:test/resolver", 200, 200),
                ("/projectile", 100, 100), ("/resolver", 9999, 9999)]])

    def test_exclusive_and_cross_root(self):
        data = dict(cpu_detail=self.detail, campaign=dict(ticks=1, workload=dict(handle_script_skill_hits=2)))
        report = summarize(data)
        self.assertEqual(report["skills"]["coverage_pct"], 97)
        self.assertEqual(report["cpu"]["ms"], 1.11)
        self.assertEqual(report["skills"]["top5"][0][1], 0.77)

    def test_projection_runs(self):
        counts = dict(handle_script_skill_hits=2, aura_projection_runs=2, aura_projection_rows=7)
        result = summarize(dict(cpu_detail=self.detail, campaign=dict(ticks=1, workload=counts)))
        self.assertEqual(result["boundaries"]["projection_mean_rows"], 3.5)

    def test_unbalanced(self):
        self.detail["errors"] = 1
        with self.assertRaises(ValueError):
            validate(self.detail, 2)

    def test_hit_mismatch(self):
        with self.assertRaises(ValueError):
            validate(self.detail, 3)

    def test_incorrect_subtraction(self):
        self.detail["rows"][0]["self_us"] = 0
        with self.assertRaises(ValueError):
            validate(self.detail, 2)
