"""Offline regression checks for host item snapshot replication."""
import base64
import random
import sys
import unittest
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "network"))

from ItemWire import ItemDecoder, ItemEncoder, KEYFRAME_SECONDS, MAX_SNAPSHOT


class ItemWireTests(unittest.TestCase):
    def setUp(self):
        self.encoder, self.decoder = ItemEncoder(), ItemDecoder()
        self.rows = [f"{i} BP_Pipe_C {i}.00 4.00 5.00 -".encode() for i in range(1, 101)]

    def frame(self, version, now):
        data = b";".join([str(version).encode(), b"0", b"0", *self.rows])
        wire, kind = self.encoder.encode(data, now)
        return data, wire, kind

    def test_sparse_changes_and_heartbeat(self):
        original, wire, kind = self.frame(1, 0)
        self.assertEqual((kind, self.decoder.decode(wire)), ("keyframe", original))
        for n in range(2, 8):
            if n == 3:
                self.rows[7] += b":edited"
            if n == 4:
                self.rows[5], self.rows[15] = self.rows[15], self.rows[5]
            if n == 5:
                self.rows.extend([b"101 pickup", b"102 drop"])
            if n == 6:
                del self.rows[-3:]
            expected, wire, kind = self.frame(n, n / 4)
            self.assertEqual(kind, "delta")
            self.assertLess(len(wire), len(expected) // 4)
            self.assertEqual(self.decoder.decode(wire), expected)
            self.assertIsNone(self.decoder.decode(wire))

    def test_loss_corruption_new_baseline_and_old_session(self):
        original, first, _ = self.frame(11, 0)
        self.assertEqual(self.decoder.decode(first), original)
        _, lost, _ = self.frame(12, .5)
        _, depends_on_lost, _ = self.frame(13, 1)
        self.assertIsNone(self.decoder.decode(depends_on_lost))
        invalid = lost.rsplit(b" ", 1)[0] + b" " + base64.b64encode(zlib.compress(b"0:wrong"))
        self.assertIsNone(self.decoder.decode(invalid))
        self.assertIsNone(self.decoder.decode(b"IW9 " + lost[4:]))
        self.assertTrue(self.encoder.keyframe_due(KEYFRAME_SECONDS))
        recovered, full, kind = self.frame(14, KEYFRAME_SECONDS)
        self.assertEqual((kind, self.decoder.decode(full)), ("keyframe", recovered))
        self.assertIsNone(self.decoder.decode(lost))
        self.encoder = ItemEncoder()
        restarted, new, _ = self.frame(1, 10)
        self.assertEqual(self.decoder.decode(new), restarted)
        self.assertIsNone(self.decoder.decode(full))

    def test_opaque_and_empty_fields(self):
        for data in [b"1;0;0;", b"2;0;0;@12.25;1 BP_C", b"x;;y;",
                     b";" * 70_000, random.Random(821).randbytes(MAX_SNAPSHOT)]:
            wire, _ = self.encoder.encode(data, 0)
            self.assertEqual(self.decoder.decode(wire), data)


if __name__ == "__main__":
    unittest.main()
