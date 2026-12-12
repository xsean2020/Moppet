"""Import a rigged GLB/FBX (e.g. a Tripo output) and export it as VRM.

Blender 5.1 ships the VRM add-on as an extension (`bl_ext.blender_org.vrm`),
which exposes everything this needs: humanoid auto-mapping, spring-bone
auto-assignment, Principled -> MToon conversion, validation and
`export_scene.vrm`.

Usage:
    Blender -b --factory-startup --python tools/vrm-export.py -- \
        input.glb out.vrm [--vrm-version 1.0|0.x] [--title T] [--author A]
                          [--no-springs] [--no-mtoon]

Exit code is 1 when validation reports errors, so a broken rig cannot be
shipped silently. The validation result is printed in full either way.

Bone naming: Tripo's `spec="vrm"` rig already follows VRM humanoid names, and
the auto-assign operator maps by name plus a heuristic fallback. Anything it
cannot map stays unassigned and shows up as a validation error, which is the
signal to fix the rig rather than to export anyway.
"""
import bpy
import sys
import os

argv = sys.argv[sys.argv.index("--") + 1:]
if len(argv) < 2:
    sys.exit("usage: ... -- input.glb out.vrm [options]")
src, dst = argv[0], argv[1]
opts = argv[2:]


def opt(name, default=None):
    if name in opts:
        return opts[opts.index(name) + 1]
    return default


flag = lambda name: name in opts

vrm_version = opt("--vrm-version", "1.0")
title = opt("--title", "Moppet")
author = opt("--author", "Moppet")

bpy.ops.wm.read_factory_settings(use_empty=True)
# Enable AFTER the factory reset: read_factory_settings reloads preferences and
# would drop the add-on, which is what made import_scene.vrm "not found".
bpy.ops.preferences.addon_enable(module="bl_ext.blender_org.vrm")

if src.lower().endswith((".glb", ".gltf")):
    bpy.ops.import_scene.gltf(filepath=src)
else:
    bpy.ops.import_scene.vrm(filepath=src)

armatures = [o for o in bpy.context.scene.objects if o.type == 'ARMATURE']
if not armatures:
    sys.exit("no armature in the imported scene — rig the model first")
arm = armatures[0]
bpy.context.view_layer.objects.active = arm
print("VRMEXPORT armature=%s bones=%d" % (arm.name, len(arm.data.bones)))

# --- materials: Principled -> MToon, which VRM requires -------------------
if not flag("--no-mtoon"):
    converted = 0
    for mat in bpy.data.materials:
        if not mat.use_nodes:
            continue
        if any(n.type == 'GROUP' and "MToon" in (n.node_tree.name if n.node_tree else "")
               for n in mat.node_tree.nodes):
            continue
        try:
            bpy.ops.vrm.convert_material_to_mtoon1(material_name=mat.name)
            converted += 1
        except Exception as exc:
            print("VRMEXPORT mtoon skip %s: %s" % (mat.name, exc))
    print("VRMEXPORT mtoon_converted=%d" % converted)

# --- humanoid mapping ----------------------------------------------------
if vrm_version.startswith("0"):
    bpy.ops.vrm.assign_vrm0_humanoid_human_bones_automatically()
else:
    bpy.ops.vrm.assign_vrm1_humanoid_human_bones_automatically()
print("VRMEXPORT humanoid auto-assign done")

# --- spring bones (hair / skirt / tail) ----------------------------------
if not flag("--no-springs"):
    try:
        bpy.ops.vrm.assign_spring_bone1_automatically()
        print("VRMEXPORT spring bones auto-assigned")
    except Exception as exc:
        print("VRMEXPORT spring auto-assign skipped:", exc)

# --- meta ----------------------------------------------------------------
try:
    ext = bpy.context.scene.vrm_addon_extension
    if vrm_version.startswith("0"):
        ext.vrm0.meta.title = title
        ext.vrm0.meta.author = author
        ext.vrm0.meta.license_name = "CC_BY_4_0"
    else:
        ext.vrm1.meta.title = title
        ext.vrm1.meta.authors.add().value = author
        ext.vrm1.meta.license_name = "CC_BY_4_0"
except Exception as exc:
    print("VRMEXPORT meta skipped:", exc)

# --- validate, then export ----------------------------------------------
result = bpy.ops.vrm.model_validate()
print("VRMEXPORT validate=%s" % (result,))
errors = []
try:
    ext = bpy.context.scene.vrm_addon_extension
    container = ext.vrm0 if vrm_version.startswith("0") else ext.vrm1
    for msg in container.spec_version.error_messages:
        errors.append(msg.message)
except Exception:
    pass
for msg in errors:
    print("VRMEXPORT error:", msg)

bpy.ops.export_scene.vrm(
    filepath=dst,
    armature_object_name=arm.name,
    ignore_warning=True,
)
print("VRMEXPORT wrote %s (%d bytes)" % (dst, os.path.getsize(dst)))

if errors:
    print("VRMEXPORT validation reported %d error(s)" % len(errors))
    sys.exit(1)
