"""Render flat orthographic turnaround views of a VRM/GLB for Tripo references.

Tripo's multiview input wants clean, evenly lit, fully opaque character views.
Two things get in the way with a VRM import:

1. MToon/KHR_materials_unlit arrives as a half-transparent shader, so a lit
   Cycles render comes out washed out and the face goes dark.
2. Guessing a camera position leaves the character tiny and off-centre.

So every material is rebuilt as flat emission from its base colour texture
(that is what MToon unlit looks like in the app anyway), the view transform is
switched to Standard so colours are not tone-mapped, and each camera is framed
from the projected bounds of the actual geometry.

Usage:
    Blender -b --factory-startup --python tools/render-vrm-views.py -- \
        model.glb outdir [size]

Writes front.png, back.png, left.png, right.png.
Blender's glTF importer maps the VRM 0.x forward axis (-Z) onto +Y, so the
character faces +Y and its own left hand sits at -X.
"""
import bpy
import sys
import os
import math
from mathutils import Vector

argv = sys.argv[sys.argv.index("--") + 1:]
src, outdir = argv[0], argv[1]
size_px = int(argv[2]) if len(argv) > 2 else 1024
os.makedirs(outdir, exist_ok=True)

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src)

meshes = [o for o in bpy.context.scene.objects if o.type == 'MESH']
# The shipped VRM carries a stray unparented 42-vert "Icosphere" (radius 1,
# no material). It is not reachable from the glTF scene roots but Blender
# imports it anyway, and it doubled the framing bounds.
meshes = [o for o in meshes if not o.name.lower().startswith("icosphere")]


def base_color_image(mat):
    """The image feeding base colour, whatever shape the import produced."""
    if not mat.use_nodes:
        return None
    nodes = mat.node_tree.nodes
    for link in mat.node_tree.links:
        if link.to_node.type == 'BSDF_PRINCIPLED' and link.to_socket.name == 'Base Color':
            if link.from_node.type == 'TEX_IMAGE':
                return link.from_node.image
    img = next((n for n in nodes if n.type == 'TEX_IMAGE' and n.image), None)
    return img.image if img else None


# --- flat emission, opaque, base colour only ------------------------------
for mat in bpy.data.materials:
    mat.use_nodes = True
    tree = mat.node_tree
    image = base_color_image(mat)      # read BEFORE the tree is cleared
    tree.nodes.clear()
    out = tree.nodes.new("ShaderNodeOutputMaterial")
    emit = tree.nodes.new("ShaderNodeEmission")
    emit.inputs["Strength"].default_value = 1.0
    if image is not None:
        tex = tree.nodes.new("ShaderNodeTexImage")
        tex.image = image
        tex.interpolation = 'Linear'
        tree.links.new(tex.outputs["Color"], emit.inputs["Color"])
    else:
        emit.inputs["Color"].default_value = (0.8, 0.8, 0.8, 1)
    tree.links.new(emit.outputs["Emission"], out.inputs["Surface"])
    mat.blend_method = 'OPAQUE'

# --- gather world-space vertices once ------------------------------------
# bound_box lies for skinned meshes (it can cover rest-pose or helper
# geometry), which is what made the first framing crop the character into the
# top half. Read the evaluated vertices instead.
depsgraph = bpy.context.evaluated_depsgraph_get()
world_pts = []
for obj in meshes:
    ev = obj.evaluated_get(depsgraph)
    mesh = ev.to_mesh()
    mw = ev.matrix_world
    step = max(1, len(mesh.vertices) // 4000)   # 4k samples is plenty
    for i in range(0, len(mesh.vertices), step):
        world_pts.append(mw @ mesh.vertices[i].co)
    ev.to_mesh_clear()
mn = Vector((min(p[i] for p in world_pts) for i in range(3)))
mx = Vector((max(p[i] for p in world_pts) for i in range(3)))
center = (mn + mx) / 2
extent = mx - mn
print("VIEWS bounds=%s center=%s" % (tuple(round(v, 3) for v in extent),
                                     tuple(round(v, 3) for v in center)))

cam_data = bpy.data.cameras.new("cam")
cam_data.type = 'ORTHO'
cam = bpy.data.objects.new("cam", cam_data)
bpy.context.scene.collection.objects.link(cam)
bpy.context.scene.camera = cam

for o in bpy.context.scene.objects:
    if o.type == 'MESH' and o not in meshes:
        o.hide_render = True

world = bpy.data.worlds.new("w")
world.use_nodes = True
world.node_tree.nodes["Background"].inputs[0].default_value = (0.88, 0.88, 0.90, 1)
world.node_tree.nodes["Background"].inputs[1].default_value = 1.0
bpy.context.scene.world = world

scene = bpy.context.scene
scene.render.engine = 'CYCLES'
scene.cycles.device = 'CPU'
scene.cycles.samples = 8           # emission only: no light transport needed
scene.cycles.use_denoising = False
scene.render.resolution_x = size_px
scene.render.resolution_y = size_px
scene.render.film_transparent = False
scene.render.image_settings.file_format = 'PNG'
scene.view_settings.view_transform = 'Standard'
scene.view_settings.look = 'None'


def frame(direction):
    """Aim the camera and fit the projected bounds into the square frame."""
    cam.location = center + direction * (max(extent) * 4)
    look = (center - cam.location).normalized()
    cam.rotation_euler = look.to_track_quat('-Z', 'Y').to_euler()
    bpy.context.view_layer.update()

    inv = cam.matrix_world.inverted()
    local = [inv @ p for p in world_pts]
    xs = [p.x for p in local]
    ys = [p.y for p in local]
    width = max(xs) - min(xs)
    height = max(ys) - min(ys)
    cam_data.ortho_scale = max(width, height) * 1.08
    # shift so the projected centre lands on the frame centre
    shift_x = (max(xs) + min(xs)) / 2
    shift_y = (max(ys) + min(ys)) / 2
    cam.location += cam.matrix_world.to_3x3() @ Vector((shift_x, shift_y, 0))


views = {
    "front": Vector((0, 1, 0)),
    "back": Vector((0, -1, 0)),
    "left": Vector((-1, 0, 0)),
    "right": Vector((1, 0, 0)),
}
for name, direction in views.items():
    frame(direction)
    scene.render.filepath = os.path.join(outdir, name + ".png")
    bpy.ops.render.render(write_still=True)
    print("VIEWS wrote", scene.render.filepath,
          "ortho=%.3f" % cam_data.ortho_scale)
