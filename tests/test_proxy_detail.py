import unittest

from report_cpu_detail import proxy_summary


class ProxyDetail(unittest.TestCase):
    def test_mixed_sources(self):
        detail = {"proxy_hits": {"UNIT|tower|primary|/attack|Enemy|callback": 3,
                                 "SKILL|wave|secondary|/wave|Enemy|shield": 2}}
        report = proxy_summary(detail, 5, 2)
        self.assertEqual(report["sources"], {"UNIT": 3, "SKILL": 2})
        self.assertEqual(report["top5_fraction"], 1)
        for totals in [(5, 3), (4, 2)]:
            with self.assertRaises(ValueError):
                proxy_summary(detail, *totals)

    def test_independent_counts(self):
        from run_m4_campaign import coverage_breakdown
        report = dict(kills=1, workload=dict(damaging_hits=4, buff_expirations=3))
        detail = dict(coverage=dict(hits=dict(native=2, elite=1, proxy=1),
                                    kills=dict(boss=1), expirations=dict(numeric=2, alias=1)))
        world = dict(hits=2, kills=0, expirations=2, script_hits=1)
        rows = coverage_breakdown(report, detail, world)
        self.assertTrue(all(row["passed"] for row in rows.values()))
        self.assertEqual(rows["hits"]["gap"], 2)
        for key in world:
            bad = dict(world)
            bad[key] += 1
            self.assertFalse(all(row["passed"] for row in coverage_breakdown(report, detail, bad).values()))
        detail["coverage"]["hits"]["proxy"] = 2
        self.assertFalse(coverage_breakdown(report, detail, world)["hits"]["passed"])
