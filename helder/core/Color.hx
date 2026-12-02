package helder.core;

#if !macro
import helder.core.math.Vec4;
#end

// A colour as 0xAARRGGBB (straight alpha), helder's one colour: ui's,
// canvas' and sprite's (TypeScript's Color: a number or a CSS string).
// From an Int literal written 0xRRGGBB it is opaque only through rgb():
// `Color.rgb(0x3366ff)`; `Color.rgba(0x3366ff, 0.5)`; TRANSPARENT is 0. A
// CSS string converts too, a literal's parsed when compiled (`var c:Color
// = '#3366ff'`), another's when run (parse). A shader's colour is a Vec4
// (toVec4).
@:typescript
abstract Color(Int) from Int to Int {
	public static inline var TRANSPARENT:Color = 0;
	public static inline var BLACK:Color = 0xFF000000;
	public static inline var WHITE:Color = 0xFFFFFFFF;

	public static inline function rgb(rgb:Int):Color
		return 0xFF000000 | (rgb & 0xFFFFFF);

	public static inline function rgba(rgb:Int, alpha:Float):Color
		return (Std.int(clamp(alpha) * 255 + 0.5) << 24) | (rgb & 0xFFFFFF);

	@:from public static macro function ofString(e:haxe.macro.Expr.ExprOf<String>):haxe.macro.Expr {
		switch e.expr {
			case EConst(CString(s, _)):
				var c = tryParse(s);
				if (c == null) haxe.macro.Context.error('Not a colour: $s', e.pos);
				return macro($v{c} : helder.core.Color);
			default:
		}
		return macro helder.core.Color.parse($e);
	}

	public var a(get, never):Int;
	public var r(get, never):Int;
	public var g(get, never):Int;
	public var b(get, never):Int;

	inline function get_a()
		return (this >>> 24) & 0xFF;

	inline function get_r()
		return (this >> 16) & 0xFF;

	inline function get_g()
		return (this >> 8) & 0xFF;

	inline function get_b()
		return this & 0xFF;

	// this colour with its alpha multiplied by f
	public inline function fade(f:Float):Color
		return (Std.int(a * clamp(f) + 0.5) << 24) | (this & 0xFFFFFF);

	// the colour a fraction t of the way from a to b (each channel)
	public static function mix(a:Color, b:Color, t:Float):Color {
		inline function ch(x:Int, y:Int):Int
			return Std.int(x + (y - x) * t + 0.5);
		return (ch(a.a, b.a) << 24) | (ch(a.r, b.r) << 16) | (ch(a.g, b.g) << 8) | ch(a.b, b.b);
	}

	// the colour a fraction t of the way from a to b with their alphas
	// premultiplied, as CSS interpolates (transparent to red: red fading in,
	// not through black)
	public static function between(a:Color, b:Color, t:Float):Color {
		var aa = a.a / 255, ba = b.a / 255, alpha = aa + (ba - aa) * t;
		if (alpha <= 0) return TRANSPARENT;
		inline function ch(x:Int, y:Int):Int {
			var v = (x * aa + (y * ba - x * aa) * t) / alpha;
			return Std.int(Math.max(0, Math.min(255, v + 0.5)));
		}
		return (Std.int(alpha * 255 + 0.5) << 24) | (ch(a.r, b.r) << 16) | (ch(a.g, b.g) << 8) | ch(a.b, b.b);
	}

	#if !macro
	// its channels as floats, 0 to 1 (straight, as written: sRGB), for shaders
	public inline function toVec4():Vec4
		return new Vec4(r / 255, g / 255, b / 255, a / 255);
	#end

	// "#RRGGBBAA" (built a character at a time: animated colours make one a frame)
	public function toHex():String {
		inline function digit(d:Int):Int
			return d < 10 ? "0".code + d : "A".code - 10 + d;
		var s = new StringBuf();
		s.addChar("#".code);
		inline function byte(v:Int) {
			s.addChar(digit(v >> 4));
			s.addChar(digit(v & 15));
		}
		byte(r);
		byte(g);
		byte(b);
		byte(a);
		return s.toString();
	}

	// a CSS colour (helder.core.css's CssColors: any of Color 4's and 5's, to
	// sRGB, clipped; a hex's # may be left out); anything else throws
	public static function parse(s:String):Color {
		var c = tryParse(s);
		if (c == null) throw "Color.parse: " + s;
		return c;
	}

	// as parse, null when it is not one
	public static function tryParse(s:String):Null<Color> {
		final t = StringTools.trim(s);
		// (a hex without its #, as helder's colours were written before)
		return helder.core.css.CssColors.argb(~/^([0-9a-fA-F]{3,4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/.match(t) ? "#" + t : t);
	}

	static inline function clamp(f:Float):Float
		return f < 0 ? 0 : f > 1 ? 1 : f;
}
