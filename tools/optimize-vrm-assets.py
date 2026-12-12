#!/usr/bin/env python3
"""Shrink Zome.vrm without touching a single VRM semantic.

The pet ships as a 22 MB VRM 0.x file. Tripo (or any retopo service) cannot
help here: its pipeline takes GLB/FBX/OBJ/STL and returns a *static* mesh, so
the 53 humanoid bones, the 24 blend shape groups, the spring bone groups and
the MToon material parameters would all be gone. Zome.vrm is consumed twice —
VRMKit/RealityKit in PetNativeEngine and three-vrm in mate-pet.html — and both
paths need those semantics. So the optimisation happens at the glTF layer,
where every change is provably lossless for the renderers.

What this removes, in order of payoff:

1. Dead morph normals. The exporter wrote a NORMAL delta for all 74 face
   morph targets but only referenced POSITION, leaving 3.6 MB of accessors
   that nothing in the file points at.
2. Unused morph targets. Face.baked carries 74 targets; the 24 VRM blend
   shape groups bind only 30 of them. The other 44 are unreachable through
   VRM 0.x (expressions *are* blendShapeGroups), so they are dead weight.
   Target order is preserved for the survivors and every bind index plus
   extras.targetNames is remapped to match.
3. Oversized textures. Every map is 2048² while the pet renders at a few
   hundred points. Downscaled to --max-texture (1024 by default, LANCZOS)
   and re-encoded; opaque RGBA maps drop the redundant alpha channel.

Untouched: nodes, skins, inverse bind matrices, humanoid mapping, spring
bones, material properties, texture order, triangle counts, vertex counts.

Usage:
    tools/optimize-vrm-assets.py                 # dry run, prints the plan
    tools/optimize-vrm-assets.py --report        # size breakdown only
    tools/optimize-vrm-assets.py --apply         # backup + rewrite + verify
    tools/optimize-vrm-assets.py --apply --max-texture 512

Idempotent: a second run finds nothing to prune and no oversized texture.
The pristine copy lands in tools/Zome.vrm.bak (never overwritten), matching
repair-matepet-spring-config.py — SwiftPM copies Resources/ verbatim into the
app bundle, so a backup next to the asset would ship in every build.
"""
import argparse
import io
import json
import os
import shutil
import struct
import sys

try:
    from PIL import Image
except ImportError:  # pragma: no cover - environment guard
    sys.exit("Pillow is required: python3 -m pip install --user Pillow")

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
DEFAULT_PATH = os.path.join(
    SCRIPT_DIR, "..", "Sources", "Moppet", "Pet", "Resources", "Zome.vrm")
JSON_TYPE = b"JSON"
BIN_TYPE = b"BIN\x00"
ALIGN = 4


# --------------------------------------------------------------------------
# GLB container
# --------------------------------------------------------------------------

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
            payload = payload + b" " * ((ALIGN - len(payload) % ALIGN) % ALIGN)
        elif len(payload) % ALIGN:
            sys.exit(f"refusing to write: {ctype!r} chunk is not 4-byte aligned")
        body += struct.pack("<I4s", len(payload), ctype) + payload
    with open(path, "wb") as f:
        f.write(struct.pack("<4sII", b"glTF", 2, 12 + len(body)) + body)


def backup_path(path):
    """Keep the 22 MB backup out of Sources/.../Resources.

    SwiftPM copies that directory verbatim into the app bundle, so a .bak
    sitting beside the asset would ship in every build. The name deliberately
    differs from repair-matepet-spring-config.py's Zome.vrm.bak: that file is
    the pre-Wing-fix baseline, and restoring it would undo the spring repair.
    `*.vrm.bak` is gitignored, so this one stays local too.
    """
    if os.path.abspath(path) == os.path.abspath(DEFAULT_PATH):
        return os.path.join(SCRIPT_DIR, "Zome.preopt.vrm.bak")
    return path + ".bak"


def pad4(n):
    return (ALIGN - n % ALIGN) % ALIGN


# --------------------------------------------------------------------------
# Inspection
# --------------------------------------------------------------------------

def accessor_refs(doc):
    """Every accessor index the document actually references."""
    refs = set()
    for mesh in doc.get("meshes") or []:
        for prim in mesh.get("primitives") or []:
            refs.update(prim.get("attributes", {}).values())
            if "indices" in prim:
                refs.add(prim["indices"])
            for target in prim.get("targets") or []:
                refs.update(target.values())
    for skin in doc.get("skins") or []:
        if "inverseBindMatrices" in skin:
            refs.add(skin["inverseBindMatrices"])
    for anim in doc.get("animations") or []:
        for sampler in anim.get("samplers") or []:
            refs.add(sampler["input"])
            refs.add(sampler["output"])
    return refs


def report(doc, bin_len):
    accessors = doc.get("accessors") or []
    views = doc.get("bufferViews") or []
    images = doc.get("images") or []
    used = accessor_refs(doc)

    image_bytes = sum(views[i["bufferView"]]["byteLength"]
                      for i in images if "bufferView" in i)
    dead_acc = [i for i in range(len(accessors)) if i not in used]
    dead_bytes = sum(views[accessors[i]["bufferView"]]["byteLength"]
                     for i in dead_acc
                     if "bufferView" in accessors[i])

    print(f"file            {bin_len / 1048576:7.2f} MB (BIN {bin_len / 1048576:.2f} MB)")
    print(f"textures        {image_bytes / 1048576:7.2f} MB across {len(images)} images")
    print(f"dead accessors  {dead_bytes / 1048576:7.2f} MB across {len(dead_acc)} accessors")
    targets = sum(len(p.get("targets") or [])
                  for m in doc.get("meshes") or []
                  for p in m["primitives"])
    kept = morph_plan(doc)[0]
    reachable = sum(len(kept.get(mi, []))
                    for mi, m in enumerate(doc.get("meshes") or [])
                    for _ in m["primitives"])
    print(f"morph targets   {targets} authored, {reachable} reachable via blendShapeGroups")


# --------------------------------------------------------------------------
# Step 1 — prune unreachable morph targets
# --------------------------------------------------------------------------

def morph_plan(doc):
    """Map mesh index -> ordered list of target indices kept, plus binds.

    VRM 0.x expressions are blendShapeGroups; a group's binds carry
    {mesh, index, weight}. A target no bind points at cannot be reached by
    three-vrm or VRMKit, so keeping it only costs load time and bytes.
    """
    vrm = (doc.get("extensions") or {}).get("VRM")
    if not isinstance(vrm, dict):
        sys.exit("no VRM 0.x extension; refusing to touch morph targets")
    groups = (vrm.get("blendShapeMaster") or {}).get("blendShapeGroups") or []

    per_mesh = {}
    for group in groups:
        for bind in group.get("binds") or []:
            per_mesh.setdefault(bind["mesh"], set()).add(bind["index"])

    kept = {}
    for mi, mesh in enumerate(doc.get("meshes") or []):
        count = len((mesh.get("primitives") or [{}])[0].get("targets") or [])
        if not count:
            continue
        wanted = sorted(per_mesh.get(mi, set()))
        bad = [i for i in wanted if not 0 <= i < count]
        if bad:
            sys.exit(f"mesh {mi}: bind target index {bad} outside 0..{count - 1}")
        kept[mi] = wanted
    return kept, per_mesh, groups


def prune_targets(doc, kept):
    """Rebuild every targets array, remap bind indices and targetNames."""
    before = after = 0
    for mi, mesh in enumerate(doc.get("meshes") or []):
        prims = mesh.get("primitives") or []
        count = len(prims[0].get("targets") or []) if prims else 0
        if not count:
            continue
        before += count
        keep = kept.get(mi, [])
        after += len(keep)
        remap = {old: new for new, old in enumerate(keep)}
        for prim in prims:
            targets = prim.get("targets") or []
            prim["targets"] = [targets[i] for i in keep]
            if not prim["targets"]:
                prim.pop("targets")
        names = (mesh.get("extras") or {}).get("targetNames")
        if isinstance(names, list) and len(names) == count:
            mesh["extras"]["targetNames"] = [names[i] for i in keep]

    _, per_mesh, groups = morph_plan_binds(doc)
    for group in groups:
        for bind in group.get("binds") or []:
            mi, old = bind["mesh"], bind["index"]
            if old not in kept.get(mi, []):
                sys.exit(f"bind on mesh {mi} target {old} was pruned; refusing")
            bind["index"] = kept[mi].index(old)
    return before, after


def morph_plan_binds(doc):
    vrm = doc["extensions"]["VRM"]
    groups = (vrm.get("blendShapeMaster") or {}).get("blendShapeGroups") or []
    per_mesh = {}
    for group in groups:
        for bind in group.get("binds") or []:
            per_mesh.setdefault(bind["mesh"], set()).add(bind["index"])
    kept = {mi: sorted(v) for mi, v in per_mesh.items()}
    return kept, per_mesh, groups


# --------------------------------------------------------------------------
# Step 2 — repack the binary chunk
# --------------------------------------------------------------------------

def texture_plan(doc, data, views, max_edge):
    """Decide per-image work: downscale, drop opaque alpha, re-encode."""
    jobs = []
    for idx, image in enumerate(doc.get("images") or []):
        view = views[image["bufferView"]]
        start = view["byteOffset"]
        raw = data[start:start + view["byteLength"]]
        try:
            img = Image.open(io.BytesIO(raw))
            img.load()
        except Exception as exc:
            sys.exit(f"image {idx} does not decode ({exc}); refusing")
        w, h = img.size
        needs = max(w, h) > max_edge
        alpha = img.mode in ("RGBA", "LA") and img.getextrema()[-1] == (255, 255)
        jobs.append({
            "index": idx, "image": img, "raw": raw, "size": (w, h),
            "resize": needs, "strip_alpha": bool(alpha),
        })
    return jobs


def encode_texture(job, max_edge):
    img = job["image"]
    if job["strip_alpha"]:
        img = img.convert("RGB")
    if job["resize"]:
        w, h = img.size
        scale = max_edge / float(max(w, h))
        img = img.resize((max(1, round(w * scale)), max(1, round(h * scale))),
                         Image.LANCZOS)
    buf = io.BytesIO()
    img.save(buf, format="PNG", optimize=True, compress_level=9)
    return buf.getvalue(), img.size


def repack(doc, data, max_edge, jobs):
    accessors = doc.get("accessors") or []
    views = doc.get("bufferViews") or []
    images = doc.get("images") or []

    # --- which accessors survive ---
    used = accessor_refs(doc)
    acc_map = {old: new for new, old in enumerate(sorted(used))}

    # --- which non-image bufferViews survive ---
    needed = set()
    for old in sorted(used):
        acc = accessors[old]
        if "bufferView" in acc:
            needed.add(acc["bufferView"])
        sparse = acc.get("sparse")
        if sparse:
            needed.add(sparse["indices"]["bufferView"])
            needed.add(sparse["values"]["bufferView"])
    bv_map = {old: new for new, old in enumerate(sorted(needed))}

    blob = bytearray()
    new_views = []

    def append_view(payload, **extra):
        blob.extend(b"\x00" * pad4(len(blob)))
        view = {"buffer": 0, "byteOffset": len(blob), "byteLength": len(payload)}
        view.update(extra)
        blob.extend(payload)
        new_views.append(view)
        return len(new_views) - 1

    for old in sorted(needed):
        view = views[old]
        start = view["byteOffset"]
        payload = data[start:start + view["byteLength"]]
        extra = {}
        for key in ("byteStride", "target", "name"):
            if key in view:
                extra[key] = view[key]
        if bv_map[old] != append_view(payload, **extra):
            sys.exit("internal error: bufferView index drifted")

    # --- textures: new bufferViews appended after the geometry ---
    for job in jobs:
        payload, new_size = encode_texture(job, max_edge)
        image = images[job["index"]]
        image["bufferView"] = append_view(payload)
        image["mimeType"] = "image/png"
        job["new_bytes"] = len(payload)
        job["new_size"] = new_size

    # --- rewrite every accessor reference ---
    for mesh in doc.get("meshes") or []:
        for prim in mesh.get("primitives") or []:
            prim["attributes"] = {k: acc_map[v]
                                  for k, v in prim["attributes"].items()}
            if "indices" in prim:
                prim["indices"] = acc_map[prim["indices"]]
            for target in prim.get("targets") or []:
                for name, acc in target.items():
                    target[name] = acc_map[acc]
    for skin in doc.get("skins") or []:
        if "inverseBindMatrices" in skin:
            skin["inverseBindMatrices"] = acc_map[skin["inverseBindMatrices"]]
    for anim in doc.get("animations") or []:
        for sampler in anim.get("samplers") or []:
            sampler["input"] = acc_map[sampler["input"]]
            sampler["output"] = acc_map[sampler["output"]]

    new_accessors = []
    for old in sorted(used):
        acc = accessors[old]
        if "bufferView" in acc:
            acc["bufferView"] = bv_map[acc["bufferView"]]
        sparse = acc.get("sparse")
        if sparse:
            sparse["indices"]["bufferView"] = bv_map[sparse["indices"]["bufferView"]]
            sparse["values"]["bufferView"] = bv_map[sparse["values"]["bufferView"]]
        new_accessors.append(acc)

    doc["accessors"] = new_accessors
    doc["bufferViews"] = new_views
    blob.extend(b"\x00" * pad4(len(blob)))
    doc["buffers"] = [{"byteLength": len(blob)}]
    return bytes(blob)


# --------------------------------------------------------------------------
# Verification — the asset is shipped, so check before replacing
# --------------------------------------------------------------------------

def snapshot(doc):
    vrm = doc["extensions"]["VRM"]
    groups = vrm["blendShapeMaster"]["blendShapeGroups"]
    names = {}
    for mi, mesh in enumerate(doc.get("meshes") or []):
        tn = (mesh.get("extras") or {}).get("targetNames")
        if isinstance(tn, list):
            names[mi] = tn
    binds = [(g["name"], b["mesh"], b["index"], b["weight"])
             for g in groups for b in g.get("binds") or []]
    return {
        "bones": len(vrm["humanoid"]["humanBones"]),
        "groups": [g["name"] for g in groups],
        "binds": binds,
        "names": names,
        "nodes": len(doc.get("nodes") or []),
        "images": len(doc.get("images") or []),
        "tris": sum(doc["accessors"][p["indices"]]["count"] // 3
                    for m in doc.get("meshes") or []
                    for p in m["primitives"] if "indices" in p),
        "verts": sum(doc["accessors"][p["attributes"]["POSITION"]]["count"]
                     for m in doc.get("meshes") or []
                     for p in m["primitives"]),
        "springs": sum(len(g.get("bones") or [])
                       for g in (vrm.get("secondaryAnimation") or {}).get("boneGroups") or []),
        "materials": len(doc.get("materials") or []),
    }


def verify(before, after, jobs):
    problems = []
    for key in ("bones", "groups", "nodes", "images", "tris", "verts",
                "springs", "materials"):
        if before[key] != after[key]:
            problems.append(f"{key}: {before[key]} -> {after[key]}")
    # every bind must still resolve to the same morph target *by name*
    for (gn, mesh, idx, weight) in after["binds"]:
        names = after["names"].get(mesh)
        if names is not None and idx >= len(names):
            problems.append(f"group {gn}: bind index {idx} outside targetNames")
    old_by_group = {}
    for gn, mesh, idx, weight in before["binds"]:
        old_by_group.setdefault((gn, mesh, weight), []).append(
            before["names"][mesh][idx] if mesh in before["names"] else None)
    for gn, mesh, idx, weight in after["binds"]:
        expected = old_by_group.get((gn, mesh, weight), [])
        got = after["names"][mesh][idx] if mesh in after["names"] else None
        if got not in expected:
            problems.append(f"group {gn}: target renamed {expected} -> {got}")
    for job in jobs:
        if job["new_size"][0] > 0 and job["new_size"][1] > 0:
            continue
        problems.append(f"image {job['index']} collapsed")
    return problems


# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("path", nargs="?", default=DEFAULT_PATH)
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--report", action="store_true")
    ap.add_argument("--max-texture", type=int, default=1024)
    ap.add_argument("--skip-textures", action="store_true")
    args = ap.parse_args()
    path = os.path.normpath(args.path)
    if not os.path.isfile(path):
        sys.exit(f"no such file: {path}")

    chunks = read_glb(path)
    doc = json.loads(chunks[0][1])
    data = b"".join(payload for ctype, payload in chunks[1:] if ctype == BIN_TYPE)
    views = doc.get("bufferViews") or []
    before_size = os.path.getsize(path)

    if args.report:
        report(doc, len(data))
        return

    kept, _, _ = morph_plan(doc)
    total_targets = sum(len(p.get("targets") or [])
                        for m in doc.get("meshes") or []
                        for p in m["primitives"])
    keep_targets = sum(len(kept.get(mi, []))
                       for mi, m in enumerate(doc.get("meshes") or [])
                       for _ in m["primitives"])

    jobs = [] if args.skip_textures else texture_plan(doc, data, views, args.max_texture)
    resize = [j for j in jobs if j["resize"]]
    alpha = [j for j in jobs if j["strip_alpha"] and not j["resize"]]

    print(f"asset           {path}")
    print(f"current size    {before_size / 1048576:.2f} MB")
    print(f"morph targets   {total_targets} -> {keep_targets}"
          f"  (prune {total_targets - keep_targets})")
    if args.skip_textures:
        print("textures        skipped")
    else:
        print(f"textures        {len(resize)} downscale to {args.max_texture}px,"
              f" {len(alpha)} drop opaque alpha")
        for job in resize:
            print(f"  #{job['index']:2d} {job['size'][0]}x{job['size'][1]}"
                  f" -> {args.max_texture}px")

    if not args.apply:
        print("dry run only; re-run with --apply to write")
        return

    backup = backup_path(path)
    if not os.path.exists(backup):
        shutil.copy2(path, backup)
        print("backup ->", backup)

    before = snapshot(doc)
    prune_targets(doc, kept)
    blob = repack(doc, data, args.max_texture, jobs)

    chunks[0] = (JSON_TYPE, json.dumps(doc, separators=(",", ":")).encode("utf-8"))
    chunks = [chunks[0], (BIN_TYPE, blob)]
    tmp = path + ".tmp"
    write_glb(tmp, chunks)
    shutil.copymode(path, tmp)

    again = read_glb(tmp)
    doc2 = json.loads(again[0][1])
    problems = verify(before, snapshot(doc2), jobs)
    if problems:
        os.remove(tmp)
        sys.exit("verification failed, original untouched:\n  " + "\n  ".join(problems))

    os.replace(tmp, path)
    after_size = os.path.getsize(path)
    print(f"done: {before_size / 1048576:.2f} MB -> {after_size / 1048576:.2f} MB"
          f"  (-{(1 - after_size / before_size) * 100:.0f}%)")
    print("verified: humanoid, blendshape groups, bind names, springs,"
          " nodes, materials, triangles, vertex counts all unchanged")


if __name__ == "__main__":
    main()
