package helder.engine.ui.flow;

import helder.core.css.CssColors;
import helder.engine.canvas.Paint;
import helder.engine.canvas.Painter;
import helder.engine.canvas.Path;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.ui.box.Box;
import helder.engine.ui.box.BoxPainter;
import helder.engine.ui.box.BoxTree;
import helder.engine.ui.box.Fragments;
import helder.engine.ui.box.Len.Lens;

using StringTools;

// (one track of a frameset's rows or cols attribute: pixels, percent, or relative * share)
@:structInit class FrameTrack {
	public static inline var FIXED = 0;
	public static inline var PERCENT = 1;
	public static inline var RELATIVE = 2;

	public var kind:Int;
	public var value:Float;
}

// (laid-out geometry and border style kept on a frameset box for painting its dividers)
@:structInit class FramesetGrid {
	public var colX:Array<Float>;
	public var colW:Array<Float>;
	public var rowY:Array<Float>;
	public var rowH:Array<Float>;
	public var borderWidth:Float;
	public var borderColor:Int;
	public var drawCol:Array<Bool>;
	public var drawRow:Array<Bool>;
}

// HTML Rendering "Frames and framesets": divides a <frameset>'s box into rows and cols
// (pixels, percentages, and * shares) with Chrome's default 6px bevelled dividers (overridden
// by border/frameborder/framespacing/bordercolor), placing child <frame> and nested <frameset>
// boxes in row-major order. Installed by HtmlOpen.use() and Contexts.all() so closed-world
// apps link none of it.
class FramesetFlow implements FormattingContext {
	public static inline var DEFAULT_BORDER = 6;
	static inline var XHTML = "http://www.w3.org/1999/xhtml";

	final flow:BlockFlow;

	public function new(flow:BlockFlow) {
		this.flow = flow;
		if (BoxPainter.framesetBorders == null) BoxPainter.framesetBorders = paintBorders;
	}

	public static function use() {
		Contexts.framesets = f -> new FramesetFlow(f);
		if (BoxPainter.framesetBorders == null) BoxPainter.framesetBorders = paintBorders;
	}

	public function intrinsic(box:Box, space:Space):Void {
		box.minContent = 0;
		box.maxContent = 0;
	}

	public function layout(box:Box, space:Space):Int {
		var m = box.style.model();
		var w = !Math.isNaN(space.fixedWidth) ? space.fixedWidth : Lens.resolve(m.width, space.width, space.width);
		var h = !Math.isNaN(space.fixedHeight) ? space.fixedHeight : Lens.resolve(m.height, space.height, !Math.isNaN(space.height) ? space.height : 0.0);
		if (w < 0 || Math.isNaN(w)) w = 0;
		if (h < 0 || Math.isNaN(h)) h = 0;

		box.marginLeft = box.marginRight = 0;
		box.topPositive = box.topNegative = 0;
		box.bottomPositive = box.bottomNegative = 0;
		box.through = false;

		var f = space.fragments.add(Fragments.BOX, box, w, h);
		var el:Null<Element> = Std.downcast(BoxTree.nodeOf(box), Element);
		var rowTracks = parseTracks(el?.getAttribute("rows"));
		var colTracks = parseTracks(el?.getAttribute("cols"));
		var border = borderOf(el);
		var bw:Float = border.width;

		var rowH = distribute(rowTracks, h, bw);
		var colW = distribute(colTracks, w, bw);
		var rows = rowH.length, cols = colW.length;

		var rowY = [for (_ in 0...rows) 0.0];
		var colX = [for (_ in 0...cols) 0.0];
		var y = 0.0;
		for (r in 0...rows) {
			rowY[r] = y;
			y += rowH[r] + bw;
		}
		var x = 0.0;
		for (c in 0...cols) {
			colX[c] = x;
			x += colW[c] + bw;
		}

		// (collect children laid into the R*C grid cells to determine per-divider bevel visibility)
		var grid:Array<Null<Box>> = [for (_ in 0...(rows * cols)) null];
		var idx = 0, limit = rows * cols;
		var k = box.first;
		while (k != null && idx < limit) {
			grid[idx] = k;
			var r = Std.int(idx / cols), c = idx % cols;
			var cs = space.child(colW[c], rowH[r]);
			cs.fixedWidth = colW[c];
			cs.fixedHeight = rowH[r];
			var cf = flow.child(k, cs);
			space.fragments.adopt(f, cf, colX[c], rowY[r]);
			idx++;
			k = k.next;
		}

		// (a divider draws unless every frame touching it explicitly suppresses frameborder)
		var drawCol = [for (c in 0...(cols > 1 ? cols - 1 : 0)) dividerVisible(grid, rows, cols, c, true, border.hasBorder)];
		var drawRow = [for (r in 0...(rows > 1 ? rows - 1 : 0)) dividerVisible(grid, rows, cols, r, false, border.hasBorder)];
		box.frameset = ({
			colX: colX,
			colW: colW,
			rowY: rowY,
			rowH: rowH,
			borderWidth: bw,
			borderColor: border.color,
			drawCol: drawCol,
			drawRow: drawRow
		} : FramesetGrid);
		return f;
	}

	static function dividerVisible(grid:Array<Null<Box>>, rows:Int, cols:Int, index:Int, vertical:Bool, defaultOn:Bool):Bool {
		if (!defaultOn) return false;
		if (vertical) {
			for (r in 0...rows) {
				if (wantsBorder(grid[r * cols + index], defaultOn) || wantsBorder(grid[r * cols + index + 1], defaultOn)) return true;
			}
			return false;
		}
		for (c in 0...cols) {
			if (wantsBorder(grid[index * cols + c], defaultOn) || wantsBorder(grid[(index + 1) * cols + c], defaultOn)) return true;
		}
		return false;
	}

	static function wantsBorder(b:Null<Box>, fallback:Bool):Bool {
		if (b == null) return fallback;
		var el:Null<Element> = Std.downcast(BoxTree.nodeOf(b), Element);
		if (el == null) return fallback;
		var fb = parseFrameBorder(el.getAttribute("frameborder"));
		return fb == null ? fallback : fb;
	}

	// ---- parsing rules (HTML Rendering: rules for parsing a list of dimensions)

	public static function parseTracks(attr:Null<String>):Array<FrameTrack> {
		if (attr == null) return [{kind: FrameTrack.RELATIVE, value: 1.0}];
		var trimmed = trimAscii(attr);
		if (trimmed == "") return [{kind: FrameTrack.RELATIVE, value: 1.0}];
		var parts = trimmed.split(",");
		var out:Array<FrameTrack> = [];
		for (raw in parts) {
			var s = trimAscii(raw);
			if (s == "") {
				out.push({kind: FrameTrack.RELATIVE, value: 1.0});
				continue;
			}
			var i = 0, n = s.length;
			if (i < n && s.charCodeAt(i) == "+".code) i++;
			var neg = false;
			if (i < n && s.charCodeAt(i) == "-".code) {
				neg = true;
				i++;
			}
			var start = i;
			var val = 0.0;
			var hasDigits = false;
			while (i < n) {
				var c = s.charCodeAt(i);
				if (c >= "0".code && c <= "9".code) {
					val = val * 10 + (c - "0".code);
					hasDigits = true;
					i++;
				} else break;
			}
			if (i < n && s.charCodeAt(i) == ".".code) {
				i++;
				var place = 0.1;
				while (i < n) {
					var c = s.charCodeAt(i);
					if (c >= "0".code && c <= "9".code) {
						val += (c - "0".code) * place;
						place *= 0.1;
						hasDigits = true;
						i++;
					} else break;
				}
			}
			if (neg) val = 0;
			var suffix = i < n ? s.charCodeAt(i) : 0;
			if (suffix == "*".code) {
				out.push({kind: FrameTrack.RELATIVE, value: hasDigits ? val : 1.0});
			} else if (suffix == "%".code) {
				out.push({kind: FrameTrack.PERCENT, value: hasDigits ? val : 0.0});
			} else if (hasDigits) {
				out.push({kind: FrameTrack.FIXED, value: val});
			} else {
				out.push({kind: FrameTrack.RELATIVE, value: 1.0});
			}
		}
		return out.length > 0 ? out : [{kind: FrameTrack.RELATIVE, value: 1.0}];
	}

	// ---- track size distribution (HTML §15.3.11 / Blink LayoutFrameSet::LayOutAxis)

	public static function distribute(tracks:Array<FrameTrack>, total:Float, border:Float):Array<Float> {
		var n = tracks.length;
		if (n == 0) return [];
		var avail = Math.max(0.0, Math.round(total) - (n - 1) * border);
		var sizes = [for (_ in 0...n) 0.0];
		var fixedSum = 0.0, pctSum = 0.0, relSum = 0.0;
		var relCount = 0, lastRel = -1;

		for (i in 0...n) {
			var t = tracks[i];
			switch t.kind {
				case FrameTrack.FIXED:
					var v = Math.max(0.0, Math.round(t.value));
					sizes[i] = v;
					fixedSum += v;
				case FrameTrack.PERCENT:
					var v = Math.max(0.0, Math.round(t.value * avail / 100.0));
					sizes[i] = v;
					pctSum += v;
				case _:
					relSum += Math.max(0.0, t.value);
					relCount++;
					lastRel = i;
			}
		}

		var rem = avail - fixedSum - pctSum;
		if (relCount > 0 && rem > 0) {
			var given = 0.0;
			for (i in 0...n) {
				var t = tracks[i];
				if (t.kind != FrameTrack.RELATIVE) continue;
				var share = i == lastRel ? Math.max(0.0, rem - given)
					: Math.floor(relSum > 0 ? (rem * Math.max(0.0, t.value) / relSum) : (rem / relCount));
				sizes[i] = share;
				given += share;
			}
		}

		var used = 0.0;
		for (v in sizes) used += v;

		if (used > avail && used > 0) {
			if (pctSum > 0 && fixedSum <= avail) {
				var pctBudget = Math.max(0.0, avail - fixedSum);
				for (i in 0...n) if (tracks[i].kind == FrameTrack.PERCENT)
					sizes[i] = Math.floor(sizes[i] * pctBudget / pctSum);
			} else {
				for (i in 0...n) sizes[i] = Math.floor(sizes[i] * avail / used);
			}
		} else if (used < avail) {
			if (used > 0) {
				for (i in 0...n) sizes[i] = Math.floor(sizes[i] * avail / used);
			} else {
				var each = Math.floor(avail / n);
				for (i in 0...n) sizes[i] = each;
			}
		}

		// (absorb any rounding remainder so tracks sum to avail without 1px gaps)
		var finalSum = 0.0;
		for (v in sizes) finalSum += v;
		var diff = avail - finalSum;
		if (diff != 0) {
			var target = lastRel >= 0 ? lastRel : n - 1;
			sizes[target] = Math.max(0.0, sizes[target] + diff);
		}
		return sizes;
	}

	// ---- border attributes (inherited across nested <frameset> elements)

	static function borderOf(el:Null<Element>):{hasBorder:Bool, width:Int, color:Int} {
		// (walk from outermost ancestor frameset down so child attributes override parent ones)
		var chain:Array<Element> = [];
		var cur = el;
		while (cur != null) {
			if (cur.namespaceURI == XHTML && cur.localName == "frameset") chain.push(cur);
			cur = cur.parentElement;
		}
		var hasBorder = true;
		var borderWidth = DEFAULT_BORDER;
		var borderColor = 0;
		var i = chain.length;
		while (--i >= 0) {
			var e = chain[i];
			var fb = parseFrameBorder(e.getAttribute("frameborder"));
			if (fb != null) hasBorder = fb;
			var bwAttr = e.getAttribute("border") ?? e.getAttribute("framespacing");
			if (bwAttr != null) {
				var bw = parseNonNegInt(bwAttr);
				if (bw != null) {
					borderWidth = bw;
					if (bw == 0) hasBorder = false else if (fb == null) hasBorder = true;
				}
			}
			var bc = parseColor(e.getAttribute("bordercolor"));
			if (bc != 0) borderColor = bc;
		}
		return {hasBorder: hasBorder, width: hasBorder ? borderWidth : 0, color: borderColor};
	}

	static function parseFrameBorder(v:Null<String>):Null<Bool> {
		if (v == null) return null;
		return switch trimAscii(v).toLowerCase() {
			case "0" | "no": false;
			case "1" | "yes": true;
			case _: null;
		}
	}

	static function parseNonNegInt(v:String):Null<Int> {
		var s = trimAscii(v);
		if (s == "") return null;
		var i = 0, n = s.length, val = 0;
		while (i < n) {
			var c = s.charCodeAt(i);
			if (c >= "0".code && c <= "9".code) {
				val = val * 10 + (c - "0".code);
				i++;
			} else break;
		}
		return i == 0 ? null : val;
	}

	static function parseColor(v:Null<String>):Int {
		if (v == null) return 0;
		var s = trimAscii(v);
		if (s == "" || s.toLowerCase() == "transparent") return 0;
		var kw = CssColors.keyword(s);
		if (kw != null && kw.c != null && kw.c.length >= 3) {
			var r = Std.int(Math.max(0, Math.min(255, Math.round(kw.c[0] * 255))));
			var g = Std.int(Math.max(0, Math.min(255, Math.round(kw.c[1] * 255))));
			var b = Std.int(Math.max(0, Math.min(255, Math.round(kw.c[2] * 255))));
			var a = Std.int(Math.max(0, Math.min(255, Math.round(kw.alpha * 255))));
			return (a << 24) | (r << 16) | (g << 8) | b;
		}
		var hex = s.startsWith("#") ? s.substr(1) : s;
		if (hex.length == 3) {
			var r = hexDigit(hex.charCodeAt(0)), g = hexDigit(hex.charCodeAt(1)), b = hexDigit(hex.charCodeAt(2));
			if (r >= 0 && g >= 0 && b >= 0) return 0xFF000000 | ((r * 17) << 16) | ((g * 17) << 8) | (b * 17);
		} else if (hex.length == 6) {
			var c = Std.parseInt("0x" + hex);
			if (c != null) return 0xFF000000 | c;
		}
		return 0;
	}

	static inline function hexDigit(c:Int):Int {
		return if (c >= "0".code && c <= "9".code) c - "0".code
			else if (c >= "a".code && c <= "f".code) c - "a".code + 10
			else if (c >= "A".code && c <= "F".code) c - "A".code + 10
			else -1;
	}

	static function trimAscii(s:String):String {
		var a = 0, b = s.length;
		while (a < b && isWs(s.charCodeAt(a))) a++;
		while (b > a && isWs(s.charCodeAt(b - 1))) b--;
		return a == 0 && b == s.length ? s : s.substring(a, b);
	}

	static inline function isWs(c:Int):Bool
		return c == 32 || c == 9 || c == 10 || c == 13 || c == 12;

	// ---- divider painting (matching Chrome's #AAAAAA / #D0D0D0 / #000000 bevels)

	static function paintBorders(p:Painter, b:Box, x:Float, y:Float, w:Float, h:Float) {
		var g:Null<FramesetGrid> = cast b.frameset;
		if (g == null || g.borderWidth <= 0) return;
		var bw = g.borderWidth;
		var fill = g.borderColor != 0 ? g.borderColor : 0xFFD0D0D0;
		var startEdge = 0xFFAAAAAA;
		var endEdge = 0xFF000000;
		var bevel = bw >= 2 && g.borderColor == 0;

		inline function rect(rx:Float, ry:Float, rw:Float, rh:Float, col:Int) {
			if (rw <= 0 || rh <= 0) return;
			var path = new Path();
			path.rect(rx, ry, rw, rh);
			p.fill(path, Paint.solid(col));
		}

		for (c in 0...g.drawCol.length) {
			if (!g.drawCol[c]) continue;
			var gx = x + g.colX[c] + g.colW[c];
			rect(gx, y, bw, h, fill);
			if (bevel) {
				rect(gx, y, 1, h, startEdge);
				rect(gx + bw - 1, y, 1, h, endEdge);
			}
		}
		for (r in 0...g.drawRow.length) {
			if (!g.drawRow[r]) continue;
			var gy = y + g.rowY[r] + g.rowH[r];
			rect(x, gy, w, bw, fill);
			if (bevel) {
				rect(x, gy, w, 1, startEdge);
				rect(x, gy + bw - 1, w, 1, endEdge);
			}
		}
	}
}
