package helder.scene.render;

import haxe.io.Bytes;
import helder.gfx.*;
import helder.core.*;
import helder.scene.Node;
import helder.scene.render.PbrSkinnedShader;
import helder.scene.render.ShadowSkinnedShader;
import helder.scene.render.PbrPrepassSkinnedShader;

// Skinned meshes drawn, opted in (renderer.use(new Skinning(device))):
// PbrSkinnedShader's pipelines, each frame's joint matrices (Skin.update)
// and their binding. Without it the renderer leaves skinned primitives
// out, and a program links no skinning shader.
class Skinning implements RenderFeature implements RenderFeature.SkinSource {
	final device:Device;
	// (the renderer's, when attached)
	var plain:Pipeline = cast 0;
	var double:Pipeline = cast 0;
	final slotList:Array<Int>;
	final info = Bytes.alloc(16);
	final nearest:Sampler;

	public function new(device:Device) {
		this.device = device;
		slotList = Renderer.slotsOf(PbrSkinnedShader.uniforms, PbrSkinnedShader.textures);
		nearest = device.createSampler({filter: Nearest, wrap: Clamp});
	}

	public function attach(renderer:Renderer) {
		plain = renderer.createPipeline(PbrSkinnedShader.pipeline({cull: Back, depthCompare: Less, depthWrite: true}));
		double = renderer.createPipeline(PbrSkinnedShader.pipeline({cull: None, depthCompare: Less, depthWrite: true}));
		@:privateAccess renderer.skinSource = this;
	}

	public function prepare(node:Node):Bool {
		var skin = Skin.of(node);
		if (skin == null) return false;
		skin.update(node);
		return true;
	}

	public function pipeline(doubleSided:Bool):Pipeline
		return doubleSided ? double : plain;

	public function slots():Array<Int>
		return slotList;

	var shadow:Null<Pipeline>;
	var shadowSlotList:Array<Int> = [];

	public function shadowPipeline():Pipeline {
		if (shadow == null) {
			var d = ShadowSkinnedShader.pipeline({cull: None, depthCompare: Less, depthWrite: true});
			d.colorFormat = R32F;
			d.depthFormat = Depth32F;
			shadow = device.createPipeline(d);
			function u(name:String):Int {
				for (b in ShadowSkinnedShader.uniforms)
					if (b.name == name) return b.binding;
				return -1;
			}
			var t = -1;
			for (b in ShadowSkinnedShader.textures)
				if (b.name == "jointMatrices") t = b.binding;
			// (in bind's order: 5 the skin's block, 6 its joints; 0 the caster)
			shadowSlotList = [u("ShadowCaster"), -1, -1, -1, -1, u("PbrSkinInfo"), t];
		}
		return shadow;
	}

	public function shadowSlots():Array<Int>
		return shadowSlotList;

	var prepass:Null<Pipeline>;
	var prepassDouble:Null<Pipeline>;
	var prepassSlotList:Array<Int> = [];

	public function prepassPipeline(doubleSided:Bool):Pipeline {
		if (prepass == null) {
			function made(d:PipelineDesc):Pipeline {
				d.colorFormat = RGBA8;
				d.depthFormat = Depth32F;
				d.samples = 1;
				return device.createPipeline(d);
			}
			prepass = made(PbrPrepassSkinnedShader.pipeline({cull: Back, depthCompare: Less, depthWrite: true}));
			prepassDouble = made(PbrPrepassSkinnedShader.pipeline({cull: None, depthCompare: Less, depthWrite: true}));
			prepassSlotList = Renderer.slotsOf(PbrPrepassSkinnedShader.uniforms, PbrPrepassSkinnedShader.textures);
		}
		return doubleSided ? prepassDouble : prepass;
	}

	public function prepassSlots():Array<Int>
		return prepassSlotList;

	public function prepassUniforms():Array<helder.gfx.shader.Shader.UniformBlock>
		return PbrPrepassSkinnedShader.uniforms;

	public function rows(node:Node):Float
		return Skin.of(node).joints.length;

	public function bind(enc:Encoder, slots:Array<Int>, node:Node) {
		var skin = Skin.of(node);
		info.setFloat(0, skin.joints.length);
		if (slots[5] >= 0) enc.setUniforms(slots[5], info);
		enc.setTexture(slots[6], skin.texture, nearest);
	}
}
