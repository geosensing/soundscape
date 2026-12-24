"""Replay Delhi and check that unavailable readings stay distinct from errors."""

import json
import unittest
from pathlib import Path

from meter_batch import ASTRA, decode, request, usage_cost


class MeterTest(unittest.TestCase):
    def test_contract(self):
        obj = request(ASTRA, "frame", b"jpeg")
        self.assertEqual(obj["url"], "/v1/responses")
        self.assertIn(
            "Use null if missing", obj["body"]["input"][0]["content"][0]["text"]
        )
        self.assertTrue(obj["body"]["text"]["format"]["strict"])

    def test_replay(self):
        path = Path("data/annotations/batches/astra/astra-full-000")
        if not path.exists():
            self.skipTest("Requires local Delhi results")
        lines = (path / "results.jsonl").read_bytes().splitlines()
        records = [json.loads(line) for line in lines]
        ids = {r["custom_id"] for r in records}
        values = decode(lines, ids, ASTRA, review=True)
        self.assertEqual(len(values), 600)
        self.assertEqual(list(values.values()).count(None), 48)
        cost = sum(usage_cost(ASTRA, r["response"]["body"]["usage"]) for r in records)
        self.assertAlmostEqual(cost, 3.73542)
        for invalid in [lines[:-1], lines + lines[:1]]:
            with self.assertRaises(ValueError):
                decode(invalid, ids, ASTRA, review=True)
        records[0]["error"] = {"code": "failed"}
        with self.assertRaises(ValueError):
            decode([json.dumps(records[0])], {records[0]["custom_id"]}, ASTRA)
