package helder.scene.render;

import helder.core.math.*;
import helder.gfx.shader.*;
import helder.gfx.shader.ShaderMath.*;
import helder.scene.render.PbrShader.aces;
import helder.scene.render.PbrShader.output;
import helder.scene.render.PbrShader.fogAmount;

// The sky (Sky): a quad over the whole target behind everything (no depth
// written), each pixel's colour from its view direction (the inverse view
// projection's ray): the ground below the horizon, a glow at it, the
// zenith above, a sun's disc and halo; the fog to the far plane (Fog);
// tone mapped and encoded as the
// standard material is (aces, encode).
@:structInit @:publicFields class SkyVertex {
	var pos:Vec2; // clip space
}

@:structInit @:publicFields class SkyVaryings {
	var clip:Vec4;
	var ndc:Vec2;
}

@:structInit @:publicFields class SkyParams {
	var invViewProj:Mat4;
	var eye:Vec4;
	var zenith:Vec4;
	var horizon:Vec4;
	var ground:Vec4;
	var sun:Vec4; // xyz: towards the sun; w: exposure
	var sunColor:Vec4; // w: 1 into an HDR target (output)
	var fog:Vec4; // the renderer's (Fog.colorOf, shapeOf)
	var fogShape:Vec4;
}

final SkyShader = shader({
	vertex: function(v:SkyVertex):SkyVaryings
		return {clip: position(vec4(v.pos, 0.9999, 1)), ndc: v.pos},
	fragment: function(i:SkyVaryings, p:{sky:SkyParams}):Vec4 {
		var far = p.sky.invViewProj * vec4(i.ndc, 1, 1);
		var d = normalize(far.xyz / far.w - p.sky.eye.xyz);
		var up = d.y;
		var above = mix(p.sky.horizon.xyz, p.sky.zenith.xyz, pow(clamp(up, 0, 1), 0.5));
		var below = mix(p.sky.horizon.xyz, p.sky.ground.xyz, pow(clamp(-up, 0, 1), 0.4));
		var color = up > 0 ? above : below;
		var s = max(dot(d, p.sky.sun.xyz), 0);
		color += p.sky.sunColor.xyz * (pow(s, 600) * 8 + pow(s, 12) * 0.25);
		// (the fog to the far plane: the sky as far as the scene is drawn)
		color = mix(color, p.sky.fog.xyz, fogAmount(p.sky.fog, p.sky.fogShape, p.sky.eye.xyz, far.xyz / far.w));
		return vec4(output(color * p.sky.sun.w, p.sky.sunColor.w), 1);
	}
});
