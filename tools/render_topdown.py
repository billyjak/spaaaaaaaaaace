"""
Headless Blender 5.x Top-Down 2.5D Sprite Renderer for SPAAAAAAAAAACE
Renders any .glb / .gltf / .obj / .fbx model from a straight top-down
orthographic camera into two aligned transparent PNGs:
  1. <name>_albedo.png  — Clean flat-lit color + soft ambient occlusion (no directional shadows)
  2. <name>_normal.png  — Top-down tangent-space 3D Normal Map for Godot 2D CanvasTexture

Usage:
  blender --background --python tools/render_topdown.py -- <model.glb> [output_dir] [resolution_px] [yaw_deg]

Example:
  blender --background --python tools/render_topdown.py -- \
    "resources/kenney_spaceKit/Models/GLTF format/craft_racer.glb" \
    resources/test_25d_sprites 512 180
"""

import math
import os
import sys
import bpy
from mathutils import Vector


def parse_args():
    argv = sys.argv
    if "--" not in argv:
        raise SystemExit("Usage: blender --background --python render_topdown.py -- <model_path> [out_dir] [size_px] [yaw_deg]")
    user_args = argv[argv.index("--") + 1 :]
    if len(user_args) < 1:
        raise SystemExit("Missing <model_path> argument after --")
    model_path = os.path.abspath(user_args[0])
    out_dir = os.path.abspath(user_args[1]) if len(user_args) >= 2 else os.path.dirname(model_path)
    size_px = int(user_args[2]) if len(user_args) >= 3 else 512
    yaw_deg = float(user_args[3]) if len(user_args) >= 4 else 0.0
    return model_path, out_dir, size_px, yaw_deg


def clear_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)


def import_model(path: str):
    ext = os.path.splitext(path)[1].lower()
    if ext in (".glb", ".gltf"):
        bpy.ops.import_scene.gltf(filepath=path)
    elif ext == ".obj":
        bpy.ops.wm.obj_import(filepath=path)
    elif ext == ".fbx":
        bpy.ops.import_scene.fbx(filepath=path)
    else:
        raise SystemExit(f"Unsupported format: {ext}")


def get_mesh_objects():
    return [obj for obj in bpy.context.scene.objects if obj.type == "MESH"]


def normalize_and_center(meshes, yaw_deg: float):
    # Create a root empty so rotation/centering preserves parent-child hierarchy cleanly
    root = bpy.data.objects.new("ModelRoot", None)
    bpy.context.scene.collection.objects.link(root)

    top_level = [obj for obj in bpy.context.scene.objects if obj != root and obj.parent is None]
    for obj in top_level:
        obj.parent = root

    root.rotation_euler = (0.0, 0.0, math.radians(yaw_deg))
    bpy.context.view_layer.update()

    # Compute world-space bounding box across all meshes
    min_co = Vector((float("inf"), float("inf"), float("inf")))
    max_co = Vector((float("-inf"), float("-inf"), float("-inf")))
    for obj in meshes:
        for corner in obj.bound_box:
            wc = obj.matrix_world @ Vector(corner)
            min_co.x = min(min_co.x, wc.x)
            min_co.y = min(min_co.y, wc.y)
            min_co.z = min(min_co.z, wc.z)
            max_co.x = max(max_co.x, wc.x)
            max_co.y = max(max_co.y, wc.y)
            max_co.z = max(max_co.z, wc.z)

    center = (min_co + max_co) * 0.5
    root.location -= center
    bpy.context.view_layer.update()

    size = max_co - min_co
    return size


def setup_camera_and_render(size_vec: Vector, size_px: int):
    scene = bpy.context.scene
    # Use Cycles CPU (rock-solid headlessly without needing a display/OpenGL context!)
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 64
    scene.cycles.use_denoising = True
    scene.cycles.max_bounces = 4
    scene.cycles.diffuse_bounces = 2
    scene.cycles.glossy_bounces = 2

    scene.render.resolution_x = size_px
    scene.render.resolution_y = size_px
    scene.render.resolution_percentage = 100
    scene.render.film_transparent = True
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGBA"
    scene.render.image_settings.color_depth = "8"

    # Orthographic camera looking straight down -Z (world +Y = sprite UP / nose direction!)
    cam_data = bpy.data.cameras.new("TopDownOrtho")
    cam_data.type = "ORTHO"
    span = max(size_vec.x, size_vec.y, 0.1)
    cam_data.ortho_scale = span * 1.18  # Comfortable padding so bevels never clip edges
    cam_data.clip_start = 0.05
    cam_data.clip_end = 500.0

    cam_obj = bpy.data.objects.new("TopDownOrtho", cam_data)
    bpy.context.scene.collection.objects.link(cam_obj)
    cam_obj.location = (0.0, 0.0, max(size_vec.z * 3.0, 10.0))
    cam_obj.rotation_euler = (0.0, 0.0, 0.0)
    scene.camera = cam_obj

    # Soft uniform overhead world lighting for clean Albedo + subtle crevice AO (no side shadows!)
    world = bpy.data.worlds.new("FlatAlbedoWorld")
    scene.world = world
    world.use_nodes = True
    nt = world.node_tree
    nt.nodes.clear()
    bg = nt.nodes.new("ShaderNodeBackground")
    bg.inputs["Color"].default_value = (1.0, 1.0, 1.0, 1.0)
    bg.inputs["Strength"].default_value = 0.78
    out = nt.nodes.new("ShaderNodeOutputWorld")
    nt.links.new(bg.outputs["Background"], out.inputs["Surface"])

    # Gentle overhead fill lamp directly along camera axis (zero directional rotation bias!)
    light_data = bpy.data.lights.new("OverheadFill", type="AREA")
    light_data.energy = 8.0 * span * span
    light_data.size = span * 2.5
    light_obj = bpy.data.objects.new("OverheadFill", light_data)
    bpy.context.scene.collection.objects.link(light_obj)
    light_obj.location = (0.0, 0.0, max(size_vec.z * 2.5, 8.0))
    light_obj.rotation_euler = (0.0, 0.0, 0.0)


def build_normal_override_material():
    """
    Encodes world-space top-down surface normal into a standard 2D normal map:
      R = 0.5 + 0.5 * N.x   (right = bright red)
      G = 0.5 + 0.5 * N.y   (up in OpenGL normal map; Godot 2D maps +Y cleanly)
      B = 0.5 + 0.5 * N.z   (pointing straight up toward camera = 1.0 -> (128, 128, 255))
    Rendered with Raw color management + Emission shader so values are mathematically exact!
    """
    mat = bpy.data.materials.new("TopDownNormalMat")
    mat.use_nodes = True
    nt = mat.node_tree
    nt.nodes.clear()

    geom = nt.nodes.new("ShaderNodeNewGeometry")
    sep = nt.nodes.new("ShaderNodeSeparateXYZ")
    comb = nt.nodes.new("ShaderNodeCombineXYZ")

    # Map [-1, 1] -> [0, 1] for X, Y, Z (using Godot 2D / OpenGL normal map convention)
    def remap_axis(src_socket, invert=False):
        mul = nt.nodes.new("ShaderNodeMath")
        mul.operation = "MULTIPLY"
        mul.inputs[1].default_value = -0.5 if invert else 0.5
        add = nt.nodes.new("ShaderNodeMath")
        add.operation = "ADD"
        add.inputs[1].default_value = 0.5
        nt.links.new(src_socket, mul.inputs[0])
        nt.links.new(mul.outputs["Value"], add.inputs[0])
        return add.outputs["Value"]

    nt.links.new(geom.outputs["Normal"], sep.inputs["Vector"])
    # In Godot 2D: +X = right, +Y = down (screen space) -> flip Blender +Y (up) to -Y (down)
    rx = remap_axis(sep.outputs["X"], invert=False)
    ry = remap_axis(sep.outputs["Y"], invert=True)
    rz = remap_axis(sep.outputs["Z"], invert=False)
    nt.links.new(rx, comb.inputs["X"])
    nt.links.new(ry, comb.inputs["Y"])
    nt.links.new(rz, comb.inputs["Z"])

    emis = nt.nodes.new("ShaderNodeEmission")
    emis.inputs["Strength"].default_value = 1.0
    nt.links.new(comb.outputs["Vector"], emis.inputs["Color"])

    out = nt.nodes.new("ShaderNodeOutputMaterial")
    nt.links.new(emis.outputs["Emission"], out.inputs["Surface"])
    return mat


def main():
    model_path, out_dir, size_px, yaw_deg = parse_args()
    os.makedirs(out_dir, exist_ok=True)
    base_name = os.path.splitext(os.path.basename(model_path))[0]

    clear_scene()
    import_model(model_path)
    meshes = get_mesh_objects()
    if not meshes:
        raise SystemExit(f"No mesh objects found in {model_path}")

    size_vec = normalize_and_center(meshes, yaw_deg)
    setup_camera_and_render(size_vec, size_px)

    scene = bpy.context.scene

    # --- PASS 1: Clean Albedo PNG ---
    albedo_path = os.path.join(out_dir, f"{base_name}_albedo.png")
    scene.view_settings.view_transform = "Standard"
    scene.view_settings.look = "None"
    scene.render.filepath = albedo_path
    bpy.ops.render.render(write_still=True)

    # --- PASS 2: Exact Top-Down Normal Map PNG ---
    normal_path = os.path.join(out_dir, f"{base_name}_normal.png")
    normal_mat = build_normal_override_material()
    bpy.context.view_layer.material_override = normal_mat
    scene.cycles.samples = 16
    scene.view_settings.view_transform = "Raw"
    scene.render.filepath = normal_path
    bpy.ops.render.render(write_still=True)

    print(f"RENDERED OK:\n  Albedo: {albedo_path}\n  Normal: {normal_path}\n  Model size (m): {size_vec}")


if __name__ == "__main__":
    main()
