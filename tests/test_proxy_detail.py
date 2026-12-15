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
