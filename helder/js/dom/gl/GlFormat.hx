package helder.js.dom.gl;

import haxe.io.Bytes;

// What a texture or renderbuffer of a WebGL format stores: one of the sized
// formats every back end has (id, GL's number), so RGB is RGBA, 16-bit
// colours 8 bits a channel and 24-bit depth floats.
class GlFormat {
	public final id:Int;
	public final channels:Int;
	// its channels' type (GL's: UNSIGNED_BYTE ...), or a packed one
	public final type:Int;
	public final bytes:Int;
	public final integer:Bool;
	public final depth:Bool;
	public final stencil:Bool;
	// the format asked for has no alpha: it stays 1
	public final noAlpha:Bool;

	public var signed(get, never):Bool;

	inline function get_signed()
		return type == I8 || type == I16 || type == I32;

	// 0 floats, 1 ints, 2 uints
	public var kind(get, never):Int;

	inline function get_kind()
		return !integer ? 0 : signed ? 1 : 2;

	static final made = new Map<Int, GlFormat>();

	function new(id:Int, channels:Int, type:Int, bytes:Int, integer = false, noAlpha = false, depth = false, stencil = false) {
		this.id = id;
		this.channels = channels;
		this.type = type;
		this.bytes = bytes;
		this.integer = integer;
		this.noAlpha = noAlpha;
		this.depth = depth;
		this.stencil = stencil;
	}

	static inline var U8 = 0x1401;
	static inline var I8 = 0x1400;
	static inline var U16 = 0x1403;
	static inline var I16 = 0x1402;
	static inline var U32 = 0x1405;
	static inline var I32 = 0x1404;
	static inline var F32 = 0x1406;
	static inline var F16 = 0x140B;

	// an internal format's, an unsized one's by its type (null: none)
	public static function of(internal:Int, type = U8):Null<GlFormat> {
		var key = switch internal {
			case 0x1906 | 0x1907 | 0x1908 | 0x1909 | 0x190A: internal | (type == F32 ? 1 : type == F16 || type == 0x8D61 ? 2 : 0) << 16;
			case _: internal;
		}
		var f = made.get(key);
		if (f == null) {
			f = make(key);
			if (f != null) made.set(key, f);
		}
		return f;
	}

	static function make(f:Int):Null<GlFormat> {
		inline function color(id:Int, n:Int, type:Int, size:Int, integer = false, noAlpha = false)
			return new GlFormat(id, n, type, n * size, integer, noAlpha);
		return switch f {
			case 0x1906 | 0x1908 | 0x190A | 0x8058 | 0x8057 | 0x8056: color(0x8058, 4, U8, 1);
			case 0x1907 | 0x1909 | 0x8051 | 0x8D62: color(0x8058, 4, U8, 1, false, true);
			case 0x11906 | 0x11908 | 0x1190A | 0x8814: color(0x8814, 4, F32, 4);
			case 0x11907 | 0x11909 | 0x8815: color(0x8814, 4, F32, 4, false, true);
			case 0x21906 | 0x21908 | 0x2190A | 0x881A: color(0x881A, 4, F16, 2);
			case 0x21907 | 0x21909 | 0x881B: color(0x881A, 4, F16, 2, false, true);
			case 0x8229: color(f, 1, U8, 1);
			case 0x822B: color(f, 2, U8, 1);
			case 0x8C40 | 0x8C41: color(0x8C43, 4, U8, 1, false, true);
			case 0x8C42 | 0x8C43: color(0x8C43, 4, U8, 1);
			case 0x8F94: color(f, 1, I8, 1);
			case 0x8F95: color(f, 2, I8, 1);
			case 0x8F96: color(0x8F97, 4, I8, 1, false, true);
			case 0x8F97: color(f, 4, I8, 1);
			case 0x822D: color(f, 1, F16, 2);
			case 0x822F: color(f, 2, F16, 2);
			case 0x822E: color(f, 1, F32, 4);
			case 0x8230: color(f, 2, F32, 4);
			case 0x8C3A: new GlFormat(f, 3, 0x8C3B, 4, false, true);
			case 0x8C3D: new GlFormat(f, 3, 0x8C3E, 4, false, true);
			case 0x8059: new GlFormat(f, 4, 0x8368, 4);
			case 0x906F: new GlFormat(f, 4, 0x8368, 4, true);
			case 0x8231: color(f, 1, I8, 1, true);
			case 0x8232: color(f, 1, U8, 1, true);
			case 0x8233: color(f, 1, I16, 2, true);
			case 0x8234: color(f, 1, U16, 2, true);
			case 0x8235: color(f, 1, I32, 4, true);
			case 0x8236: color(f, 1, U32, 4, true);
			case 0x8237: color(f, 2, I8, 1, true);
			case 0x8238: color(f, 2, U8, 1, true);
			case 0x8239: color(f, 2, I16, 2, true);
			case 0x823A: color(f, 2, U16, 2, true);
			case 0x823B: color(f, 2, I32, 4, true);
			case 0x823C: color(f, 2, U32, 4, true);
			case 0x8D70 | 0x8D71: color(0x8D70, 4, U32, 4, true, f == 0x8D71);
			case 0x8D76 | 0x8D77: color(0x8D76, 4, U16, 2, true, f == 0x8D77);
			case 0x8D7C | 0x8D7D: color(0x8D7C, 4, U8, 1, true, f == 0x8D7D);
			case 0x8D82 | 0x8D83: color(0x8D82, 4, I32, 4, true, f == 0x8D83);
			case 0x8D88 | 0x8D89: color(0x8D88, 4, I16, 2, true, f == 0x8D89);
			case 0x8D8E | 0x8D8F: color(0x8D8E, 4, I8, 1, true, f == 0x8D8F);
			case 0x1902 | 0x81A5 | 0x81A6 | 0x8CAC: new GlFormat(0x8CAC, 1, F32, 4, false, false, true);
			// (STENCIL_INDEX8: a stencil has a depth beside it)
			case 0x84F9 | 0x88F0 | 0x8CAD | 0x8D48: new GlFormat(0x8CAD, 1, F32, 4, false, false, true, true);
			case _: null;
		}
	}

	public static function sized(internal:Int):Bool
		return internal > 0x2000 && internal != 0x84F9 && internal != 0x8C40 && internal != 0x8C42 && internal != 0x8D48;

	// the formats and types WebGL 2 uploads into a sized format
	static function uploads(internal:Int, format:Int, type:Int):Bool {
		var f = of(internal), byte = type == U8, float = type == F32 || type == F16;
		var own = switch internal {
			case 0x1906 | 0x1909 | 0x190A: return format == internal && (byte || float);
			case 0x1907: return format == internal && (byte || type == 0x8363 || float);
			case 0x1908: return format == internal && (byte || type == 0x8033 || type == 0x8034 || float);
			case 0x8C40 | 0x8C41: 0x1907;
			case 0x8C42 | 0x8C43: 0x1908;
			case 0x1902 | 0x81A5 | 0x81A6 | 0x8CAC: 0x1902;
			case 0x84F9 | 0x88F0 | 0x8CAD: 0x84F9;
			case 0x8D62: 0x1907;
			case _: switch f.channels {
				case 1: f.integer ? 0x8D94 : 0x1903;
				case 2: f.integer ? 0x8228 : 0x8227;
				case _: f.noAlpha ? (f.integer ? 0x8D98 : 0x1907) : f.integer ? 0x8D99 : 0x1908;
			}
		}
		if (format != own) return false;
		return switch internal {
			case 0x8056: byte || type == 0x8033;
			case 0x8057: byte || type == 0x8034 || type == 0x8368;
			case 0x8D62: byte || type == 0x8363;
			case 0x8C3A | 0x8C3D: type == f.type || float;
			case 0x81A5: type == U16 || type == U32;
			case 0x1902 | 0x81A6: type == U32 || internal == 0x1902 && type == U16;
			case 0x84F9 | 0x88F0: type == 0x84FA;
			case 0x8CAD: type == 0x8DAD;
			case _: type == f.type || f.type == F16 && type == F32;
		}
	}

	// what is wrong with an internal format, format and type (0: nothing); has: an extension turned on
	public static function refused(two:Bool, internal:Int, format:Int, type:Int, has:String->Bool):Int {
		var bad = 0x0500, depthTypes = type == U16 || type == U32;
		if (!two) {
			switch format {
				case 0x1906 | 0x1907 | 0x1908 | 0x1909 | 0x190A:
				case 0x1902 | 0x84F9 if (has("WEBGL_depth_texture")):
				case 0x8C40 | 0x8C42 if (has("EXT_sRGB")):
				case _: return bad;
			}
			switch type {
				case U8 | 0x8363 | 0x8033 | 0x8034:
				case F32 if (has("OES_texture_float")):
				case 0x8D61 if (has("OES_texture_half_float")):
				case U16 | U32 | 0x84FA if (has("WEBGL_depth_texture")):
				case _: return bad;
			}
			if (internal != format) return of(internal) == null ? bad : 0x0502;
		} else {
			if (of(internal) == null || internal == 0x8D48) return 0x0501;
			switch format {
				case 0x1902 | 0x1903 | 0x1906 | 0x1907 | 0x1908 | 0x1909 | 0x190A | 0x84F9 | 0x8227 | 0x8228 | 0x8D94 | 0x8D98 | 0x8D99:
				case _: return bad;
			}
			switch type {
				case U8 | I8 | U16 | I16 | U32 | I32 | F32 | F16 | 0x8363 | 0x8033 | 0x8034 | 0x84FA | 0x8368 | 0x8C3B | 0x8C3E | 0x8DAD:
				case _: return bad;
			}
			return uploads(internal, format, type) ? 0 : 0x0502;
		}
		var ok = switch type {
			case 0x8363: format == 0x1907;
			case 0x8033 | 0x8034: format == 0x1908;
			case 0x84FA: format == 0x84F9;
			case _: switch format {
				case 0x1902: depthTypes;
				case 0x84F9: false;
				case 0x8C40 | 0x8C42: type == U8;
				case _: !depthTypes;
			}
		}
		return ok ? 0 : 0x0502;
	}

	// whether a framebuffer draws into an internal format
	public static function renderable(two:Bool, internal:Int, type:Int, has:String->Bool):Bool {
		var f = of(internal, type);
		if (f == null || f.depth) return false;
		switch internal {
			case 0x1906 | 0x1909 | 0x190A | 0x8C40 | 0x8C41 | 0x8C3D | 0x8F94 | 0x8F95 | 0x8F96 | 0x8F97: return false;
			case _:
		}
		if (f.integer) return !f.noAlpha;
		return switch f.type {
			case F32: two ? has("EXT_color_buffer_float") && !f.noAlpha : has("WEBGL_color_buffer_float") && (internal == 0x1908 || internal == 0x8814);
			case F16: two ? (has("EXT_color_buffer_float") || has("EXT_color_buffer_half_float")) && !f.noAlpha : has("EXT_color_buffer_half_float");
			case 0x8C3B: has("EXT_color_buffer_float");
			case _: true;
		}
	}

	// a typed array's kind for a type (its width in bytes, signed or float)
	public static function arrayOf(type:Int):Int
		return switch type {
			case U16 | 0x8363 | 0x8033 | 0x8034 | F16 | 0x8D61: U16;
			case U32 | 0x84FA | 0x8368 | 0x8C3B | 0x8C3E: U32;
			case _: type;
		}

	// sRGB's colours in Display P3's numbers
	public static function toP3(px:Bytes):Bytes {
		var linear = [for (i in 0...256) i <= 10 ? i / 255 / 12.92 : Math.pow((i / 255 + 0.055) / 1.055, 2.4)], out = Bytes.alloc(px.length);
		inline function byte(v:Float):Int
			return Math.round(255 * (v <= 0.0031308 ? v * 12.92 : 1.055 * Math.pow(v, 1 / 2.4) - 0.055));
		for (i in 0...px.length >> 2) {
			var r = linear[px.get(i * 4)], g = linear[px.get(i * 4 + 1)], b = linear[px.get(i * 4 + 2)];
			out.set(i * 4, byte(0.822462 * r + 0.177538 * g));
			out.set(i * 4 + 1, byte(0.033194 * r + 0.966806 * g));
			out.set(i * 4 + 2, byte(0.017083 * r + 0.072397 * g + 0.91052 * b));
			out.set(i * 4 + 3, px.get(i * 4 + 3));
		}
		return out;
	}

	public static function typeBytes(type:Int):Int
		return switch type {
			case U8 | I8: 1;
			case U16 | I16 | F16 | 0x8D61: 2;
			case _: 4;
		}

	static function channelsOf(format:Int):Int
		return switch format {
			case 0x1908 | 0x8D99 | 0x8C42: 4;
			case 0x1907 | 0x8D98 | 0x8C40: 3;
			case 0x190A | 0x8227 | 0x8228: 2;
			case _: 1;
		}

	// a texel's bytes as a script gives them
	public static function texelBytes(format:Int, type:Int):Int
		return switch type {
			case 0x8033 | 0x8034 | 0x8363: 2;
			case 0x8368 | 0x8C3B | 0x8C3E | 0x84FA: 4;
			case 0x8DAD: 8;
			case _: channelsOf(format) * typeBytes(type);
		}

	static function half(h:Int):Float {
		var e = (h >> 10) & 31, m = h & 1023, s = h & 0x8000 != 0 ? -1.0 : 1.0;
		return e == 0 ? s * m / 16777216.0 : e == 31 ? (m == 0 ? s * Math.POSITIVE_INFINITY : Math.NaN) : s * Math.pow(2, e - 15) * (1 + m / 1024);
	}

	static function toHalf(v:Float):Int {
		var b = haxe.io.FPHelper.floatToI32(v), s = (b >>> 16) & 0x8000, e = ((b >>> 23) & 255) - 112, m = b & 0x7FFFFF;
		if (e >= 143) return s | 0x7C00 | (m != 0 ? 0x200 : 0);
		if (e >= 31) return s | 0x7C00;
		if (e <= 0) return e < -10 ? s : s | ((m | 0x800000) + (1 << (13 - e)) >> (14 - e));
		return s + (e << 10) + ((m + 0x1000) >> 13);
	}

	static function get(b:Bytes, at:Int, type:Int, normal:Bool):Float
		return switch type {
			case U8: normal ? b.get(at) / 255 : b.get(at);
			case I8: var v = b.get(at) << 24 >> 24; normal ? Math.max(v / 127, -1) : v;
			case U16: normal ? b.getUInt16(at) / 65535 : b.getUInt16(at);
			case I16: var v = b.getUInt16(at) << 16 >> 16; normal ? Math.max(v / 32767, -1) : v;
			case U32: var v:Float = b.getInt32(at); if (v < 0) v += 4294967296.0; normal ? v / 4294967295.0 : v;
			case I32: b.getInt32(at);
			case F16 | 0x8D61: half(b.getUInt16(at));
			case _: b.getFloat(at);
		}

	static function set(b:Bytes, at:Int, type:Int, normal:Bool, v:Float) {
		inline function whole(lo:Float, hi:Float):Int {
			var x = Math.isNaN(v) ? 0.0 : Math.min(Math.max(normal ? v * hi : v, lo), hi);
			return Std.int(normal ? Math.fround(x) : x);
		}
		switch type {
			case U8: b.set(at, whole(0, 255));
			case I8: b.set(at, whole(normal ? -127 : -128, 127) & 255);
			case U16: b.setUInt16(at, whole(0, 65535));
			case I16: b.setUInt16(at, whole(normal ? -32767 : -32768, 32767) & 65535);
			case U32: b.setInt32(at, Std.int(v >= 2147483648.0 ? v - 4294967296.0 : v));
			case I32: b.setInt32(at, Std.int(v));
			case F16 | 0x8D61: b.setUInt16(at, toHalf(v));
			case _: b.setFloat(at, v);
		}
	}

	// a small float's 5-bit exponent and m bits of mantissa
	static function small(v:Int, m:Int):Float {
		var e = v >> m, f = v & ((1 << m) - 1);
		return e == 0 ? f / (1 << m) / 16384 : e == 31 ? (f == 0 ? Math.POSITIVE_INFINITY : Math.NaN) : Math.pow(2, e - 15) * (1 + f / (1 << m));
	}

	// One script texel (format, type) into t: red, green, blue, alpha
	static function read(b:Bytes, at:Int, format:Int, type:Int, normal:Bool, t:Array<Float>) {
		switch type {
			case 0x8363:
				var v = b.getUInt16(at);
				t[0] = (v >> 11) / 31;
				t[1] = ((v >> 5) & 63) / 63;
				t[2] = (v & 31) / 31;
				t[3] = 1;
			case 0x8033:
				var v = b.getUInt16(at);
				t[0] = (v >> 12) / 15;
				t[1] = ((v >> 8) & 15) / 15;
				t[2] = ((v >> 4) & 15) / 15;
				t[3] = (v & 15) / 15;
			case 0x8034:
				var v = b.getUInt16(at);
				t[0] = (v >> 11) / 31;
				t[1] = ((v >> 6) & 31) / 31;
				t[2] = ((v >> 1) & 31) / 31;
				t[3] = v & 1;
			case 0x8368:
				var v = b.getInt32(at), k = normal ? 1023 : 1;
				t[0] = (v & 1023) / k;
				t[1] = ((v >> 10) & 1023) / k;
				t[2] = ((v >> 20) & 1023) / k;
				t[3] = (v >>> 30) / (normal ? 3 : 1);
			case 0x8C3B:
				var v = b.getInt32(at);
				t[0] = small(v & 2047, 6);
				t[1] = small((v >> 11) & 2047, 6);
				t[2] = small(v >>> 22, 5);
				t[3] = 1;
			case 0x8C3E:
				var v = b.getInt32(at), k = Math.pow(2, (v >>> 27) - 24);
				t[0] = (v & 511) * k;
				t[1] = ((v >> 9) & 511) * k;
				t[2] = ((v >> 18) & 511) * k;
				t[3] = 1;
			case _:
				var n = typeBytes(type);
				t[0] = t[1] = t[2] = 0;
				t[3] = 1;
				switch format {
					case 0x1906: t[3] = get(b, at, type, normal);
					case 0x1909: t[0] = t[1] = t[2] = get(b, at, type, normal);
					case 0x190A:
						t[0] = t[1] = t[2] = get(b, at, type, normal);
						t[3] = get(b, at + n, type, normal);
					case _: for (i in 0...channelsOf(format)) t[i] = get(b, at + i * n, type, normal);
				}
		}
	}

	// RGBA8 as an unsized format's channels, with the type's bits
	public static function reduce(src:Bytes, format:Int, type:Int):Bytes {
		if ((format == 0x1907 || format == 0x1908) && type != 0x8363 && type != 0x8033 && type != 0x8034 || format > 0x2000) return src;
		var out = Bytes.alloc(src.length), i = 0;
		inline function cut(v:Int, bits:Int):Int {
			var top = (1 << bits) - 1;
			return Std.int(Std.int(v * top / 255 + 0.5) * 255 / top + 0.5);
		}
		while (i < src.length) {
			var r = src.get(i), g = src.get(i + 1), b = src.get(i + 2), a = src.get(i + 3);
			if (format == 0x1906) r = g = b = 0;
			else if (format == 0x1909 || format == 0x190A) g = b = r;
			switch type {
				case 0x8363:
					r = cut(r, 5);
					g = cut(g, 6);
					b = cut(b, 5);
				case 0x8033:
					r = cut(r, 4);
					g = cut(g, 4);
					b = cut(b, 4);
					a = cut(a, 4);
				case 0x8034:
					r = cut(r, 5);
					g = cut(g, 5);
					b = cut(b, 5);
					a = a > 127 ? 255 : 0;
				case _:
			}
			out.set(i, r);
			out.set(i + 1, g);
			out.set(i + 2, b);
			out.set(i + 3, a);
			i += 4;
		}
		return out;
	}

	// A script's pixels (rows of stride bytes, images of imageStride, from
	// offset) as this format's, tightly packed
	public function unpack(src:Bytes, offset:Int, stride:Int, imageStride:Int, w:Int, h:Int, d:Int, format:Int, type:Int, flip:Bool, premultiply:Bool):Bytes {
		var texel = texelBytes(format, type), out = Bytes.alloc(w * h * d * bytes), row = w * bytes;
		var last = offset + (d - 1) * imageStride + (h - 1) * stride + w * texel;
		if (last > src.length || offset < 0) return out;
		var half = type == 0x8D61 ? F16 : type;
		var same = half == this.type && texel == bytes && (channelsOf(format) == channels || texel == 4 && this.type > 0x8000);
		// (a depth's data: U16, U32, 24 bits and 8, or floats)
		if (depth) {
			for (z in 0...d) for (y in 0...h) for (x in 0...w) {
				var at = offset + z * imageStride + y * stride + x * texel;
				var v = type == 0x84FA ? (src.getInt32(at) >>> 8) / 16777215 : get(src, at, type, true);
				out.setFloat((z * h + (flip ? h - 1 - y : y)) * row + x * bytes, v);
			}
			return out;
		}
		if (same && !premultiply && !noAlpha) {
			if (!flip && stride == row && imageStride == row * h) out.blit(0, src, offset, row * h * d);
			else for (z in 0...d) for (y in 0...h) out.blit((z * h + (flip ? h - 1 - y : y)) * row, src, offset + z * imageStride + y * stride, row);
			return out;
		}
		var rgb8 = this.type == U8 && channels == 4 && type == U8 && !integer && (format == 0x1907 || format == 0x1908) && !premultiply;
		var t = [0.0, 0.0, 0.0, 1.0], n = typeBytes(this.type), normal = !integer;
		for (z in 0...d) for (y in 0...h) {
			var from = offset + z * imageStride + y * stride, to = (z * h + (flip ? h - 1 - y : y)) * row;
			for (x in 0...w) {
				if (rgb8) {
					out.set(to, src.get(from));
					out.set(to + 1, src.get(from + 1));
					out.set(to + 2, src.get(from + 2));
					out.set(to + 3, noAlpha || texel == 3 ? 255 : src.get(from + 3));
				} else {
					read(src, from, format, type, normal, t);
					if (premultiply) for (i in 0...3) t[i] *= t[3];
					if (noAlpha) t[3] = 1;
					write(out, to, n, normal, t);
				}
				from += texel;
				to += bytes;
			}
		}
		return out;
	}

	function write(out:Bytes, at:Int, n:Int, normal:Bool, t:Array<Float>) {
		switch type {
			case 0x8368:
				inline function bits(i:Int, hi:Int)
					return Std.int(Math.max(0, Math.min(normal ? Math.fround(t[i] * hi) : t[i], hi)));
				out.setInt32(at, bits(0, 1023) | bits(1, 1023) << 10 | bits(2, 1023) << 20 | bits(3, 3) << 30);
			case 0x8C3B:
				// (a half's, its sign dropped)
				inline function bits(i:Int, drop:Int)
					return t[i] <= 0 ? 0 : toHalf(t[i]) >> drop;
				out.setInt32(at, bits(0, 4) | bits(1, 4) << 11 | bits(2, 5) << 22);
			case 0x8C3E:
				var top = Math.max(Math.max(t[0], t[1]), Math.max(t[2], 1e-9));
				var e = Std.int(Math.max(0, Math.ffloor(Math.log(top) / Math.log(2)) + 16));
				if (e > 31) e = 31;
				var k = Math.pow(2, e - 24);
				inline function bits(i:Int)
					return Std.int(Math.max(0, Math.min(Math.fround(t[i] / k), 511)));
				out.setInt32(at, bits(0) | bits(1) << 9 | bits(2) << 18 | e << 27);
			case _:
				for (i in 0...channels) set(out, at + i * n, type, normal, t[i]);
		}
	}

	// This format's texels (w x h, tightly packed) into a script's array, for readPixels
	public function pack(src:Bytes, w:Int, h:Int, dst:Bytes, offset:Int, end:Int, stride:Int, format:Int, type:Int) {
		var texel = texelBytes(format, type), own = channelsFormat(), t = [0.0, 0.0, 0.0, 1.0], n = typeBytes(type), normal = !integer;
		var same = type == this.type && texel == bytes && !noAlpha;
		for (y in 0...h) {
			var from = y * w * bytes, to = offset + y * stride;
			if (same && to + w * bytes <= end) {
				dst.blit(to, src, from, w * bytes);
				continue;
			}
			for (x in 0...w) {
				if (to + texel > end) return;
				read(src, from, own, this.type, normal, t);
				if (noAlpha) t[3] = 1;
				if (format == 0x1906) set(dst, to, type, normal, t[3]);
				else for (i in 0...channelsOf(format)) set(dst, to + i * n, type, normal, t[i]);
				from += bytes;
				to += texel;
			}
		}
	}

	function channelsFormat():Int
		return channels == 4 ? 0x1908 : channels == 2 ? 0x8227 : channels == 3 ? 0x1907 : 0x1903;

	// an attribute's component as a float (a back end without its format)
	public static function component(b:Bytes, at:Int, type:Int, normal:Bool):Float
		return type == 0x140C ? b.getInt32(at) / 65536 : get(b, at, type, normal);
}
