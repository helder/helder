// helder.scene for TypeScript: a World of Nodes (helder/scene/README.md),
// cameras, lights, meshes and materials, glTF models, the renderer, input
// actions, and what a scene is drawn with (a window, its device, the app's
// loop: runtime.d.ts, helder's Haxe classes), with Node, a class of
// the program's over a node's handle:
//
//   import {World, Camera, Light, Renderer} from "helder/scene";
import {Window} from "helder/app";
import {Device} from "helder/gfx";
//   import {vec3} from "helder/gfx";
//
//   const world = new World("demo");
//   const eye = world.node("eye");
//   const camera = Camera.attach(eye, Camera.perspective(0.8, 0.1, 100));
//   eye.position = vec3(0, 1, 4);            // Vec3 and Quat: helder/gfx's values
//   eye.lookAt(vec3(0, 0, 0));
//   Light.attach(world.node("lamp"), Light.pointLight(vec3(1, 0.8, 0.6), 6, 8));
//
// A node is its world's handle (Haxe's helder.scene.Node, an Int): a Node
// is an object of that id, made where helder gives one (world.node(...),
// camera.node, model.instantiate(...)) and read where helder takes one, so
// two Nodes of the same node are equal by equals(), not by ===. NONE's is
// a Node of id 0 (isNone: the root's parent, find's nothing).
//
// material(pbr.with({...})) is a material's own shader, Haxe's
// MaterialShader.material (helder/scene/render/MaterialShader.hx): pbr,
// the standard material's slot object (./pbr.ts, PbrShader.hx's), with some
// of its slots replaced, a definition compiled with the program into the
// variants the renderer draws with; a slot's parameters that are not the
// stages' are blocks of the material's own (params: their writers):
//
//   type GlowParams = {color: Vec4, time: Vec4};
//   const Glow = material(pbr.with({
//     emissive: (s: PbrSurface, p: {glow: GlowParams}) => p.glow.color.xyz.mul(sin(p.glow.time.x).mul(0.4).add(0.6)),
//   }));
//   const bytes = new Uint8Array(32);
//   Glow.apply(orb, {glow: bytes});          // orb.shader, its block
//   Glow.params.glow.write({color: vec4(1, 0.5, 0.2, 1), time: vec4(t, 0, 0, 0)}, bytes);
import {Script} from './Script.hx';
import {MaterialShader} from './render/MaterialShader.hx';
import {type Material} from './render/Material.hx';
import {UniformWriter, TextureSlot} from "helder/gfx";
import type {Params, Slots, SlotsDef, ShaderCode, VertexBufferLayout, UniformBlock, TextureBinding} from "helder/gfx";
import type {Mat4, Quat, Vec3} from "helder/core";
import type {World} from './World.hx';


export {Mesh} from './render/Mesh.hx';
export {Binding} from './input/Binding.hx';
export {World} from './World.hx';
export {Camera, CameraRay} from './Camera.hx';
export {Light} from './render/Light.hx';
export {Renderer} from './render/Renderer.hx';
export {Shadows} from './render/Shadows.hx';
export {Fog} from './render/Fog.hx';
export {Material, UvTransform} from './render/Material.hx';
export {Physical} from './render/Physical.hx';
export {Transmission} from './render/Transmission.hx';
export {MeshRenderer} from './render/MeshRenderer.hx';
export {Shapes} from './render/Shapes.hx';
export {Geometry} from './render/Geometry.hx';
export {VertexData} from './render/VertexData.hx';
export {Curve3} from './math/Curve3.hx';
export {InstancedMesh} from './render/InstancedMesh.hx';
export {Sprites} from './render/Sprites.hx';
export {Model} from './render/Model.hx';
export {PostProcess} from './render/PostProcess.hx';
export {Ssao} from './render/Ssao.hx';
export {Dof} from './render/Dof.hx';
export {Outline} from './render/Outline.hx';
export {Lut} from './render/Lut.hx';
export {ViewBuffers} from './render/ViewBuffers.hx';
export {Ssr} from './render/Ssr.hx';
export {MotionBlur} from './render/MotionBlur.hx';
export {GodRays} from './render/GodRays.hx';
export {Taa} from './render/Taa.hx';
export {Smaa} from './render/Smaa.hx';
export {Occlusion} from './render/Occlusion.hx';
export {Lines} from './render/Lines.hx';
export {LineRenderer} from './render/LineRenderer.hx';
export {DebugDraw} from './render/DebugDraw.hx';
export {Helper} from './render/Helper.hx';
export {AxesHelper} from './render/AxesHelper.hx';
export {GridHelper} from './render/GridHelper.hx';
export {BoundsHelper} from './render/BoundsHelper.hx';
export {LightHelper} from './render/LightHelper.hx';
export {CameraHelper} from './render/CameraHelper.hx';
export {SkeletonHelper} from './render/SkeletonHelper.hx';
export {Hit, HitList, RaycastOptions} from './render/Hit.hx';
export {Raycaster} from './render/Raycaster.hx';
export {Bvh} from './render/Bvh.hx';
export {Text3D} from './render/Text3D.hx';
export {ClusteredLights} from './render/ClusteredLights.hx';
export {Clusters} from './render/Clusters.hx';
export {Lod} from './render/Lod.hx';
export {InstanceCulling} from './render/InstanceCulling.hx';
export {Environment} from './render/Environment.hx';
export {Sh} from './render/Sh.hx';
export {LightProbe} from './render/LightProbe.hx';
export {ProbeGrid} from './render/ProbeGrid.hx';
export {ReflectionProbe} from './render/ReflectionProbe.hx';
export {Probes} from './render/Probes.hx';
export {Lightmap} from './render/Lightmap.hx';
export {Lightmaps} from './render/Lightmaps.hx';
export {AreaLights} from './render/AreaLights.hx';
export {InputMap} from './input/InputMap.hx';
export {Bindings} from './input/Bindings.hx';
export {FixedStep} from './FixedStep.hx';
export {Aabb} from './math/Aabb.hx';
export {Scene} from './view/Script.hx';
export {Device, Encoder} from 'helder/gfx'
export type {Feature, Texture} from 'helder/gfx'
export {Surface} from 'helder/gfx'
export {Window, App} from 'helder/app'
export {Event} from 'helder/core'
export type {EventKind} from 'helder/core'
export type {MaterialShader} from './render/MaterialShader.hx';
export type {BoxOptions, CapsuleOptions, CircleOptions, ConeOptions, CylinderOptions, LatheOptions, PlaneOptions, RingOptions, SphereOptions, TorusKnotOptions, TorusOptions, TubeOptions} from './render/Geometry.hx';
export type {ClusteredOptions} from './render/ClusteredLights.hx';
export type {ExtrudeOptions, TextGeometryOptions} from './render/Extrude.hx';
export type {LocalShadowsOptions} from './render/LocalShadows.hx';
export type {Frames} from './math/Curve3.hx';
export type {GodRaysOptions} from './render/GodRays.hx';
export type {GridOptions} from './render/GridHelper.hx';
export type {LightShadow} from './render/Light.hx';
export type {LinesOptions} from './render/Lines.hx';
export type {LodLevel} from './render/Lod.hx';
export type {MatcapOptions, MaterialOptions, PhongOptions, ToonOptions} from './render/Material.hx';
export type {MotionBlurOptions} from './render/MotionBlur.hx';
export type {SmaaOptions} from './render/Smaa.hx';
export type {SpritesOptions} from './render/Sprites.hx';
export type {SsaoOptions} from './render/Ssao.hx';
export type {SsrOptions} from './render/Ssr.hx';
export type {TaaOptions} from './render/Taa.hx';
export type {Text3DOptions} from './render/Text3D.hx';
export type {ToneMap} from './render/ToneMap.hx';
export type {Antialias} from './render/Antialias.hx';
export type {DofMode} from './render/DofMode.hx';
export type {LineUnits} from './render/LineUnits.hx';
export type {LineJoin} from './render/LineJoin.hx';
export type {LineCap} from './render/LineCap.hx';
export type {LightKind} from './render/LightKind.hx';
export type {LightmapMode} from './render/LightmapMode.hx';
export type {SpriteMode} from './render/SpriteMode.hx';
export type {MaterialBlend} from './render/MaterialBlend.hx';
export {
	pbr, pbrColor, pbrAlpha, pbrNormal, pbrRoughness, pbrMetalness, pbrEmissive, pbrPosition, pbrDirect, pbrIndirect, reflectance, litSurface, daylight,
	sunLight, localLight, ambientAt, physicalDirect, physicalIndirect, physicalMetalness, physicalRoughness, physicalEmissive, uvSetOf, layerMap, iorF0,
	iridescent, type Pbr, type PbrVertex, type PbrVaryings, type LitSurface, type LightSample, type IndirectLight,
	type PbrFrame, type PbrObject, type PbrMaterial, type PbrSkinInfo, type PbrVertexParams, type PbrFragmentParams, type PbrOptions, type PbrPrepass,
	type PbrSurface, type PbrPoint,
} from "./pbr";
// the shading models' slot objects (./shading.ts, helder.scene.render.shading's)
export {
	lambert, lambertDirect, lambertIndirect, toon, toonDirect, toonIndirect, ramp, phong, phongDirect, phongShininess, unlit, unlitShade, toView,
	matcap, matcapColor, normals, normalsColor, depth, depthColor, type Unlit, type UnlitOptions,
} from "./shading";

// a material's own shader (material(...)): the renderer's MaterialShader, the
// writers of its own blocks (and its textures' slots), and apply(m, blocks),
// which sets it on a material with its blocks' bytes by their names
export type MaterialOf<P> = {
	readonly shader: MaterialShader,
	readonly params: Params<P>,
	// (each variant's code and layout, as MaterialShader's: plain, normal mapped, skinned, instanced, instanced and normal mapped; null: a slot object without normalMap's)
	readonly variants: readonly (MaterialVariant | null)[],
	// its blocks: their parameters' names, their slots in each variant
	readonly blocks: readonly {name: string, bindings: number[]}[],
	apply(m: Material, blocks: {readonly [K in keyof P]?: Uint8Array}): void,
};

export type MaterialVariant = {
	readonly vertexCode: ShaderCode, readonly fragmentCode: ShaderCode, readonly layout: VertexBufferLayout[], readonly uniforms: UniformBlock[],
	readonly textures: TextureBinding[],
};

/** @definition material */
export function material<D extends SlotsDef, X>(def: Slots<D, X>): MaterialOf<X>
export function material<D extends SlotsDef, X>(
  def: Slots<D, X>, generated?: string
): MaterialOf<X> {
	if (generated === undefined) throw new Error("material: a definition, compiled by helder's compiler (its slot object static)");
	const g = JSON.parse(generated);
	const params: {[parameter: string]: UniformWriter<any> | TextureSlot} = {};
	for (const b of g.variants[0].params) params[b.param] = b.texture !== undefined ? new TextureSlot(b.texture.name, b.texture.binding) : new UniformWriter<any>(b.block, b.fields);
	const shader = MaterialShader.script(generated);
	return {
		shader,
		params: params as any,
		variants: g.variants.map((v: any) => v === null ? null : ({vertexCode: v.vertexCode, fragmentCode: v.fragmentCode, layout: v.layout, uniforms: v.uniforms, textures: v.textures})),
		blocks: g.blocks,
		apply(m: Material, blocks: {[name: string]: Uint8Array | undefined}) {
			m.shader = shader;
			for (const name of Object.keys(blocks)) {
				const bytes = blocks[name];
				if (bytes !== undefined) Script.materialBlock(m, name, bytes);
			}
		},
	};
}

export class Node {
	constructor(readonly id: number) {}
	get world(): World {
		return Script.world(this);
	}
	get isNone(): boolean {
		return this.id === 0;
	}
	// not disposed (every other access to a disposed node throws)
	get valid(): boolean {
		return this.id !== 0 && Script.valid(this);
	}
	get name(): string {
		return Script.name(this);
	}
	set name(v: string) {
		Script.setName(this, v);
	}
	get position(): Vec3 {
		return Script.position(this);
	}
	set position(v: Vec3) {
		Script.setPosition(this, v);
	}
	get rotation(): Quat {
		return Script.rotation(this);
	}
	set rotation(v: Quat) {
		Script.setRotation(this, v);
	}
	get scale(): Vec3 {
		return Script.scale(this);
	}
	set scale(v: Vec3) {
		Script.setScale(this, v);
	}
	// hidden: neither it nor what is below it is drawn
	get visible(): boolean {
		return Script.visible(this);
	}
	set visible(v: boolean) {
		Script.setVisible(this, v);
	}
	// NONE's for the root (and a node taken out of the tree)
	get parent(): Node {
		return Script.parent(this);
	}
	add(child: Node): Node {
		return Script.add(this, child);
	}
	// out of its parent (it and what is below it no longer drawn or reached from the root)
	detach(): void {
		Script.detach(this);
	}
	children(): Node[] {
		return Script.children(this).map(id => new Node(id));
	}
	localMatrix(): Mat4 {
		return Script.localMatrix(this);
	}
	// cached until a transform above it changes
	worldMatrix(): Mat4 {
		return Script.worldMatrix(this);
	}
	worldPosition(): Vec3 {
		return Script.worldPosition(this);
	}
	setMatrix(m: Mat4): void {
		Script.setMatrix(this, m);
	}
	// turned so that its -z looks at target (a point in its parent's space)
	lookAt(target: Vec3, up?: Vec3): void {
		if (up === undefined) Script.lookAt(this, target);
		else Script.lookAtUp(this, target, up);
	}
	// the first node named name, this one or below it (depth first)
	find(name: string): Node {
		return Script.find(this, name);
	}
	// whether it and all its ancestors are visible
	shown(): boolean {
		return Script.shown(this);
	}
	// it and what is below it removed from the world (their components too)
	dispose(): void {
		Script.dispose(this);
	}
	equals(other: Node): boolean {
		return this.id === other.id;
	}
}
