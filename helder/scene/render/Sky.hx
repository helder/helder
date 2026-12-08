package helder.scene.render;

import haxe.io.Bytes;
import helder.gfx.*;
import helder.core.*;
import helder.core.math.Vec3;
import helder.core.math.Vec4;
import helder.scene.math.MathTools;
import helder.scene.render.SkyShader;

// A sky behind the scene, opted in (renderer.use(new Sky(device))): drawn
// at the renderer's BeforeOpaque point, a gradient from the ground to the
// horizon to the zenith with the sun's disc in the direction of the
// world's light. The environment-map sky and its lighting come later
// (see the README's roadmap).
class Sky implements RenderFeature {
	public var zenith = new Vec3(0.18, 0.32, 0.65);
	public var horizon = new Vec3(0.7, 0.75, 0.82);
	public var ground = new Vec3(0.12, 0.11, 0.1);
	public var sunColor = new Vec3(1, 0.9, 0.7);

	final device:Device;
	final quad:Buffer;
	final bytes = Bytes.alloc(SkyShader.uniforms[0].size);
	// (the block as written, kept: nothing allocated per frame)
	final block:SkyParams = {invViewProj: helder.core.math.Mat4.identity(), eye: new Vec4(0, 0, 0, 0), zenith: new Vec4(0, 0, 0, 0), horizon: new Vec4(0, 0, 0, 0), ground: new Vec4(0, 0, 0, 0), sun: new Vec4(0, 0, 0, 0), sunColor: new Vec4(0, 0, 0, 0), fog: new Vec4(0, 0, 0, 0), fogShape: new Vec4(0, 0, 0, 0)};

	public function new(device:Device) {
		this.device = device;
		var v = SkyShader.vertexBytes([
			{pos: new helder.core.math.Vec2(-1, -1)}, {pos: new helder.core.math.Vec2(1, -1)}, {pos: new helder.core.math.Vec2(-1, 1)},
			{pos: new helder.core.math.Vec2(-1, 1)}, {pos: new helder.core.math.Vec2(1, -1)}, {pos: new helder.core.math.Vec2(1, 1)}
		]);
		quad = device.createBuffer({size: v.length, usage: Vertex, data: v});
	}

	// (each renderer its pipeline: Probes' twin draws it too)
	public function attach(renderer:Renderer) {
		var pipeline = renderer.createPipeline(SkyShader.pipeline());
		@:privateAccess renderer.skyFeature = this;
		renderer.inject(BeforeOpaque, (enc, frame) -> draw(enc, frame, renderer, pipeline));
	}

	function draw(enc:Encoder, frame:Renderer.FrameInfo, renderer:Renderer, pipeline:Pipeline) {
		var e = frame.eye, l = frame.toLight;
		var b = block;
		b.invViewProj = MathTools.inverse(frame.viewProj);
		b.eye = new Vec4(e.x, e.y, e.z, 1);
		b.zenith = new Vec4(zenith.x, zenith.y, zenith.z, 0);
		b.horizon = new Vec4(horizon.x, horizon.y, horizon.z, 0);
		b.ground = new Vec4(ground.x, ground.y, ground.z, 0);
		b.sun = new Vec4(l.x, l.y, l.z, renderer.exposure);
		b.sunColor = new Vec4(sunColor.x, sunColor.y, sunColor.z, frame.hdr ? 1 : 0);
		b.fog = Fog.colorOf(frame.fog);
		b.fogShape = Fog.shapeOf(frame.fog);
		SkyShader.params.sky.write(b, bytes);
		enc.setPipeline(pipeline);
		enc.setUniforms(0, bytes);
		enc.setVertexBuffer(0, quad);
		enc.draw(6);
	}
}
