"""Lossless keyframes and deltas for the host's semicolon-separated item snapshot."""
import base64
import collections
import secrets
import zlib


MAX_SNAPSHOT = 2_000_000
MAX_WIRE = 2_700_000
MAX_FIELDS = 65536
KEYFRAME_SECONDS = 5.0


class ItemEncoder:
    def __init__(self):
        self.session = secrets.token_hex(8).encode("ascii")
        self.sequence = 0
        self.previous = None
        self.refresh_at = 0.0

    def keyframe_due(self, now):
        return now >= self.refresh_at

    def encode(self, snapshot, now):
        if not 0 < len(snapshot) <= MAX_SNAPSHOT:
            raise ValueError("Item snapshot outside the supported size")
        fields = snapshot.split(b";") if snapshot.count(b";") < MAX_FIELDS else None
        kind, body, base = "keyframe", snapshot, 0
        if fields is not None and self.previous is not None and not self.keyframe_due(now):
            patch = b";".join(str(i).encode("ascii") + b":" + value for i, value in enumerate(fields)
                              if i >= len(self.previous) or value != self.previous[i])
            # Dense changes (e.g. a reorder) are cheaper as a fresh compressed baseline.
            if len(patch) < len(snapshot) // 2:
                kind, body, base = "delta", patch, self.sequence
        self.sequence += 1
        self.previous = fields
        if kind == "keyframe":
            self.refresh_at = now + KEYFRAME_SECONDS
        header = b"IW1 %s %s %d %d %d %d %d " % (
            self.session, b"K" if kind == "keyframe" else b"D", self.sequence, base,
            len(snapshot), zlib.crc32(snapshot), len(fields) if fields is not None else 0)
        return header + base64.b64encode(zlib.compress(body, 1)), kind


class ItemDecoder:
    def __init__(self):
        self.session = None
        self.sequence = 0
        self.fields = None
        self.retired = collections.deque(maxlen=8)

    def decode(self, wire):
        """Drop stale or invalid data without changing the last valid baseline."""
        if len(wire) > MAX_WIRE:
            return None
        try:
            version, session, mode, seq, base, size, checksum, count, packed = wire.split(b" ", 8)
            seq, base, size, checksum, count = map(int, (seq, base, size, checksum, count))
            if (version != b"IW1" or len(session) != 16 or session in self.retired
                    or seq < 1 or (session == self.session and seq <= self.sequence)
                    or not 0 < size <= MAX_SNAPSHOT or not 0 <= count <= MAX_FIELDS):
                return None
            if mode == b"K":
                if base != 0:
                    return None
            elif mode == b"D":
                if (session != self.session or base != self.sequence or seq != base + 1
                        or self.fields is None or not count):
                    return None
            else:
                return None
            inflater = zlib.decompressobj()
            body = inflater.decompress(base64.b64decode(packed, validate=True), MAX_SNAPSHOT + 1)
            if len(body) > MAX_SNAPSHOT or not inflater.eof or inflater.unused_data:
                return None
            if mode == b"K":
                raw = body
                actual_count = raw.count(b";") + 1
                if count != (actual_count if actual_count <= MAX_FIELDS else 0):
                    return None
                fields = raw.split(b";") if count else None
            else:
                fields = self.fields[:count]
                fields.extend([None] * (count - len(fields)))
                last_index = -1
                if body:
                    if body.count(b";") >= count:
                        return None
                    for field in body.split(b";"):
                        index, value = field.split(b":", 1)
                        index = int(index)
                        if not last_index < index < count:
                            return None
                        fields[index] = value
                        last_index = index
                if None in fields:
                    return None
                raw = b";".join(fields)
            if len(raw) != size or zlib.crc32(raw) != checksum:
                return None
        except (ValueError, zlib.error):
            return None
        if self.session is not None and self.session != session:
            self.retired.append(self.session)
        self.session, self.sequence, self.fields = session, seq, fields
        return raw
