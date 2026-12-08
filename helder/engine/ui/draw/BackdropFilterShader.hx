package helder.engine.ui.draw;

import helder.core.math.*;
import helder.gfx.shader.*;
import helder.gfx.shader.ShaderMath.*;

@:structInit @:publicFields class FilterVertex {
	var pos:Vec2;
}

@:structInit @:publicFields class FilterVaryings {
	var clip:Vec4;
	var uv:Vec2;
}

@:structInit @:publicFields class BackdropBlurParams {
	var map:Vec4; // source uv: xy + uv * zw
	var step:Vec4; // xy: texel step along axis, z: sigma in texels, w: unused
	var clampUv:Vec4; // xy: min uv, zw: max uv
}

@:structInit @:publicFields class BackdropColorParams {
	var map:Vec4; // source uv: xy + uv * zw
	var clampUv:Vec4; // xy: min uv, zw: max uv
	var r0:Vec4; // color matrix row 0 (r)
	var r1:Vec4; // color matrix row 1 (g)
	var r2:Vec4; // color matrix row 2 (b)
	var r3:Vec4; // color matrix row 3 (a)
	var offset:Vec4; // additive offset (rgba)
}

@:structInit @:publicFields class BlendCompositeParams {
	var srcMap:Vec4; // src uv: xy + uv * zw
	var dstMap:Vec4; // dst uv: xy + uv * zw
	var info:Vec4; // x: blend mode (0..15), y: group alpha, z: 0, w: 0
}

function filterVertex(v:FilterVertex):FilterVaryings
	return {clip: position(vec4(v.pos, 0, 1)), uv: vec2(v.pos.x * 0.5 + 0.5, 0.5 - v.pos.y * 0.5)};

final BackdropBlurShader = shader({
	vertex: function(v:FilterVertex):FilterVaryings return filterVertex(v),
	fragment: function(i:FilterVaryings, p:{blur:BackdropBlurParams, source:Texture2D}):Vec4 {
		var uv = p.blur.map.xy + i.uv * p.blur.map.zw;
		var s = max(p.blur.step.z, 0.5);
		var lo = p.blur.clampUv.xy;
		var hi = p.blur.clampUv.zw;
		var sum = vec4(0, 0, 0, 0);
		var total = 0.0;
		for (k in 0...25) {
			var x = k * 2.0 - 24.0;
			if (abs(x) <= s * 3.0 + 1.0) {
				var w = exp(-x * x / (2.0 * s * s));
				var suv = clamp(uv + p.blur.step.xy * x, lo, hi);
				sum = sum + sampleLevel(p.source, suv, 0) * w;
				total = total + w;
			}
		}
		return sum / max(total, 0.0001);
	}
});

final BackdropColorShader = shader({
	vertex: function(v:FilterVertex):FilterVaryings return filterVertex(v),
	fragment: function(i:FilterVaryings, p:{col:BackdropColorParams, source:Texture2D}):Vec4 {
		var uv = clamp(p.col.map.xy + i.uv * p.col.map.zw, p.col.clampUv.xy, p.col.clampUv.zw);
		var c = sampleLevel(p.source, uv, 0);
		var a = c.w;
		var u = a > 0.0001 ? vec4(c.x / a, c.y / a, c.z / a, a) : vec4(0, 0, 0, 0);
		var rr = clamp(dot(p.col.r0, u) + p.col.offset.x, 0.0, 1.0);
		var rg = clamp(dot(p.col.r1, u) + p.col.offset.y, 0.0, 1.0);
		var rb = clamp(dot(p.col.r2, u) + p.col.offset.z, 0.0, 1.0);
		var ra = clamp(dot(p.col.r3, u) + p.col.offset.w, 0.0, 1.0);
		return vec4(rr * ra, rg * ra, rb * ra, ra);
	}
});

// ---- W3C Compositing Level 1/2 blend helpers ----

function blendLum(c:Vec3):Float
	return 0.3 * c.x + 0.59 * c.y + 0.11 * c.z;

function blendSat(c:Vec3):Float
	return max(c.x, max(c.y, c.z)) - min(c.x, min(c.y, c.z));

function clipColor(c:Vec3):Vec3 {
	var l = blendLum(c);
	var n = min(c.x, min(c.y, c.z));
	var x = max(c.x, max(c.y, c.z));
	var out = c;
	if (n < 0.0) out = vec3(l, l, l) + (out - vec3(l, l, l)) * (l / max(l - n, 0.0001));
	if (x > 1.0) out = vec3(l, l, l) + (out - vec3(l, l, l)) * ((1.0 - l) / max(x - l, 0.0001));
	return out;
}

function setLum(c:Vec3, l:Float):Vec3 {
	var d = l - blendLum(c);
	return clipColor(c + vec3(d, d, d));
}

function setSat(c:Vec3, s:Float):Vec3 {
	var cmin = min(c.x, min(c.y, c.z));
	var cmax = max(c.x, max(c.y, c.z));
	var out = vec3(0, 0, 0);
	if (cmax > cmin) {
		out = (c - vec3(cmin, cmin, cmin)) * (s / (cmax - cmin));
	}
	return out;
}

function softLightChan(b:Float, s:Float):Float {
	var r = 0.0;
	if (s <= 0.5) {
		r = b - (1.0 - 2.0 * s) * b * (1.0 - b);
	} else {
		var d = b <= 0.25 ? ((16.0 * b - 12.0) * b + 4.0) * b : sqrt(b);
		r = b + (2.0 * s - 1.0) * (d - b);
	}
	return r;
}

function colorDodgeChan(b:Float, s:Float):Float {
	var r = 1.0;
	if (b <= 0.0) r = 0.0 else if (s < 1.0) r = min(1.0, b / (1.0 - s));
	return r;
}

function colorBurnChan(b:Float, s:Float):Float {
	var r = 0.0;
	if (b >= 1.0) r = 1.0 else if (s > 0.0) r = 1.0 - min(1.0, (1.0 - b) / s);
	return r;
}

function hardLightChan(b:Float, s:Float):Float {
	return s <= 0.5 ? 2.0 * b * s : 1.0 - 2.0 * (1.0 - b) * (1.0 - s);
}

final BlendCompositeShader = shader({
	vertex: function(v:FilterVertex):FilterVaryings return filterVertex(v),
	fragment: function(i:FilterVaryings, p:{blend:BlendCompositeParams, src:Texture2D, dst:Texture2D}):Vec4 {
		var suv = p.blend.srcMap.xy + i.uv * p.blend.srcMap.zw;
		var duv = p.blend.dstMap.xy + i.uv * p.blend.dstMap.zw;
		var sp = sampleLevel(p.src, suv, 0) * p.blend.info.y;
		var dp = sampleLevel(p.dst, duv, 0);
		var mode = p.blend.info.x;
		// plus-lighter (mode 15)
		if (mode > 14.5) {
			return min(sp + dp, vec4(1, 1, 1, 1));
		}
		var sa = sp.w;
		var da = dp.w;
		var sc = sa > 0.0001 ? vec3(sp.x / sa, sp.y / sa, sp.z / sa) : vec3(0, 0, 0);
		var dc = da > 0.0001 ? vec3(dp.x / da, dp.y / da, dp.z / da) : vec3(0, 0, 0);
		var b = sc;
		if (mode < 0.5) {
			// 0: multiply
			b = dc * sc;
		} else if (mode < 1.5) {
			// 1: screen
			b = dc + sc - dc * sc;
		} else if (mode < 2.5) {
			// 2: overlay
			b = vec3(hardLightChan(sc.x, dc.x), hardLightChan(sc.y, dc.y), hardLightChan(sc.z, dc.z));
		} else if (mode < 3.5) {
			// 3: darken
			b = min(dc, sc);
		} else if (mode < 4.5) {
			// 4: lighten
			b = max(dc, sc);
		} else if (mode < 5.5) {
			// 5: color-dodge
			b = vec3(colorDodgeChan(dc.x, sc.x), colorDodgeChan(dc.y, sc.y), colorDodgeChan(dc.z, sc.z));
		} else if (mode < 6.5) {
			// 6: color-burn
			b = vec3(colorBurnChan(dc.x, sc.x), colorBurnChan(dc.y, sc.y), colorBurnChan(dc.z, sc.z));
		} else if (mode < 7.5) {
			// 7: hard-light
			b = vec3(hardLightChan(dc.x, sc.x), hardLightChan(dc.y, sc.y), hardLightChan(dc.z, sc.z));
		} else if (mode < 8.5) {
			// 8: soft-light
			b = vec3(softLightChan(dc.x, sc.x), softLightChan(dc.y, sc.y), softLightChan(dc.z, sc.z));
		} else if (mode < 9.5) {
			// 9: difference
			b = abs(dc - sc);
		} else if (mode < 10.5) {
			// 10: exclusion
			b = dc + sc - 2.0 * dc * sc;
		} else if (mode < 11.5) {
			// 11: hue
			b = setLum(setSat(sc, blendSat(dc)), blendLum(dc));
		} else if (mode < 12.5) {
			// 12: saturation
			b = setLum(setSat(dc, blendSat(sc)), blendLum(dc));
		} else if (mode < 13.5) {
			// 13: color
			b = setLum(sc, blendLum(dc));
		} else {
			// 14: luminosity
			b = setLum(dc, blendLum(sc));
		}
		var outRgb = (1.0 - da) * sp.xyz + (1.0 - sa) * dp.xyz + sa * da * b;
		var outA = sa + da * (1.0 - sa);
		return vec4(clamp(outRgb.x, 0.0, 1.0), clamp(outRgb.y, 0.0, 1.0), clamp(outRgb.z, 0.0, 1.0), clamp(outA, 0.0, 1.0));
	}
});
