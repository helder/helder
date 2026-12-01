//
// Generated from helder's Haxe types (helder.tsc.api.Declarations: node
// tools/helder/tsc/api/declarations.mjs); edit the Haxe, not this file.
import type {Surface} from "helder/app";
import type {Vec4} from "helder/core";

declare const __haxe: {Device: "helder.gfx.Device", __module: "helder.lib.Gfx"};

// Records a frame's passes: one per device, reused (no allocation per frame),
// into the device's commands, run at each pass's end (Device). What it
// records is counted in FrameCounts.
export declare class Encoder {
	private readonly encoder: never;
}

// What a device has beyond the render stages every back end has
// (Device.has): the compute tier. WebGPU, Metal, D3D11 (feature level
// 11_0: cs_5_0) and GL ES 3.1 (Android's floor) have the first three, and
// some of them Subgroups; WebGL2 and a GL ES 3.0 context none, the render
// stages' path (helder.scene's fallbacks) staying theirs.
export type Feature = "compute" | "storage-textures" | "indirect" | "subgroups";

// a handle (Buffer); TypeScript's a number of its own kind
export type Texture = number & {readonly textureBrand: never};

// A shader: what shader({vertex, fragment}) makes (ShaderMath.shader, a
// definition: README.md in tools/helder/compiler), its stages' functions
// compiled at build time:
//
//   @:structInit @:publicFields class Vertex { var pos:Vec2; var color:Vec3; }
//   @:structInit @:publicFields class Varyings { var pos:Vec4; var color:Vec3; }
//
//   final TriangleShader = shader({
//     vertex: function(v:Vertex):Varyings return {pos: position(vec4(v.pos, 0, 1)), color: v.color},
//     fragment: function(i:Varyings):Vec4 return vec4(i.color, 1)
//   });
//   device.createPipeline(TriangleShader.pipeline({topology: Triangles}));
//
// The vertex function takes a vertex (its fields are the vertex buffer's
// attributes, in order) and returns the varyings, one of them built
// position(...): the clip-space position; the fragment function takes the
// same varyings (its first parameter's type may be left out) and returns
// the colour. Either may take one more parameter, an object of parameters
// (an anonymous structure: function(i:Varyings, p:{cam:Camera, image:Texture2D})),
// whose fields, read as p.cam, are uniform blocks (structs of scalars,
// vectors and matrices) and textures (Texture2D, read with sample(t, uv)),
// each at a slot (Encoder.setUniforms, setTexture): 0, 1, ... in order of
// appearance, the vertex stage's first, a block shared by both stages (the
// same struct) or a texture (the same name) once. Structs
// are @:structInit classes (objects in CPU code, whose math-type fields are
// stored inline, so that vertex Arrays hold them as they are) or typedefs
// of anonymous structures. The functions they call are any static or
// module-level functions of the same kinds of values (helpers, as the
// stages are: they run as CPU code too). The shader has:
//
//   vertexCode, fragmentCode   the stages' ShaderCode, in the languages of
//                              the target (-D helder.gfx.shaders=glsl,wgsl,msl,hlsl
//                              or all to choose)
//   layout                     the vertex buffer's layout (Float32 attributes,
//                              packed in the vertex type's order)
//   uniforms                   the uniform blocks: name, binding (the slot), size (std140)
//   textures                   the textures: the parameter's name, binding (the slot)
//   pipeline(?options)         a PipelineDesc of all three (Device.createPipeline
//                              compiles the code)
//   vertexBytes(vertices)      the vertex buffer's contents
//   params.<name>              a field of the stages' objects of parameters:
//                              a uniform block's writer (UniformWriter:
//                              .write(u, bytes, offset), std140) or a
//                              texture's slot (TextureSlot: .binding)
//   vertex, fragment           the stages as CPU code
//   uniformBytes(), uniformBinding, bind(encoder)
//                              the block of the uniform(...)s the stages
//                              read (ShaderMath.uniform), their values now
//
// (Each shader is a class of its own extending Shader, made by the
// definition beside its module: <Module>_<name>, its stages' fields of
// their exact function types, which hxmc calls directly.)
//
// The conventions, the same on every back end (WebGPU's, D3D's and
// Metal's; the GLSL makes GL match): the position is in clip space, x
// right and y up, z from 0 (near) to w (far), its front faces counter-
// clockwise; in the fragment stage it is the fragment's position in pixels
// from the target's top left (pixel centres at .5) and its depth (0..1) in
// z; a texture's v = 0 is its first row, the top (TextureDesc), and
// readPixels returns rows top to bottom. Mat4's perspective and
// orthographic projections map to this clip space.
export declare class Shader<V, P> {
	private readonly shader: never;
}

// a pass's colour target: the frame's, or a render target
// (TextureDesc.renderTarget) of the pipelines' colorFormat; a multisampled
// texture (TextureDesc.samples) resolved at the pass's end into resolve, a
// single-sampled render target of its size and format; clear's the raw
// values the format stores (linear, any range)
export type ColorTarget = { load: number; clear?: Vec4; texture?: Texture; resolve?: Texture; layer?: number };

// a pass's depth buffer (0 near, 1 far), cleared to clear (default 1) or
// kept: the device's (of the frame's size), or in a pass into a texture a
// depth texture of its size (Depth16, Depth32F), the pipelines' depthFormat
export type DepthTarget = { load: number; clear?: number; texture?: Texture };

// built once and reused each frame. A pass into the frame has the device's
// depth buffer (depth: null keeps its contents); a pass into a texture
// (colors[0].texture) has a depth buffer only when depth names a texture.
// queries: the occlusion queries its draws may count into
// (Encoder.beginQuery; WebGPU's pass names its query set when it begins)
export type PassDesc = { colors: ColorTarget[]; depth?: DepthTarget; queries?: number };

export type PipelineDesc = { vertex?: number; fragment?: number; program?: { vertex: ShaderCode; fragment: ShaderCode }; layout: VertexBufferLayout[]; topology?: number; cull?: number; blend?: number; depthCompare?: number; depthWrite?: boolean; colorFormat?: number; depthFormat?: number; samples?: number };

// A resource a shader reads at a slot, set at draw time (Encoder.setUniforms,
// setTexture; a compute stage's setStorage, setStorageTexture too): name is
// the GLSL's (a uniform block's or a sampler2D's), since GLSL ES 3.00 has no
// layout(binding) and the GL back end binds them by name
// (glUniformBlockBinding, glUniform1i; a compute stage's GLSL ES 3.10 has
// layout(binding)); WebGPU makes its bind group layout of the kinds. A
// shader definition lists them in ShaderCode.bindings.
export type ShaderBinding = { name: string; slot: number; kind: number; size?: number; index?: number; format?: number; dimension?: number };

// The shader's source for each kind of back end: emitted by a shader
// definition (helder.gfx.shader.Shader: its vertexCode and fragmentCode, in
// the target's languages only), or written by hand. GL (also on
// WebGL2): GLSL ES 3.00 (`#version 300 es`), vertex inputs at
// `layout(location = n)`. Metal: MSL, the entry point named main0 (as
// SPIRV-Cross names it), vertex inputs `[[attribute(n)]]` of a
// `[[stage_in]]` struct. D3D11: HLSL (shader model 5.0, or 4.0 on older
// devices), the entry point named main, vertex inputs at semantic
// `TEXCOORD<n>` (as SPIRV-Cross names them). WebGPU: WGSL, the entry point
// named main, vertex inputs at `@location(n)`.
//
// Slots (Encoder.setUniforms, setTexture): a uniform block at slot n is
// GLSL's block named in bindings, MSL's [[buffer(n)]], HLSL's register(bn)
// and WGSL's @group(0) @binding(n); a texture at slot n is GLSL's sampler2D
// named in bindings (texture unit n), MSL's [[texture(n)]] and
// [[sampler(n)]], HLSL's register(tn) and register(sn), WGSL's @binding(n)
// (the texture) and @binding(16 + n) (its sampler).
//
// A compute stage (Stage.Compute): GLSL ES 3.10 (`#version 310 es`), MSL's
// kernel main0, HLSL's cs_5_0 main, WGSL's @compute main; its workgroup's
// size in workgroupSize (Metal gives it at each dispatch). A storage buffer
// at slot n is GLSL's buffer block at binding index (ShaderBinding.index),
// MSL's [[buffer(n)]], HLSL's register(tn) read or register(u<index>)
// written, WGSL's @binding(n); a storage texture GLSL's image unit index,
// MSL's [[texture(n)]], HLSL's register(u<index>), WGSL's @binding(n).
// A stage using subgroups has a second form, emulated: its subgroup
// operations made of workgroup memory and barriers, for the devices
// without them (Feature.Subgroups: Device.createShader takes it there;
// D3D11's cs_5_0 has only that one, its hlsl; on the CPU the same).
export type ShaderCode = { glsl?: string; msl?: string; hlsl?: string; wgsl?: string; bindings?: ShaderBinding[]; workgroupSize?: number[]; emulated?: { glsl?: string; msl?: string; hlsl?: string; wgsl?: string } };

export type TextureBinding = { name: string; binding: number };

export type UniformBlock = { name: string; binding: number; size: number };

export type VertexAttribute = { location: number; format: number; offset: number };

// one vertex buffer slot (setVertexBuffer's slot is the index in the layout);
// step: Vertex (the default) or Instance (drawIndexed's baseVertex does not
// move an instance buffer)
export type VertexBufferLayout = { stride: number; attributes: VertexAttribute[]; step?: number };

// A GPU device rendering to one Surface (a window, or headless), with a
// depth buffer of the colour target's size. Resources are created up front;
// a frame is beginFrame, passes recorded through the Encoder, endFrame
// (present). Main thread only. Under hxmc dev a device is disposed with the
// build (helder.dev.Hot.onDispose) when the next one is swapped in.
// Every call is recorded (Commands) and run in order (Replay): here, at
// each call that may throw and each pass's end (synchronous: headless
// surfaces, tests, games by default), or on the render thread (the thread
// option: helder.ui's windows), which owns the context and presents. A
// thread's device hands over what it recorded at pass and frame ends while
// the thread is free, and waits for it at beginFrame (one frame on its way
// at most), at calls that answer (readPixels, createShader: their errors
// thrown there), at settle and at dispose.
export declare class Device {
	// antialias: a window's frames multisampled, 4 samples a pixel (in the
	// browser the page's run option antialias decides when it is set);
	// headless surfaces stay single-sampled, readPixels reads the frame
	// resolved; render targets are multisampled by their own samples
	// (TextureDesc.samples, resolved through ColorTarget.resolve). thread:
	// executed and presented on the render thread (a window's, natively;
	// helder.ui's windows ask for it); HELDER_RENDER_THREAD=0 turns it off,
	// =1 on for every window
	static create(surface: Surface, options?: { antialias?: boolean; thread?: boolean }): Device;
	// until what was handed to the render thread has run: the last frame
	// presented (synchronous: at once). helder.ui's loop waits so before it
	// takes the next events, so that a frame shows the input it was drawn
	// for, as without the thread; a program that does not, overlaps its next
	// frame with this one's present (a frame more on its way, its input older)
	settle(): void;
	// whether it has a feature of the compute tier (Feature: Compute,
	// StorageTextures, Indirect): WebGPU, Metal, D3D11 at feature level
	// 11_0 and a GL ES 3.1 context do; WebGL2 and GL ES 3.0 do not (their
	// programs take the render stages' path)
	has(feature: Feature): boolean;
	// the frame's encoder (the same object each frame); null: no frame now
	// (a hidden window: Metal has no drawable for it), skip it
	beginFrame(): Encoder | null;
	// submits the frame and presents it
	endFrame(): void;
	// the frame's colour target as RGBA8, rows top to bottom (width * height
	// * 4 bytes into dst), after the passes and before endFrame; waits for
	// the GPU (tests and screenshots)
	readPixels(dst: Uint8Array): void;
	// the size of the colour target in pixels
	readonly width: number;
	// the size of the colour target in pixels
	readonly height: number;
	// what was recorded run (on the render thread: drained), then everything
	// let go, the context too
	dispose(): void;
}

export {};
