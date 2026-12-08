package helder.engine.ui.box;

import helder.engine.dom.Element;

using StringTools;

// HTML's image source selection (4.8.4.3, "select an image source"): an
// img's srcset and sizes, or its <picture>'s first <source> whose media
// matches and whose type is decoded, at the window's pixel ratio. Each
// candidate's density is its x, or its width over the width sizes gives
// (its first condition that matches, else its last, 100vw by default); the
// src a 1x candidate where no candidate gives a width. The one chosen: the
// least dense at the ratio or above, else the densest. Media conditions
// read here are the ones images use: widths, heights and resolutions,
// min- and max-, orientation, and, or (a comma), not.
class ImageSource {
	// the URL an img shows in a viewport of width by height at ratio (device pixels a CSS pixel); null: none
	public static function pick(img:Element, width:Float, height:Float, ratio:Float):Null<String> {
		var p = img.parentElement;
		if (p != null && p.localName == "picture") {
			var c = p.firstElementChild;
			while (c != null && c != img) {
				if (c.localName == "source") {
					var set = c.getAttribute("srcset"), media = c.getAttribute("media"), type = c.getAttribute("type");
					if (set != null && (media == null || media.trim() == "" || matches(media, width, height, ratio)) && (type == null || type.trim() == "" || decoded(type))) {
						var found = choose(candidates(set, c.getAttribute("sizes"), null, width, height, ratio), ratio);
						if (found != null) return found;
					}
				}
				c = c.nextElementSibling;
			}
		}
		var src = img.getAttribute("src"), set = img.getAttribute("srcset");
		if (set == null || set.trim() == "") return src == null || src == "" ? null : src;
		return choose(candidates(set, img.getAttribute("sizes"), src, width, height, ratio), ratio) ?? src;
	}

	// (the candidates and their densities; src one of 1 where none gives a width or a density of 1)
	static function candidates(set:String, sizes:Null<String>, src:Null<String>, width:Float, height:Float, ratio:Float):Array<{url:String, density:Float}> {
		var parsed = srcset(set), out = [], widths = false, one = false;
		var slot = 0.0;
		for (c in parsed) if (c.w > 0) widths = true;
		if (widths) slot = sized(sizes, width, height, ratio);
		for (c in parsed) {
			var d = c.w > 0 ? (slot > 0 ? c.w / slot : 0) : c.x > 0 ? c.x : 1;
			if (d <= 0) continue;
			if (d == 1) one = true;
			out.push({url: c.url, density: d});
		}
		if (src != null && src != "" && !widths && !one) out.push({url: src, density: 1});
		return out;
	}

	static function choose(list:Array<{url:String, density:Float}>, ratio:Float):Null<String> {
		var best:Null<{url:String, density:Float}> = null, densest:Null<{url:String, density:Float}> = null;
		for (c in list) {
			if (c.density >= ratio && (best == null || c.density < best.density)) best = c;
			if (densest == null || c.density > densest.density) densest = c;
		}
		return (best ?? densest)?.url;
	}

	// A srcset's candidates, as HTML parses them: a URL, then its descriptors up to a comma outside parentheses (a
	// URL's own commas kept: a data: URL's); a candidate's width (w) or density (x), 0 where it gives none.
	public static function srcset(s:String):Array<{url:String, w:Float, x:Float}> {
		var out = [], k = 0, n = s.length;
		inline function space(c:Int):Bool
			return c == 32 || c == 9 || c == 10 || c == 12 || c == 13;
		while (k < n) {
			while (k < n && (space(s.fastCodeAt(k)) || s.fastCodeAt(k) == ",".code)) k++;
			if (k >= n) break;
			var start = k;
			while (k < n && !space(s.fastCodeAt(k))) k++;
			var url = s.substring(start, k), descriptors = "";
			if (url.endsWith(",")) {
				while (url.endsWith(",")) url = url.substr(0, url.length - 1);
			} else {
				var d = k, parens = false;
				while (k < n && (s.fastCodeAt(k) != ",".code || parens)) {
					var c = s.fastCodeAt(k);
					if (c == "(".code) parens = true else if (c == ")".code) parens = false;
					k++;
				}
				descriptors = s.substring(d, k).trim();
			}
			// (each kind once, a height only beside a width; anything else: no candidate)
			var w = 0.0, x = 0.0, h = 0.0, dense = false, bad = false;
			for (t in words(descriptors)) {
				var text = t.substr(0, t.length - 1), v = Std.parseFloat(text);
				switch t.charAt(t.length - 1) {
					case "w" if (INTEGER.match(text) && v > 0 && w == 0 && !dense): w = v;
					case "x" if (NUMBER.match(text) && v >= 0 && w == 0 && h == 0 && !dense):
						x = v;
						dense = true;
					case "h" if (INTEGER.match(text) && v > 0 && h == 0 && !dense): h = v;
					case _: bad = true;
				}
			}
			if (h > 0 && w == 0) bad = true;
			if (!bad && url != "") out.push({url: url, w: w, x: x});
		}
		return out;
	}

	static final INTEGER = ~/^[0-9]+$/;
	static final NUMBER = ~/^-?([0-9]+(\.[0-9]+)?|\.[0-9]+)([eE][-+]?[0-9]+)?$/;

	// (the width sizes gives: its first entry whose condition matches, else the last's; 100vw where none is given)
	static function sized(sizes:Null<String>, width:Float, height:Float, ratio:Float):Float {
		if (sizes == null || sizes.trim() == "") return width;
		for (part in split(sizes)) {
			var p = part.trim(), cond = "", len = p;
			if (p.startsWith("(") || p.toLowerCase().startsWith("not ")) {
				var close = closing(p);
				cond = p.substr(0, close + 1);
				len = p.substr(close + 1).trim();
			}
			if (cond != "" && !matches(cond, width, height, ratio)) continue;
			var v = length(len, width, height);
			if (!Math.isNaN(v) && v >= 0) return v;
		}
		return width;
	}

	// (where a condition's parentheses end, a "not" before them)
	static function closing(p:String):Int {
		var depth = 0, opened = false;
		for (k in 0...p.length) {
			var c = p.fastCodeAt(k);
			if (c == "(".code) {
				depth++;
				opened = true;
			} else if (c == ")".code) {
				depth--;
				if (opened && depth == 0) {
					// (a condition goes on with and/or another parenthesis)
					var rest = p.substr(k + 1).trim().toLowerCase();
					if (!rest.startsWith("and ") && !rest.startsWith("or ") && !rest.startsWith("(")) return k;
				}
			}
		}
		return p.length - 1;
	}

	// (a list split at its top-level commas)
	static function split(s:String):Array<String> {
		var out = [], depth = 0, start = 0;
		for (k in 0...s.length) {
			var c = s.fastCodeAt(k);
			if (c == "(".code) depth++ else if (c == ")".code) depth-- else if (c == ",".code && depth == 0) {
				out.push(s.substring(start, k));
				start = k + 1;
			}
		}
		out.push(s.substr(start));
		return out;
	}

	// Whether a media query list matches a viewport of width by height at ratio: any query of it (commas, or), each
	// its features joined by and, not before it; a type (all, screen) passes, print doesn't.
	public static function matches(media:String, width:Float, height:Float, ratio:Float):Bool {
		for (q in split(media)) {
			var s = q.trim().toLowerCase(), not = false;
			if (s == "") continue;
			if (s.startsWith("not ")) {
				not = true;
				s = s.substr(4).trim();
			}
			if (s.startsWith("only ")) s = s.substr(5).trim();
			var ok = true;
			for (part in ands(s)) {
				var t = part.trim();
				if (t == "all" || t == "screen") continue;
				if (t == "print") {
					ok = false;
					continue;
				}
				// (not a query: never matches)
				if (!t.startsWith("(")) {
					ok = not;
					break;
				}
				var inner = t.substring(1, t.lastIndexOf(")")).trim();
				// (or inside parentheses: "(a) or (b)" kept whole, one of them)
				if (inner.indexOf(") or (") >= 0) {
					var any = false;
					for (o in inner.split(") or (")) if (feature(o.replace("(", "").replace(")", ""), width, height, ratio)) any = true;
					if (!any) ok = false;
				} else if (!feature(inner, width, height, ratio)) ok = false;
			}
			if (ok != not) return true;
		}
		return false;
	}

	static function feature(f:String, width:Float, height:Float, ratio:Float):Bool {
		var colon = f.indexOf(":");
		if (colon < 0) return f.trim() == "color";
		var name = f.substr(0, colon).trim(), value = f.substr(colon + 1).trim();
		inline function px(v:String):Float
			return length(v, width, height);
		inline function dppx(v:String):Float {
			var n = Std.parseFloat(v);
			return v.endsWith("dpi") ? n / 96 : v.endsWith("dpcm") ? n * 2.54 / 96 : n;
		}
		return switch name {
			case "min-width": width >= px(value);
			case "max-width": width <= px(value);
			case "width": width == px(value);
			case "min-height": height >= px(value);
			case "max-height": height <= px(value);
			case "height": height == px(value);
			case "min-resolution" | "-webkit-min-device-pixel-ratio" | "min-device-pixel-ratio": ratio >= dppx(value);
			case "max-resolution" | "-webkit-max-device-pixel-ratio" | "max-device-pixel-ratio": ratio <= dppx(value);
			case "resolution": ratio == dppx(value);
			case "orientation": value == (height >= width ? "portrait" : "landscape");
			case "prefers-color-scheme": value == "light";
			case _: false;
		}
	}

	// A length in px (px, em and rem at 16, vw, vh, vmin, vmax; calc() of sums and differences of them); NaN: not one.
	public static function length(s:String, width:Float, height:Float):Float {
		var t = s.trim().toLowerCase();
		if (t.startsWith("calc(") && t.endsWith(")")) {
			var e = t.substring(5, t.length - 1), sum = 0.0, sign = 1.0, k = 0;
			for (tok in words(e)) {
				if (tok == "+") sign = 1 else if (tok == "-") sign = -1 else {
					var v = length(tok, width, height);
					if (Math.isNaN(v)) return Math.NaN;
					sum += sign * v;
				}
				k++;
			}
			return sum;
		}
		// (a number, then its unit)
		var k = t.startsWith("-") ? 1 : 0, digits = 0;
		while (k < t.length && (t.fastCodeAt(k) >= "0".code && t.fastCodeAt(k) <= "9".code || t.fastCodeAt(k) == ".".code)) {
			if (t.fastCodeAt(k) != ".".code) digits++;
			k++;
		}
		if (digits == 0) return Math.NaN;
		var v = Std.parseFloat(t.substr(0, k)), unit = t.substr(k);
		return switch unit {
			case "": v == 0 ? 0 : Math.NaN;
			case "px": v;
			case "em" | "rem": v * 16;
			case "vw": v * width / 100;
			case "vh": v * height / 100;
			case "vmin": v * Math.min(width, height) / 100;
			case "vmax": v * Math.max(width, height) / 100;
			case _: Math.NaN;
		}
	}

	// (a string's words, split at its white space)
	static function words(s:String):Array<String> {
		var out = [], start = -1;
		for (k in 0...s.length + 1) {
			var c = k < s.length ? s.fastCodeAt(k) : 32;
			var space = c == 32 || c == 9 || c == 10 || c == 12 || c == 13;
			if (space && start >= 0) {
				out.push(s.substring(start, k));
				start = -1;
			} else if (!space && start < 0) start = k;
		}
		return out;
	}

	// (a query's parts, split at its "and"s)
	static function ands(s:String):Array<String> {
		var out = [], part = [];
		for (w in words(s)) if (w == "and") {
			out.push(part.join(" "));
			part = [];
		} else part.push(w);
		out.push(part.join(" "));
		return out;
	}

	// (the types decoded: helder.web.image's, and SVG)
	static function decoded(type:String):Bool
		return switch type.trim().toLowerCase().split(";")[0] {
			case "image/jpeg" | "image/jpg" | "image/png" | "image/gif" | "image/webp" | "image/svg+xml" | "image/apng": true;
			case _: false;
		}
}
