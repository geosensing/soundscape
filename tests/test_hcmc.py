"""Replay Delhi and check that unavailable readings stay distinct from errors."""

import hashlib
import json
import unittest
from io import StringIO
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock, patch

import hcmc_batch as h
from hcmc_batch import groups_by_size
from meter_batch import ASTRA, decode, request, usage_cost


class MeterTest(unittest.TestCase):
    def test_group_limits(self):
        image = Mock()
        image.stat.return_value.st_size = 75_000_000
        index = {str(i): (image, "") for i in range(601)}
        groups = list(groups_by_size(index, ["0", "1"]))
        self.assertEqual(groups, [["0"], ["1"]])
        image.stat.return_value.st_size = 1000
        groups = list(groups_by_size(index, index))
        self.assertEqual([len(g) for g in groups], [600, 1])
        self.assertEqual(groups[0] + groups[1], list(index))

    def test_progress(self):
        with TemporaryDirectory() as tmp:
            with patch.object(h, "OUT", Path(tmp) / "batches"):
                h.record_progress(10, [Mock(completed=7, failed=1)])
                h.record_progress(17, [])
            a, b = map(
                json.loads, (Path(tmp) / "throughput.jsonl").read_text().splitlines()
            )
            self.assertEqual((a["completed"], a["failed"], a["active"]), (17, 1, 1))
            self.assertEqual((b["completed"], b["active"]), (17, 0))

    def test_capacity(self):
        self.assertEqual([h.capacity(i) for i in range(9)], [1, 3, 3, 3, 3, 8, 8, 8, 8])

    def test_out_of_order_resume(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            for i in range(2):
                folder = root / f"astra-full-{i:03d}"
                folder.mkdir()
                (folder / "job.json").write_text(
                    json.dumps(
                        dict(id=str(i), sha256=hashlib.sha256(b"same").hexdigest())
                    )
                )
            client = Mock()
            client.with_options.return_value.batches.retrieve.side_effect = [
                Mock(status=s, request_counts=Mock(completed=0, failed=0))
                for s in ("in_progress", "completed", "completed")
            ]
            with (
                patch.object(h, "OUT", root),
                patch.object(h, "prepare", return_value=b"same"),
                patch.object(h, "collect") as submit,
                patch.object(h, "download") as get,
                patch.object(h, "export"),
                patch.object(h.time, "sleep"),
            ):
                h.production(client, {}, [["a"], ["b"]], StringIO("header\n"), 100)
                self.assertEqual([c.args[2] for c in get.call_args_list], ["1", "0"])
                submit.assert_not_called()
                client.with_options.return_value.batches.retrieve.side_effect = [
                    Mock(status="completed")
                ] * 2
                with self.assertRaisesRegex(RuntimeError, "budget"):
                    h.production(
                        client, {}, [["a"], ["b"], ["c"] * 600], StringIO("header\n"), 1
                    )
                submit.assert_not_called()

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
