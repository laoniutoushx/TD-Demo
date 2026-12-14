"""Validate actual Godot 4.8 Windows PCK v4 contents, including imported payloads."""

import hashlib
import json
import re
import struct


def complete_uid_cache(data, expected):
    """Only add missing, unambiguous editor-validated paths."""
    count, = struct.unpack_from("<I", data)
    offset = 4
    by_id, by_uri = {}, {}
    for _ in range(count):
        uid, length = struct.unpack_from("<QI", data, offset)
        offset += 12
        uri = data[offset:offset + length].decode("utf8")
        offset += length
        if uid in by_id or uri in by_uri:
            raise ValueError("duplicate UID cache entry")
        by_id[uid], by_uri[uri] = uri, uid
    if offset != len(data):
        raise ValueError("invalid UID cache size")
    result = bytearray(data)
    added = []
    for uri, value in sorted(expected.items()):
        uid = int(value)
        if (not uri.endswith(".hterrain") or not 0 <= uid < 2**63
                or by_id.get(uid, uri) != uri or by_uri.get(uri, uid) != uid):
            raise ValueError(f"conflicting terrain UID {uri}")
        if uid not in by_id:
            raw = uri.encode("utf8")
            result.extend(struct.pack("<QI", uid, len(raw)) + raw)
            added.append(uri)
            by_id[uid] = uri
    struct.pack_into("<I", result, 0, count + len(added))
    return bytes(result), added


def verify_pack(pack, inventory, *, build_recovery=False):
    report = json.loads(inventory.read_text(encoding="utf8"))
    if report.get("passed") is not True or report.get("negative_test") or not report.get("dependencies"):
        raise ValueError("expected passing positive content audit")
    required = set(report["dependencies"])
    required.update(uri for uri in report["runtime_inputs"]
                    if uri.endswith((".gd", ".gdshader", ".gdshaderinc", ".tscn", ".tres")))
    expected = report.get("terrain_uids", {})
    if set(expected) != {uri for uri in required if uri.endswith(".hterrain")}:
        raise ValueError("incomplete terrain UID inventory")
    entries = {}
    uid_record = None
    added = []
    with pack.open("rb") as stream:
        def read(size):
            data = stream.read(size)
            if len(data) != size:
                raise ValueError("truncated PCK")
            return data

        def integer():
            return int.from_bytes(read(4), "little")

        magic, version, major, minor, patch, flags, base, directory = struct.unpack("<4s5IQQ", read(40))
        if (magic, version, flags) != (b"GDPC", 4, 2) or not 40 <= base <= directory < pack.stat().st_size:
            raise ValueError("unsupported or invalid Windows PCK")
        stream.seek(directory)
        for _ in range(integer()):
            length = integer()
            if not 0 < length <= 65536:
                raise ValueError("invalid PCK name length")
            name = "res://" + read(length).rstrip(b"\0").decode("utf8")
            record = stream.tell()
            offset, size, digest, mode = struct.unpack("<QQ16sI", read(36))
            if mode or name in entries or base + offset + size > directory:
                raise ValueError(f"invalid PCK record {name}")
            entries[name] = (base + offset, size)
            if name == "res://.godot/uid_cache.bin":
                uid_record = (record, base + offset, size, digest)
        if stream.tell() != pack.stat().st_size:
            raise ValueError("unexpected data after PCK directory")
        missing = []
        for uri in sorted(required):
            if uri in entries:
                continue
            ref = next((uri + suffix for suffix in (".remap", ".import") if uri + suffix in entries), None)
            if not ref:
                missing.append(uri)
                continue
            offset, size = entries[ref]
            if size > 1048576:
                raise ValueError(f"unexpected remap size {ref}")
            stream.seek(offset)
            paths = re.findall(r'^path(?:\.[\w.]+)?="(res://[^"]+)"', read(size).decode("utf8"), re.M)
            if not paths or any(path not in entries or not entries[path][1] for path in paths):
                missing.append(ref)
        if expected and not missing:
            if uid_record is None:
                raise ValueError("missing UID cache")
            record, offset, size, digest = uid_record
            stream.seek(offset)
            original = read(size)
            if hashlib.md5(original).digest() != digest:
                raise ValueError("invalid UID cache digest")
            try:
                payload, added = complete_uid_cache(original, expected)
            except struct.error as exc:
                raise ValueError("truncated UID cache") from exc
            if added:
                if not build_recovery or (major, minor) not in ((4, 7), (4, 8)):
                    raise ValueError(f"missing terrain UID mappings {added}")
                # Relocate the single cache record in a new, unsigned build.
                # All other payloads and offsets stay byte-for-byte intact.
                stream.seek(directory)
                table = bytearray(stream.read())
                struct.pack_into("<QQ16s", table, record - directory, directory - base,
                                 len(payload), hashlib.md5(payload).digest())
    if added:
        with pack.open("r+b") as stream:
            stream.seek(directory)
            stream.write(payload)
            stream.write(bytes(-stream.tell() % 16))
            new_directory = stream.tell()
            stream.write(table)
            stream.seek(32)
            stream.write(struct.pack("<Q", new_directory))
        return verify_pack(pack, inventory)
    return dict(entries=len(entries), required=len(required), missing=missing)
