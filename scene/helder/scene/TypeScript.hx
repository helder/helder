package helder.scene;

// helder.scene for TypeScript programs (helder.typescript): what
// helder/scene (scene/helder/scene/index.ts, with its Node, pbr and material)
// exports of helder's Haxe classes. A World of nodes (Node: helder/scene's
// class over a node's handle, its members Script's), cameras, lights,
// meshes (Shapes, Geometry's shapes and Curve3, MeshRenderer, InstancedMesh,
// Sprites) and materials (Material's factories: toon, lambert, unlit...;
// the glTF extensions' fields, drawn by Physical, Transmission), glTF models (Model,
// helder/asset's model(path) loads one; GltfScene), the renderer and its
// post chain (PostProcess: its effects Ssao, Dof, Outline, Lut, Ssr,
// MotionBlur, GodRays, Taa, Smaa; the view buffers they read, ViewBuffers), occlusion
// culling (Occlusion), lines with width and debug drawing
// (Lines, LineRenderer, DebugDraw, the helpers), rays cast at triangles
// (world.raycast: Hit, HitList, RaycastOptions, Bvh), text in the world
// (Text3D), lights at scale and their shadows (ClusteredLights and its
// grid, Clusters; Shadows' atlas, a light's castShadows and shadow), levels
// of detail (Lod, InstanceCulling), indirect light (Environment, prefiltered
// by helder; Sh, LightProbe, ProbeGrid, ReflectionProbe and Probes; Lightmap
// and Lightmaps; AreaLights), input
// actions (InputMap, Bindings), a fixed simulation step, and what a scene is
// drawn with: a window, its device (or a headless one), the app's loop. A
// program imports helder/scene, not this module.
@:typescript("helder/scene", "runtime.d.ts")
@:typescript.classes(helder.scene.World, helder.scene.Camera, helder.scene.Camera.CameraRay, helder.scene.math.Aabb, helder.scene.render.Light, helder.scene.render.Renderer, helder.scene.render.Shadows, helder.scene.render.Fog, helder.scene.render.Material,
	helder.scene.render.Material.UvTransform, helder.scene.render.Physical, helder.scene.render.Transmission,
	helder.scene.render.MeshRenderer, helder.scene.render.Shapes, helder.scene.render.Geometry, helder.scene.render.VertexData, helder.scene.math.Curve3,
	helder.scene.render.InstancedMesh, helder.scene.render.Sprites, helder.scene.render.Model, helder.scene.render.MaterialShader, helder.scene.render.PostProcess,
	helder.scene.render.Ssao, helder.scene.render.Dof, helder.scene.render.Outline, helder.scene.render.Lut, helder.scene.render.ViewBuffers,
	helder.scene.render.Ssr, helder.scene.render.MotionBlur, helder.scene.render.GodRays, helder.scene.render.Taa, helder.scene.render.Smaa,
	helder.scene.render.Occlusion,
	helder.scene.render.Lines, helder.scene.render.LineRenderer, helder.scene.render.DebugDraw, helder.scene.render.Helper, helder.scene.render.AxesHelper,
	helder.scene.render.GridHelper, helder.scene.render.BoundsHelper, helder.scene.render.LightHelper, helder.scene.render.CameraHelper,
	helder.scene.render.SkeletonHelper, helder.scene.render.Hit, helder.scene.render.Hit.HitList, helder.scene.render.Hit.RaycastOptions,
	helder.scene.render.Raycaster, helder.scene.render.Bvh, helder.scene.render.Text3D, helder.scene.render.ClusteredLights, helder.scene.render.Clusters,
	helder.scene.render.Lod, helder.scene.render.InstanceCulling, helder.scene.render.Environment, helder.scene.render.Sh, helder.scene.render.LightProbe,
	helder.scene.render.ProbeGrid, helder.scene.render.ReflectionProbe, helder.scene.render.Probes, helder.scene.render.Lightmap, helder.scene.render.Lightmaps,
	helder.scene.render.AreaLights, helder.scene.input.InputMap,
	helder.scene.input.Bindings, helder.scene.FixedStep, helder.gfx.Device, helder.os.Surface, helder.os.Window, helder.os.App, helder.os.Event, helder.scene.Script)
@:typescript.types(helder.gfx.Texture, helder.gfx.shader.Shader, helder.scene.render.Mesh, helder.gfx.Encoder, helder.os.EventKind, helder.scene.input.Binding, helder.gfx.Feature,
	helder.scene.render.ToneMap, helder.scene.render.Antialias, helder.scene.render.DofMode, helder.scene.render.LineUnits,
	helder.scene.render.LineJoin, helder.scene.render.LineCap, helder.scene.render.LightKind, helder.scene.render.LightmapMode,
	helder.scene.render.SpriteMode, helder.scene.render.MaterialBlend)
@:build(helder.typescript.api.Manifest.build())
class TypeScript {}
