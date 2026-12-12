#!/usr/bin/env python3
"""Remove Wing_* roots from Zome.vrm spring bone groups (VRM 0.x).

Why: PetNativeEngine.applyWingFold() writes Wing_A1/A2/A3 rotations every
frame (folds the wings down onto the back). VRMKit's spring solver runs
afterwards in model.update(deltaTime:) and overwrites the same nodes, so the
fold is lost and the engine's bone-ownership audit reports a conflict.
VRMKit exposes no API to detach joints at runtime (SpringBoneRig is
package-private), so the fix has to live in the asset.

Usage:
    tools/repair-matepet-spring-config.py            # dry run, prints the plan
    tools/repair-matepet-spring-config.py --apply    # backup + rewrite + verify

Idempotent: running it on an already-repaired file changes nothing.
Only the GLB JSON chunk is rewritten; the BIN chunk is copied byte for byte.
For the default asset the pristine backup lands in tools/Zome.vrm.bak (the
first run only), because SwiftPM copies Sources/Moppet/Pet/Resources verbatim
into the app bundle and would otherwise ship a second 22 MB file.
"""
import argparse
import json
import os
import shutil
import struct
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
DEFAULT_PATH = os.path.join(
    SCRIPT_DIR, "..", "Sources", "Moppet", "Pet", "Resources", "Zome.vrm")
JSON_TYPE = b"JSON"
PREFIXES = ("Wing",)


def backup_path(path):
    """Keep the 22 MB backup out of Sources/.../Resources.

    SwiftPM copies that directory verbatim into the app bundle, so a .bak
    sitting beside the asset would ship in every build.
    """
    if os.path.abspath(path) == os.path.abspath(DEFAULT_PATH):
        return os.path.join(SCRIPT_DIR, "Zome.vrm.bak")
    return path + ".bak"


def read_glb(path):
    with open(path, "rb") as f:
        data = f.read()
    magic, version, total = struct.unpack_from("<4sII", data, 0)
    if magic != b"glTF" or version != 2:
        sys.exit(f"not a glTF 2.0 binary: {magic!r} v{version}")
    if total != len(data):
        sys.exit(f"header length {total} != file size {len(data)}")
    chunks, off = [], 12
    while off < len(data):
        if off + 8 > len(data):
            sys.exit(f"truncated chunk header at byte {off}")
        clen, ctype = struct.unpack_from("<I4s", data, off)
        end = off + 8 + clen
        if end > len(data):
            sys.exit(f"chunk at byte {off} overruns the file ({end} > {len(data)})")
        chunks.append((ctype, data[off + 8:end]))
        off = end
    if not chunks or chunks[0][0] != JSON_TYPE:
        sys.exit("first chunk is not JSON")
    return chunks


def write_glb(path, chunks):
    body = b""
    for ctype, payload in chunks:
        if ctype == JSON_TYPE:
            payload = payload + b" " * ((4 - len(payload) % 4) % 4)  # pad with spaces
        elif len(payload) % 4:
            sys.exit(f"refusing to write: {ctype!r} chunk is not 4-byte aligned")
        body += struct.pack("<I4s", len(payload), ctype) + payload
    with open(path, "wb") as f:
        f.write(struct.pack("<4sII", b"glTF", 2, 12 + len(body)) + body)


def spring_groups(doc):
    """The VRM 0.x bone groups, or a clear refusal for anything else.

    A VRM 1.0 file keeps its springs under VRMC_springBone.springs[].joints,
    a different shape with different chain rules. This asset (Zome) is 0.x;
    pretending to understand 1.0 here would risk mangling a valid file.
    """
    extensions = doc.get("extensions") or {}
    vrm = extensions.get("VRM")
    if not isinstance(vrm, dict):
        if "VRMC_springBone" in extensions:
            sys.exit("this is a VRM 1.0 model (VRMC_springBone); "
                     "this script only repairs VRM 0.x secondaryAnimation")
        sys.exit("no VRM extension in this glTF; not a VRM 0.x file")
    secondary = vrm.get("secondaryAnimation") or {}
    groups = secondary.get("boneGroups") or []
    return groups


def plan(doc):
    nodes = doc.get("nodes") or []
    groups = spring_groups(doc)
    removals = []  # (group index, group comment, bone index, node name)
    for gi, g in enumerate(groups):
        for b in g.get("bones") or []:
            if not isinstance(b, int) or not 0 <= b < len(nodes):
                sys.exit(f"group {gi} names node {b!r}, outside the node table")
            name = nodes[b].get("name") or ""
            if name.startswith(PREFIXES):
                removals.append((gi, g.get("comment"), b, name))
    return groups, removals


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("path", nargs="?", default=DEFAULT_PATH)
    ap.add_argument("--apply", action="store_true")
    args = ap.parse_args()
    path = os.path.normpath(args.path)
    if not os.path.isfile(path):
        sys.exit(f"no such file: {path}")

    chunks = read_glb(path)
    doc = json.loads(chunks[0][1])
    groups, removals = plan(doc)

    if not removals:
        print("nothing to do: no Wing* bones in any spring group")
        return
    for gi, comment, b, name in removals:
        print(f"group {gi} {comment!r}: remove root node #{b} {name}")
    if not args.apply:
        print("dry run only; re-run with --apply to write")
        return

    backup = backup_path(path)
    if not os.path.exists(backup):  # never overwrite the first, pristine backup
        shutil.copy2(path, backup)
        print("backup ->", backup)

    drop = {(gi, b) for gi, _, b, _ in removals}
    for gi, g in enumerate(groups):
        g["bones"] = [b for b in g["bones"] if (gi, b) not in drop]
    chunks[0] = (JSON_TYPE, json.dumps(doc, separators=(",", ":")).encode("utf-8"))
    tmp = path + ".tmp"
    write_glb(tmp, chunks)
    shutil.copymode(path, tmp)

    # verify before replacing the real file
    again = read_glb(tmp)
    doc2 = json.loads(again[0][1])
    _, left = plan(doc2)
    if left:
        os.remove(tmp)
        sys.exit("verification failed: Wing bones still present; original untouched")
    if [c for c in again[1:]] != [c for c in chunks[1:]]:
        os.remove(tmp)
        sys.exit("verification failed: BIN chunk changed; original untouched")
    os.replace(tmp, path)
    print(f"done: removed {len(removals)} bone(s); BIN chunk byte-identical")


if __name__ == "__main__":
    main()
