package helder.engine.ui.draw;

import helder.core.math.*;
import helder.gfx.shader.*;
import helder.gfx.shader.ShaderMath.*;
import helder.engine.ui.draw.UiShader;

@:structInit @:publicFields class PlainVaryings {
	var pos:Vec4;
	var uvs:Vec4;
	var sizes:Vec4; // the half size, then the corners' place
	var origin:Vec4;
	var color:Vec4;
	var widths:Vec4;
	var pixel:Vec3; // and whether an image
	var clip:Vec4;
	var region:Vec4;
}

// UiShader of a large unturned quad without rounded corners or a border,
// nor a rounded clip: a layer's tile or group, a picture, a page's
// background. The same pixels from a fifth of the work, which is most of a
// scrolled frame's on a weak GPU (Renderer.draw takes it for those)
final PlainShader = shader({
	vertex: function(v:UiVertex):PlainVaryings {
		var c = v.corner, a = v.a, b = v.b, l = v.c;
		var d = vec4(b.x + (l.x - a.x), l.y + (b.y - a.y), b.z + (l.z - a.z), l.w + (b.w - a.w));
		var q = c.x > 0.5 ? (c.y > 0.5 ? d : b) : (c.y > 0.5 ? l : a);
		return {
			pos: position(vec4(q.x, q.y, 0, 1)),
			uvs: v.uv,
			sizes: v.extent,
			origin: v.origin,
			color: v.color,
			widths: v.widths,
			pixel: vec3(q.z, q.w, v.params.x),
			clip: v.clip,
			region: v.region
		};
	},
	fragment: function(i:PlainVaryings, p:{atlas:Texture2D, image:Texture2D}):Vec4 {
		var pixel = floor(i.pixel.xy) + vec2(0.5, 0.5);
		var local = pixel - i.origin.xy - i.origin.zw;
		var ext = i.sizes.zw, r = i.region;
		var uv = i.uvs.xy + (i.uvs.zw - i.uvs.xy) * ((local + ext) / (ext * 2));
		var texel = sample(p.image, clamp(uv, i.widths.xy, i.widths.zw)) * i.color.w;
		var ch = (i.clip.zw - i.clip.xy) * 0.5;
		var e = abs(local) - i.sizes.xy, c = abs(pixel - i.clip.xy - ch) - ch;
		var cover = clamp(0.5 - max(e.x, e.y), 0, 1) * clamp(0.5 - max(c.x, c.y), 0, 1);
		var seen = pixel.x > r.x && pixel.y > r.y && pixel.x < r.z && pixel.y < r.w ? cover : 0.0;
		return (i.pixel.z > 1 ? texel : i.color) * seen;
	}
});
