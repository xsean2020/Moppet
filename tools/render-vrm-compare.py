import bpy
import sys
import os
import math
from mathutils import Vector

argv = sys.argv[sys.argv.index("--") + 1:]
src, out = argv[0], argv[1]

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src)

meshes = [o for o in bpy.context.scene.objects if o.type == 'MESH']
print("RENDER meshes=%d" % len(meshes))
keys = 0
for o in meshes:
    if o.data.shape_keys:
        n = len(o.data.shape_keys.key_blocks) - 1
        keys += n
        print("RENDER shapekeys %s=%d" % (o.name, n))
print("RENDER total_shapekeys=%d" % keys)

# bounds in world space
mn = Vector((1e9, 1e9, 1e9))
mx = Vector((-1e9, -1e9, -1e9))
for o in meshes:
    for c in o.bound_box:
        w = o.matrix_world @ Vector(c)
        mn = Vector((min(mn[i], w[i]) for i in range(3)))
        mx = Vector((max(mx[i], w[i]) for i in range(3)))
center = (mn + mx) / 2
size = max((mx - mn).x, (mx - mn).y, (mx - mn).z)
print("RENDER bounds=%s size=%.4f" % (tuple(round(v, 4) for v in (mx - mn)), size))

cam_data = bpy.data.cameras.new("cam")
cam = bpy.data.objects.new("cam", cam_data)
bpy.context.scene.collection.objects.link(cam)
cam_data.lens = 85
dist = size * 2.6
cam.location = center + Vector((0, -dist, 0))
cam.rotation_euler = (math.radians(90), 0, 0)
bpy.context.scene.camera = cam

key = bpy.data.objects.new("key", bpy.data.lights.new("key", 'AREA'))
key.data.energy = 900 * size
key.data.size = size * 2
key.location = center + Vector((-size, -size * 1.6, size * 1.2))
key.rotation_euler = (math.radians(58), 0, math.radians(-28))
bpy.context.scene.collection.objects.link(key)

fill = bpy.data.objects.new("fill", bpy.data.lights.new("fill", 'AREA'))
fill.data.energy = 320 * size
fill.data.size = size * 2
fill.location = center + Vector((size * 1.4, -size * 1.4, size * 0.4))
fill.rotation_euler = (math.radians(75), 0, math.radians(40))
bpy.context.scene.collection.objects.link(fill)

world = bpy.data.worlds.new("w")
world.use_nodes = True
world.node_tree.nodes["Background"].inputs[0].default_value = (0.05, 0.05, 0.06, 1)
world.node_tree.nodes["Background"].inputs[1].default_value = 1.0
bpy.context.scene.world = world

scene = bpy.context.scene
scene.render.engine = 'CYCLES'
scene.cycles.device = 'CPU'
scene.cycles.samples = 24
scene.cycles.use_denoising = True
scene.render.resolution_x = 720
scene.render.resolution_y = 900
scene.render.film_transparent = False
scene.render.image_settings.file_format = 'PNG'
scene.render.filepath = out
bpy.ops.render.render(write_still=True)
print("RENDER wrote %s" % out)
