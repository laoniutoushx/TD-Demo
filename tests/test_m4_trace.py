import json
import struct
import tempfile
import unittest
from pathlib import Path

from m4_trace import WORK, EXTREME, analyze_steps, read_trace, summarize


class FrameTraceTests(unittest.TestCase):
    def test_extreme_keeps_clock_and_its_own_tail_limits(self):
        rows = [dict(interval_us=33000, live=1000, steps=2)] * 18200
        self.assertIn("p95", summarize(rows)["timing_failures"])
        rows = [dict(row, steps=1 if i % 50 == 0 else 2) for i, row in enumerate(rows)]
        self.assertFalse(summarize(rows, EXTREME)["timing_failures"])
        rows[0] = dict(rows[0], interval_us=100001)
        self.assertIn("max", summarize(rows, EXTREME)["timing_failures"])
        self.assertIn("clock_drift", summarize(rows[:50] * 10 + [dict(rows[1], steps=1)] * 500, EXTREME)["timing_failures"])

    def test_physics_trace_crosses_zero_step_frames(self):
        frame = dict(frame=1, tick=21, steps=0, live=1000, **{f"x{i}": 0 for i in range(8)},
                     damage_us=0, **dict.fromkeys(WORK, 0))
        frames = [frame, dict(frame, frame=2, tick=23, steps=2, damage_us=19000, hits=32)]
        columns = ["tick", "live", "damage_us", *WORK]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "steps"
            header = json.dumps(dict(columns=columns, ticks=2)).encode() + bytes([10])
            first = struct.pack("<9d", 22, 1000, 1000, 2, 0, 0, 0, 0, 0)
            last = struct.pack("<9d", 23, 1000, 18000, 30, 0, 0, 0, 0, 0)
            path.write_bytes(header + first + last)
            report = analyze_steps(path, frames)
            self.assertEqual(report["peaks"]["damage_us"]["tick"], 23)
            self.assertEqual(report["exceeds_frame_budget"]["damage_us"], 1)
            self.assertEqual(report["frame_minus_physics_work"]["hits"], 0)
            for broken in (first + last[:-1], first + first):
                path.write_bytes(header + broken)
                with self.assertRaises(ValueError):
                    analyze_steps(path, frames)

    def test_slow_frame_cannot_hide_in_percentile(self):
        fast = dict(interval_us=16000, steps=1, live=1000)
        rows = [fast] * 36000 + [dict(fast, steps=0)] * 1500
        self.assertFalse(summarize(rows)["timing_failures"])
        rows[500] = dict(fast, interval_us=50001)
        self.assertEqual(summarize(rows)["timing_failures"], ["max"])
        self.assertEqual(summarize(rows)["slow_frames"]["50"], 1)
        rows[500] = dict(fast, interval_us=50000)
        self.assertFalse(summarize(rows)["timing_failures"])

    def test_short_sample_is_not_a_soak(self):
        report = summarize([dict(interval_us=16666, steps=1, live=1000)] * 600)
        self.assertIn("incomplete_soak", report["timing_failures"])

    def test_per_frame_work(self):
        frame = dict(interval_us=16666, steps=1, live=1000)
        trace = summarize([dict(frame, hits=n) for n in (110, 0, 75)])
        self.assertEqual(trace["work_totals"], {"damaging_hits": 185})
        self.assertEqual(trace["frame_peaks"]["hits"], 110)

    def test_nested_costs_with_catch_up_and_render_only_frames(self):
        frame = dict(interval_us=16000, steps=0, live=1000, skills_us=0, damage_us=0)
        costs = summarize([frame, dict(frame, steps=4, skills_us=12000, damage_us=8000)])["inclusive_segments"]
        self.assertEqual(list(costs), ["skills", "damage"])
        self.assertEqual(costs["damage"]["mean_ms_per_frame"], 4)
        self.assertEqual(costs["damage"]["amortized_ms_per_tick"], 2)
        self.assertEqual(costs["skills"]["p95_frame_ms"], 12)
        self.assertIsNone(summarize([frame])["inclusive_segments"]["skills"]["amortized_ms_per_tick"])

    def test_invalid_capture(self):
        header = dict(columns=["frame", "tick", "steps", "interval_us"], capacity=2, frames=2)
        first = struct.pack("<4d", 1, 1, 1, 16667)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "trace.bin"
            for capacity, second in [
                (1, first), (2, b""), (2, struct.pack("<4d", 3, 2, 1, 16667)),
                (2, struct.pack("<4d", 2, 2, 1, float("nan"))),
            ]:
                header["capacity"] = capacity
                path.write_bytes(json.dumps(header).encode() + b"\n" + first + second)
                with self.assertRaises(ValueError):
                    read_trace(path)


if __name__ == "__main__":
    unittest.main()
