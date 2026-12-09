package helder.engine.css;

import helder.core.css.CssColors.CssColorValue;
import helder.engine.css.CssGroups;
import helder.engine.css.CssTerm;

// Fast inline-style patcher for animations/rAF loops that only mutate
// `transform`, `opacity`, and/or `background-color` on an element's `style`
// attribute. Bypasses selector matching, CSS tokenization/parsing,
// CssResolver, and CssIntern/styleTable/shared map growth (preventing
// per-frame table leaks on unique inline values).
//
// Returns null whenever anything outside the safe fast subset occurs so the
// caller falls back seamlessly to the full CSS cascade.
class FastInline {
	static inline var BIT_TRANSFORM = 1;
	static inline var BIT_OPACITY = 2;
	static inline var BIT_BGCOLOR = 4;

	static final EFFECTS_IDX = CssProperties.groups.indexOf("effects");
	static final BG_IDX = CssProperties.groups.indexOf("background");

	// Result holder (reused across calls, zero per-element allocation)
	public static var lastMask = 0;

	static final oldNames:Array<String> = [];
	static final oldVals:Array<String> = [];
	static final newNames:Array<String> = [];
	static final newVals:Array<String> = [];

	public static function patch(styles:CssComputing, oldStyle:CssStyle, oldAttr:String, newAttr:String, importantFast:Int):Null<CssStyle> {
		lastMask = 0;
		if (!scanDecls(oldAttr, oldNames, oldVals)) return null;
		if (!scanDecls(newAttr, newNames, newVals)) return null;

		var newTransform:Null<String> = null;
		var newOpacity:Null<String> = null;
		var newBgColor:Null<String> = null;
		var oldTransform:Null<String> = null;
		var oldOpacity:Null<String> = null;
		var oldBgColor:Null<String> = null;

		// Verify every old declaration is preserved (identical if non-fast, still present if fast)
		for (i in 0...oldNames.length) {
			var name = oldNames[i], val = oldVals[i];
			var found = findLast(newNames, name);
			if (found < 0) return null; // a property was removed -> needs full cascade to restore stylesheet value
			switch name {
				case "transform": oldTransform = val;
				case "opacity": oldOpacity = val;
				case "background-color": oldBgColor = val;
				case _:
					if (newVals[found] != val) return null; // non-fast property changed
			}
		}

		var mask = 0;
		var hasBgShorthand = false;
		for (i in 0...newNames.length) {
			var name = newNames[i], val = newVals[i];
			switch name {
				case "transform":
					newTransform = val;
				case "opacity":
					newOpacity = val;
				case "background-color":
					newBgColor = val;
				case "all":
					return null;
				case _:
					if (name == "background") hasBgShorthand = true;
					// Non-fast property must have existed with identical value in oldAttr
					var oi = findLast(oldNames, name);
					if (oi < 0 || oldVals[oi] != val) return null;
			}
		}

		if (newTransform != null && newTransform != oldTransform) mask |= BIT_TRANSFORM;
		if (newOpacity != null && newOpacity != oldOpacity) mask |= BIT_OPACITY;
		if (newBgColor != null && newBgColor != oldBgColor) mask |= BIT_BGCOLOR;

		// Nothing changed!
		if (mask == 0) {
			lastMask = 0;
			return oldStyle;
		}
		// `background` shorthand alongside `background-color` may follow and override it
		if ((mask & BIT_BGCOLOR) != 0 && hasBgShorthand) return null;
		// Any changed property overridden by !important in a stylesheet -> full cascade
		if ((mask & importantFast) != 0) return null;

		var parsedTransform:Null<Array<CssTerm>> = null;
		if ((mask & BIT_TRANSFORM) != 0) {
			parsedTransform = parseTransform(newTransform);
			if (parsedTransform == null) return null;
		}
		var parsedOpacity = Math.NaN;
		if ((mask & BIT_OPACITY) != 0) {
			parsedOpacity = parseOpacity(newOpacity);
			if (Math.isNaN(parsedOpacity)) return null;
		}
		var parsedBg:Null<CssRgba> = null;
		if ((mask & BIT_BGCOLOR) != 0) {
			parsedBg = parseColor(newBgColor);
			if (parsedBg == null) return null;
		}

		var groups:Array<CssGroup> = [for (g in 0...CssGroups.COUNT) @:privateAccess oldStyle.group(g)];
		if ((mask & (BIT_TRANSFORM | BIT_OPACITY)) != 0) {
			var eg:CssEffectsGroup = cast @:privateAccess groups[EFFECTS_IDX].copy();
			if (parsedTransform != null) @:privateAccess {
				eg.forget(Transform);
				eg.transform = parsedTransform;
			}
			if (!Math.isNaN(parsedOpacity)) @:privateAccess {
				eg.forget(Opacity);
				eg.opacity = parsedOpacity;
			}
			groups[EFFECTS_IDX] = eg;
		}
		if (parsedBg != null) {
			var bg:CssBackgroundGroup = cast @:privateAccess groups[BG_IDX].copy();
			@:privateAccess {
				bg.forget(BackgroundColor);
				bg.backgroundColor = parsedBg;
			}
			groups[BG_IDX] = bg;
		}

		var next = @:privateAccess new CssStyle(styles, groups, oldStyle.customs);
		@:privateAccess {
			if (oldStyle.reads != null) next.read(oldStyle.reads);
			next.readVars(oldStyle.vars);
		}
		lastMask = mask;
		return next;
	}

	static function findLast(names:Array<String>, target:String):Int {
		var i = names.length;
		while (--i >= 0) if (names[i] == target) return i;
		return -1;
	}

	// Scan simple `prop: value; ...` list; returns false on comments, quotes, escapes, !important, var/env/attr/calc.
	static function scanDecls(s:String, names:Array<String>, vals:Array<String>):Bool {
		names.resize(0);
		vals.resize(0);
		var len = s.length;
		var i = 0;
		while (i < len) {
			while (i < len && (StringTools.fastCodeAt(s, i) <= 32 || StringTools.fastCodeAt(s, i) == ";".code)) i++;
			if (i >= len) break;
			var ns = i;
			while (i < len) {
				var c = StringTools.fastCodeAt(s, i);
				if (c == ":".code) break;
				if (c == ";".code || c == "/".code || c == "\\".code || c == "\"".code || c == "'".code) return false;
				i++;
			}
			if (i >= len) return false;
			var ne = i;
			while (ne > ns && StringTools.fastCodeAt(s, ne - 1) <= 32) ne--;
			if (ne <= ns) return false;
			var name = s.substr(ns, ne - ns).toLowerCase();
			i++; // skip ':'
			while (i < len && StringTools.fastCodeAt(s, i) <= 32) i++;
			var vs = i;
			while (i < len) {
				var c = StringTools.fastCodeAt(s, i);
				if (c == ";".code) break;
				if (c == "!".code || c == "/".code || c == "\\".code || c == "\"".code || c == "'".code) return false;
				i++;
			}
			var ve = i;
			while (ve > vs && StringTools.fastCodeAt(s, ve - 1) <= 32) ve--;
			if (ve <= vs) return false;
			var val = s.substr(vs, ve - vs);
			var lv = val.toLowerCase();
			if (lv.indexOf("var(") >= 0 || lv.indexOf("env(") >= 0 || lv.indexOf("attr(") >= 0 || lv.indexOf("calc(") >= 0) return false;
			if (CssKeyword.wide(lv)) return false;
			// Deduplicate earlier declaration of same property name
			var prev = findLast(names, name);
			if (prev >= 0) {
				vals[prev] = val;
			} else {
				names.push(name);
				vals.push(val);
			}
		}
		return true;
	}

	static function parseOpacity(s:String):Float {
		var len = s.length;
		if (len == 0) return Math.NaN;
		var n = parseNumAt(s, 0, len);
		if (n == null || n.next != len) return Math.NaN;
		var v = n.val;
		return v < 0 ? 0.0 : v > 1 ? 1.0 : v;
	}

	static final NONE_TERMS:Array<CssTerm> = [Keyword("none")];

	static function parseTransform(s:String):Null<Array<CssTerm>> {
		var len = s.length;
		if (len == 0) return null;
		if (len == 4 && s.toLowerCase() == "none") return NONE_TERMS;
		var out:Array<CssTerm> = [];
		var i = 0;
		while (i < len) {
			while (i < len && StringTools.fastCodeAt(s, i) <= 32) i++;
			if (i >= len) break;
			var fs = i;
			while (i < len) {
				var c = StringTools.fastCodeAt(s, i);
				if (c == "(".code) break;
				if (c <= 32 || c == ")".code) return null;
				i++;
			}
			if (i >= len) return null;
			var fn = s.substr(fs, i - fs).toLowerCase();
			i++; // skip '('
			var close = s.indexOf(")", i);
			if (close < 0) return null;
			var args:Array<CssTerm> = [];
			switch fn {
				case "translate" | "translatex" | "translatey" | "translate3d":
					var p = i;
					var count = 0;
					while (p < close) {
						var t = parseLenArg(s, p, close);
						if (t == null) return null;
						args.push(t);
						p = lastNext;
						count++;
						if (p < close) {
							if (StringTools.fastCodeAt(s, p) != ",".code) return null;
							p++;
						}
					}
					if (fn == "translate" && (count < 1 || count > 2)) return null;
					if ((fn == "translatex" || fn == "translatey") && count != 1) return null;
					if (fn == "translate3d" && count != 3) return null;
				case "rotate" | "rotatez":
					var t = parseAngleArg(s, i, close);
					if (t == null || lastNext != close) return null;
					args.push(t);
				case "scale" | "scalex" | "scaley" | "scale3d":
					var p = i;
					var count = 0;
					while (p < close) {
						var n = parseNumAt(s, p, close);
						if (n == null) return null;
						p = n.next;
						var v = n.val;
						if (p < close && StringTools.fastCodeAt(s, p) == "%".code) {
							v /= 100.0;
							p++;
							while (p < close && StringTools.fastCodeAt(s, p) <= 32) p++;
						}
						args.push(Number(v, false));
						count++;
						if (p < close) {
							if (StringTools.fastCodeAt(s, p) != ",".code) return null;
							p++;
						}
					}
					if (fn == "scale" && (count < 1 || count > 2)) return null;
					if ((fn == "scalex" || fn == "scaley") && count != 1) return null;
					if (fn == "scale3d" && count != 3) return null;
				case "matrix":
					var p = i;
					var count = 0;
					while (p < close) {
						var n = parseNumAt(s, p, close);
						if (n == null) return null;
						args.push(Number(n.val, false));
						p = n.next;
						count++;
						if (p < close) {
							if (StringTools.fastCodeAt(s, p) != ",".code) return null;
							p++;
						}
					}
					if (count != 6) return null;
				case _:
					return null;
			}
			out.push(Func(fn, args));
			i = close + 1;
		}
		return out.length > 0 ? out : null;
	}

	static var lastNext = 0;

	static function parseLenArg(s:String, p:Int, e:Int):Null<CssTerm> {
		var n = parseNumAt(s, p, e);
		if (n == null) return null;
		var q = n.next;
		if (q < e && StringTools.fastCodeAt(s, q) == "%".code) {
			q++;
			while (q < e && StringTools.fastCodeAt(s, q) <= 32) q++;
			lastNext = q;
			return Percentage(n.val);
		}
		if (q + 1 < e && (StringTools.fastCodeAt(s, q) | 32) == "p".code && (StringTools.fastCodeAt(s, q + 1) | 32) == "x".code) {
			q += 2;
			while (q < e && StringTools.fastCodeAt(s, q) <= 32) q++;
			lastNext = q;
			return Dimension(n.val, "px");
		}
		if (n.val == 0 && (q == e || StringTools.fastCodeAt(s, q) == ",".code)) {
			lastNext = q;
			return Dimension(0, "px");
		}
		return null;
	}

	static function parseAngleArg(s:String, p:Int, e:Int):Null<CssTerm> {
		var n = parseNumAt(s, p, e);
		if (n == null) return null;
		var q = n.next;
		var us = q;
		while (q < e && ((StringTools.fastCodeAt(s, q) | 32) >= 97 && (StringTools.fastCodeAt(s, q) | 32) <= 122)) q++;
		var unit = q > us ? s.substr(us, q - us).toLowerCase() : "";
		while (q < e && StringTools.fastCodeAt(s, q) <= 32) q++;
		lastNext = q;
		return switch unit {
			case "deg" | "rad" | "grad" | "turn": Dimension(n.val, unit);
			case "" if (n.val == 0): Dimension(0, "deg");
			case _: null;
		}
	}

	static final TRANSPARENT_RGBA = {
		var c = @:privateAccess new CssRgba(null, 0.0, 0.0, 0.0, 0.0, [Color({space: "srgb", c: [0.0, 0.0, 0.0], alpha: 0.0})]);
		@:privateAccess c.id = 0;
		c;
	};

	static function parseColor(s:String):Null<CssRgba> {
		var len = s.length;
		if (len == 11 && s.toLowerCase() == "transparent") return TRANSPARENT_RGBA;
		var argb = fastColorArgb(s);
		if (argb == null) return null;
		var a = ((argb >>> 24) & 255) / 255.0;
		var r = ((argb >> 16) & 255) / 255.0;
		var g = ((argb >> 8) & 255) / 255.0;
		var b = (argb & 255) / 255.0;
		var cv:CssColorValue = {space: "srgb", c: [r, g, b], alpha: a};
		var rgba = @:privateAccess new CssRgba(null, r, g, b, a, [Color(cv)]);
		@:privateAccess rgba.id = 0;
		return rgba;
	}

	public static function fastColorArgb(s:String):Null<Int> {
		var len = s.length;
		var i = 0;
		while (i < len && StringTools.fastCodeAt(s, i) <= 32) i++;
		var end = len;
		while (end > i && StringTools.fastCodeAt(s, end - 1) <= 32) end--;
		var n = end - i;
		if (n < 4) return null;
		var c0 = StringTools.fastCodeAt(s, i);
		if (c0 == "#".code) {
			if (n == 7) {
				var r = hex2(s, i + 1), g = hex2(s, i + 3), b = hex2(s, i + 5);
				return r >= 0 && g >= 0 && b >= 0 ? (0xFF000000 | (r << 16) | (g << 8) | b) : null;
			}
			if (n == 4) {
				var r = hex1(StringTools.fastCodeAt(s, i + 1));
				var g = hex1(StringTools.fastCodeAt(s, i + 2));
				var b = hex1(StringTools.fastCodeAt(s, i + 3));
				return r >= 0 && g >= 0 && b >= 0 ? (0xFF000000 | ((r * 17) << 16) | ((g * 17) << 8) | (b * 17)) : null;
			}
			if (n == 9) {
				var r = hex2(s, i + 1), g = hex2(s, i + 3), b = hex2(s, i + 5), a = hex2(s, i + 7);
				return r >= 0 && g >= 0 && b >= 0 && a >= 0 ? ((a << 24) | (r << 16) | (g << 8) | b) : null;
			}
			return null;
		}
		if (StringTools.fastCodeAt(s, end - 1) != ")".code) return null;
		var lc0 = c0 | 32, c1 = StringTools.fastCodeAt(s, i + 1) | 32, c2 = StringTools.fastCodeAt(s, i + 2) | 32;
		var isHsl = lc0 == "h".code && c1 == "s".code && c2 == "l".code;
		var isRgb = !isHsl && lc0 == "r".code && c1 == "g".code && c2 == "b".code;
		if (!isHsl && !isRgb) return null;
		var p = i + 3;
		if (p < end && (StringTools.fastCodeAt(s, p) | 32) == "a".code) p++;
		if (p >= end || StringTools.fastCodeAt(s, p) != "(".code) return null;
		p++;
		var e = end - 1;
		var n = parseNumAt(s, p, e);
		if (n == null) return null;
		var v0 = n.val;
		p = n.next;
		if (p >= e || StringTools.fastCodeAt(s, p) != ",".code) return null;
		p++;
		n = parseNumAt(s, p, e);
		if (n == null) return null;
		var v1 = n.val;
		p = n.next;
		if (isHsl) {
			if (p >= e || StringTools.fastCodeAt(s, p) != "%".code) return null;
			p++;
			while (p < e && StringTools.fastCodeAt(s, p) <= 32) p++;
		}
		if (p >= e || StringTools.fastCodeAt(s, p) != ",".code) return null;
		p++;
		n = parseNumAt(s, p, e);
		if (n == null) return null;
		var v2 = n.val;
		p = n.next;
		if (isHsl) {
			if (p >= e || StringTools.fastCodeAt(s, p) != "%".code) return null;
			p++;
			while (p < e && StringTools.fastCodeAt(s, p) <= 32) p++;
		}
		var v3 = 1.0;
		if (p < e) {
			if (StringTools.fastCodeAt(s, p) != ",".code) return null;
			p++;
			n = parseNumAt(s, p, e);
			if (n == null) return null;
			v3 = n.val;
			p = n.next;
			if (p < e && StringTools.fastCodeAt(s, p) == "%".code) {
				v3 /= 100.0;
				p++;
				while (p < e && StringTools.fastCodeAt(s, p) <= 32) p++;
			}
		}
		if (p != e) return null;
		var a = clamp255(v3 * 255.0);
		if (isRgb) return (a << 24) | (clamp255(v0) << 16) | (clamp255(v1) << 8) | clamp255(v2);
		var h = ((v0 % 360.0) + 360.0) % 360.0;
		var sat = v1 < 0 ? 0.0 : v1 > 100 ? 1.0 : v1 / 100.0;
		var lig = v2 < 0 ? 0.0 : v2 > 100 ? 1.0 : v2 / 100.0;
		var c = (1.0 - Math.abs(2.0 * lig - 1.0)) * sat;
		var h60 = h / 60.0;
		var x = c * (1.0 - Math.abs((h60 % 2.0) - 1.0));
		var m = lig - c * 0.5;
		var r = 0.0, g = 0.0, b = 0.0;
		if (h60 < 1) { r = c; g = x; }
		else if (h60 < 2) { r = x; g = c; }
		else if (h60 < 3) { g = c; b = x; }
		else if (h60 < 4) { g = x; b = c; }
		else if (h60 < 5) { r = x; b = c; }
		else { r = c; b = x; }
		return (a << 24) | (clamp255((r + m) * 255.0) << 16) | (clamp255((g + m) * 255.0) << 8) | clamp255((b + m) * 255.0);
	}

	// (clamped before rounding: a huge value overflows Int)
	static inline function clamp255(v:Float):Int
		return v > 0 ? (v < 255 ? Math.round(v) : 255) : 0;

	static inline function isDigit(c:Int):Bool
		return c >= 48 && c <= 57;

	static inline function hex1(c:Int):Int
		return c >= 48 && c <= 57 ? c - 48 : c >= 97 && c <= 102 ? c - 87 : c >= 65 && c <= 70 ? c - 55 : -1;

	static inline function hex2(s:String, i:Int):Int {
		var a = hex1(StringTools.fastCodeAt(s, i)), b = hex1(StringTools.fastCodeAt(s, i + 1));
		return a >= 0 && b >= 0 ? (a << 4) | b : -1;
	}

	static final numOut = new FastNum();

	static function parseNumAt(s:String, p:Int, e:Int):Null<FastNum> {
		while (p < e && StringTools.fastCodeAt(s, p) <= 32) p++;
		if (p >= e) return null;
		var neg = false;
		var c = StringTools.fastCodeAt(s, p);
		if (c == "-".code) {
			neg = true;
			p++;
		} else if (c == "+".code) p++;
		var val = 0.0, digits = 0;
		while (p < e) {
			c = StringTools.fastCodeAt(s, p);
			if (c >= 48 && c <= 57) {
				val = val * 10 + (c - 48);
				digits++;
				p++;
			} else break;
		}
		if (p < e && StringTools.fastCodeAt(s, p) == ".".code) {
			// (CSS has no "1.": the full parser decides)
			if (p + 1 >= e || !isDigit(StringTools.fastCodeAt(s, p + 1))) return null;
			p++;
			var scale = 0.1;
			while (p < e) {
				c = StringTools.fastCodeAt(s, p);
				if (c >= 48 && c <= 57) {
					val += (c - 48) * scale;
					scale *= 0.1;
					digits++;
					p++;
				} else break;
			}
		}
		if (digits == 0) return null;
		if (p < e && (StringTools.fastCodeAt(s, p) == "e".code || StringTools.fastCodeAt(s, p) == "E".code)) return null;
		while (p < e && StringTools.fastCodeAt(s, p) <= 32) p++;
		numOut.val = neg ? -val : val;
		numOut.next = p;
		return numOut;
	}
}

private class FastNum {
	public var val = 0.0;
	public var next = 0;

	public function new() {}
}
