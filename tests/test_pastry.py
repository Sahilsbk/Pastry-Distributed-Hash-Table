"""Routing helpers, archived log accounting, and live end-to-end integration."""
import os
from pathlib import Path
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from benchmark import parse_run, nearest, summarize


class ArchiveTests(unittest.TestCase):
    def test_circular_distance_and_tie(self):
        self.assertEqual(nearest(65535, [1, 100]), 1)
        self.assertEqual(nearest(3, [2, 4]), 2)

    def test_archived_totals(self):
        rows = [r for path in (ROOT / "data/historical").glob("*.txt")
                for r in parse_run(path.read_text())]
        self.assertEqual(len(rows), 18)
        self.assertEqual(sum(r["delivered"] for r in rows if r["phase"] == "normal"), 240)
        self.assertEqual(sum(r["correct_destinations"] for r in rows if r["phase"] == "validation"), 2160)
        failure = [r for r in rows if r["phase"] not in ("normal", "validation")]
        self.assertEqual(sum(r["delivered"] for r in failure), 308)
        self.assertEqual(sum(r["incorrect_destinations"] for r in failure), 132)
        self.assertEqual(len(summarize(rows)), 18)


@unittest.skipIf(os.getenv("PASTRY_ARCHIVE_ONLY") == "1", "offline archive-only mode")
class LiveTests(unittest.TestCase):
    def test_routing_helpers(self):
        expr = """
        [0,0,0,0,0,0,0,0] = pastry_routing:to_base4(0),
        [3,3,3,3,3,3,3,3] = pastry_routing:to_base4(65535),
        7 = pastry_routing:common_prefix(0,3),
        0 = pastry_routing:common_prefix(0,16384),
        Ids = [1,2,65534,65535,16384,32768],
        #{smaller := [65535,65534], larger := [2,16384]} =
            pastry_routing:build_leaf_set(1,Ids,4),
        T = pastry_routing:build_routing_table(1,Ids),
        16384 = maps:get({0,1},T),
        32768 = maps:get({0,2},T),
        L = pastry_routing:build_leaf_set(1,Ids,4),
        65535 = pastry_routing:next_hop(1,65535,T,L),
        1 = pastry_routing:next_hop(1,1,T,L),
        halt().
        """
        subprocess.run(["erl", "-noshell", "-pa", str(ROOT / "ebin"), "-eval", expr],
                       check=True, timeout=15, capture_output=True, text=True)

    def test_failure_state_helpers(self):
        expr = """
        S0 = pastry_failure:new(),
        S1 = pastry_failure:fail_node(S0,3),
        false = pastry_failure:is_node_alive(S1,3),
        true = pastry_failure:is_node_alive(pastry_failure:restore_node(S1,3),3),
        S2 = pastry_failure:fail_connection(S1,1,2),
        false = pastry_failure:is_connection_alive(S2,2,1),
        true = pastry_failure:is_connection_alive(pastry_failure:restore_connection(S2,2,1),1,2),
        2.0 = pastry_metrics:average_hops([1,2,3]),
        0.0 = pastry_metrics:average_hops([]),
        halt().
        """
        subprocess.run(["erl", "-noshell", "-pa", str(ROOT / "ebin"), "-eval", expr],
                       check=True, timeout=15, capture_output=True, text=True)

    def test_invalid_cli(self):
        for args in ([], ["2", "1"], ["5", "0"], ["65536", "1"], ["abc", "1"]):
            proc = subprocess.run([str(ROOT / "pastry"), *args], capture_output=True, timeout=5)
            self.assertNotEqual(proc.returncode, 0)

    @classmethod
    def setUpClass(cls):
        proc = subprocess.run([str(ROOT / "pastry"), "5", "2"], capture_output=True,
                              text=True, timeout=60, check=True)
        cls.log = proc.stdout
        cls.rows = {r["phase"]: r for r in parse_run(cls.log)}

    def test_normal_workload(self):
        row = self.rows["normal"]
        self.assertEqual(row["requests"], 10)
        self.assertEqual(row["delivered"], 10)
        self.assertEqual(row["correct_destinations"], 10)

    def test_arbitrary_key_validation(self):
        row = self.rows["validation"]
        self.assertEqual(row["requests"], 135)
        self.assertEqual(row["correct_destinations"], 135)
        self.assertEqual(row["timeouts"], 0)

    def test_key_value_storage_and_loss(self):
        self.assertIn("KEY-VALUE TEST PASSED!", self.log)
        self.assertEqual(self.rows["crash"]["value_after_crash"], "not_found")

    def test_failure_phases(self):
        for name in ("crash", "temporary", "restored", "permanent"):
            row = self.rows[name]
            self.assertEqual(row["requests"], 4)
            self.assertEqual(row["delivered"], 4)
            self.assertEqual(row["failed"], 0)
        self.assertEqual(self.rows["crash"]["correct_destinations"], 4)
        self.assertEqual(self.rows["restored"]["correct_destinations"], 4)
        # A successful delivery under an outage need not be the global owner.
        self.assertIn("Connection restored.", self.log)


if __name__ == "__main__":
    unittest.main(verbosity=2)
