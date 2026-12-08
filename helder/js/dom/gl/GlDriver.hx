package helder.js.dom.gl;

import haxe.io.Bytes;
import helder.gfx.Texture;
import helder.js.dom.GlslEs;

// the kinds of texture
enum abstract GlKind(Int) to Int {
	var Flat;
	var Cube;
	var Layers;
	var Volume;

	// a sampler type's
	public static function of(type:String):GlKind
		return type.indexOf("Cube") > 0 ? Cube : type.indexOf("Array") > 0 ? Layers : type.indexOf("3D") > 0 ? Volume : Flat;
}

// how a texture is read: GL's numbers, of a texture or a sampler object
class GlSampler {
	public var min = 0x2702;
	public var mag = 0x2601;
	public var wrapS = 0x2901;
	public var wrapT = 0x2901;
	public var wrapR = 0x2901;
	public var minLod = -1000.0;
	public var maxLod = 1000.0;
	// (a texture's TEXTURE_MAX_LEVEL)
	public var maxLevel = 1000;
	// (kept, not used)
	public var baseLevel = 0;
	public var anisotropy = 1.0;
	public var compare = false;
	public var compareFunc = 0x0203;

	var cached:Null<String> = null;

	public function new() {}

	public var mipmapped(get, never):Bool;

	inline function get_mipmapped()
		return min >= 0x2700;

	public var lodEnd(get, never):Float;

	inline function get_lodEnd()
		return Math.min(maxLod, maxLevel);

	// whether one texel is read, not several mixed
	public var plain(get, never):Bool;

	inline function get_plain()
		return mag == 0x2600 && (min == 0x2600 || min == 0x2700);

	public function set(name:Int, v:Float):Bool {
		var i = Std.int(v);
		switch name {
			case 0x2801: min = i;
			case 0x2800: mag = i;
			case 0x2802: wrapS = i;
			case 0x2803: wrapT = i;
			case 0x8072: wrapR = i;
			case 0x813A: minLod = v;
			case 0x813B: maxLod = v;
			case 0x813C: baseLevel = i;
			case 0x813D: maxLevel = i;
			case 0x84FE: anisotropy = v;
			case 0x884C: compare = i == 0x884E;
			case 0x884D: compareFunc = i;
			case _: return false;
		}
		cached = null;
		return true;
	}

	public function get(name:Int):Null<Float>
		return switch name {
			case 0x2801: min;
			case 0x2800: mag;
			case 0x2802: wrapS;
			case 0x2803: wrapT;
			case 0x8072: wrapR;
			case 0x813A: minLod;
			case 0x813B: maxLod;
			case 0x813C: baseLevel;
			case 0x813D: maxLevel;
			case 0x84FE: anisotropy;
			case 0x884C: compare ? 0x884E : 0;
			case 0x884D: compareFunc;
			case _: null;
		}

	public function key():String {
		if (cached == null) cached = '$min,$mag,$wrapS,$wrapT,$wrapR,$minLod,$lodEnd,$anisotropy,$compare,$compareFunc';
		return cached;
	}
}

// a framebuffer as it is drawn into
@:structInit
class GlAttachment {
	public final texture:Int;
	public final format:GlFormat;
	public final level:Int = 0;
	public final layer:Int = 0;
}

class GlTarget {
	public final colors:Array<Null<GlAttachment>>;
	public final depth:Null<GlAttachment>;
	public final width:Int;
	public final height:Int;
	public final samples:Int;
	// what a pipeline depends on
	public final formats:String;

	public function new(colors:Array<Null<GlAttachment>>, depth:Null<GlAttachment>, width:Int, height:Int, samples:Int) {
		this.colors = colors;
		this.depth = depth;
		this.width = width;
		this.height = height;
		this.samples = samples;
		formats = [for (c in colors) c == null ? "-" : c.format.id + (c.format.noAlpha ? "x" : "")].join(",") + ";" + (depth == null ? 0 : depth.format.id) + ";" + samples;
	}
	static function equal(a:Null<GlAttachment>, b:Null<GlAttachment>):Bool
		return a == b || a != null && b != null && a.texture == b.texture && a.level == b.level && a.layer == b.layer;

	public function same(t:GlTarget):Bool {
		if (this == t) return true;
		if (colors.length != t.colors.length || !equal(depth, t.depth)) return false;
		for (i in 0...colors.length) if (!equal(colors[i], t.colors[i])) return false;
		return true;
	}

}

class GlStencil {
	public var func = 0x0207;
	public var ref = 0;
	public var mask = -1;
	public var write = -1;
	public var fail = 0x1E00;
	public var depthFail = 0x1E00;
	public var pass = 0x1E00;

	public function new() {}

	// (GL clamps it)
	public function value():Int
		return ref < 0 ? 0 : ref > 255 ? 255 : ref;
}

// the state a draw reads (GL's numbers)
class GlState {
	public var blend = false;
	public var srcRgb = 1;
	public var dstRgb = 0;
	public var srcAlpha = 1;
	public var dstAlpha = 0;
	public var eqRgb = 0x8006;
	public var eqAlpha = 0x8006;
	public var blendColor = [0.0, 0.0, 0.0, 0.0];
	// red 1, green 2, blue 4, alpha 8
	public var colorMask = 15;
	public var depthTest = false;
	public var depthFunc = 0x0201;
	public var depthMask = true;
	public var stencilTest = false;
	public var front = new GlStencil();
	public var back = new GlStencil();
	public var cull = false;
	public var cullMode = 0x0405;
	public var frontFace = 0x0901;
	public var polygonOffset = false;
	public var offsetFactor = 0.0;
	public var offsetUnits = 0.0;
	public var alphaToCoverage = false;
	public var discard = false;
	public var viewport = [0, 0, 0, 0];
	public var near = 0.0;
	public var far = 1.0;
	public var scissorTest = false;
	public var scissor = [0, 0, 0, 0];

	public function new() {}
}

@:structInit
class GlAttribute {
	public final location:Int;
	// 0: value, the same for every vertex
	public final buffer:Int = 0;
	public final size:Int = 4;
	public final type:Int = 0x1406;
	public final normalized:Bool = false;
	public final integer:Bool = false;
	public final stride:Int = 16;
	public final offset:Int = 0;
	public final divisor:Int = 0;
	public final value:Null<Bytes> = null;
}

@:structInit
class GlBinding {
	public final texture:Int;
	public final kind:GlKind;
	public final sampler:GlSampler;
}

@:structInit
class GlRange {
	public final buffer:Int;
	public final offset:Int;
	public final size:Int;
}

@:structInit
class GlDraw {
	public final program:Int;
	public final target:GlTarget;
	public final state:GlState;
	// POINTS, LINES, LINE_STRIP, TRIANGLES or TRIANGLE_STRIP
	public final mode:Int;
	public final first:Int;
	public final count:Int;
	public final instances:Int;
	// 0: none; its indices 16 or 32 bits, from indexOffset bytes
	public final index:Int = 0;
	public final wide:Bool = false;
	public final indexOffset:Int = 0;
	public final attributes:Array<GlAttribute>;
	// by a sampler's slot (GlslUniformInfo.slot)
	public final textures:Array<GlBinding>;
	// the default block's bytes
	public final uniforms:Null<Bytes>;
	// by a block's index
	public final blocks:Array<Null<GlRange>>;
}

@:structInit
class GlProgramDesc {
	public final link:GlslLinkResult;
	public final vertex:GlslParsed;
	public final fragment:GlslParsed;
}

// The GPU under a WebGL context, one a back end: textures, buffers and
// programs by number, draws with all they read. A texture's first row is
// GL's bottom one everywhere. Work is recorded, run at flush (before the
// page is drawn) or when something is read back.
interface GlDriver {
	final maxSamples:Int;
	// whether unnormalized integers, 3-byte strides and such reach a float attribute as they are
	final anyAttribute:Bool;
	// whether clear() keeps to a state's scissor and masks (part)
	final clearsParts:Bool;
	function createTexture(kind:GlKind, format:GlFormat, w:Int, h:Int, depth:Int, levels:Int, samples:Int):Int;
	// a colour texture of helder.gfx's (RGBA8), drawn into
	function importTexture(t:Texture):Int;
	function deleteTexture(id:Int):Void;
	function writeTexture(id:Int, level:Int, x:Int, y:Int, z:Int, w:Int, h:Int, d:Int, data:Bytes):Void;
	function readTexture(a:GlAttachment, x:Int, y:Int, w:Int, h:Int):Bytes;
	function copyTexture(from:GlAttachment, x:Int, y:Int, to:GlAttachment, toX:Int, toY:Int, w:Int, h:Int):Void;
	function resolve(from:GlAttachment, to:GlAttachment, w:Int, h:Int):Void;
	function generateMips(id:Int):Void;
	function createBuffer():Int;
	// the buffer holds data's first size bytes, those from..to changed
	function setBuffer(id:Int, data:Bytes, size:Int, from:Int, to:Int):Void;
	function deleteBuffer(id:Int):Void;
	// throws what the compiler says
	function createProgram(d:GlProgramDesc):Int;
	function deleteProgram(id:Int):Void;
	// (null: kept)
	function clear(t:GlTarget, colors:Null<Array<Null<Array<Float>>>>, depth:Null<Float>, stencil:Null<Int>, ?part:GlState):Void;
	function draw(d:GlDraw):Void;
	function beginQuery():Int;
	function endQuery(id:Int):Void;
	// whether anything passed (-1: not known yet)
	function queryResult(id:Int):Int;
	function deleteQuery(id:Int):Void;
	function flush():Void;
	function finish():Void;
	function dispose():Void;
}
