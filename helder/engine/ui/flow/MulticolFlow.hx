package helder.engine.ui.flow;

import haxe.ds.ObjectMap;
import helder.engine.ui.box.Box;
import helder.engine.ui.box.BoxStyle;
import helder.engine.ui.box.Fragments;
import helder.engine.ui.box.Len.Lens;

// CSS Multi-column Layout Level 1/2:
// - Computes used column count N and column width W per §3.4
// - Partitions direct children around `column-span: all` spanners
// - Fragments flow segments across balanced columns using `Breaks` (CSS Fragmentation 3)
// - Records column-rule divider geometry for BoxPainter
class MulticolFlow {
	// Per-box column-rule segments in the box's border-box coordinates: [x, y0, y1, ...]
	static final ruleMap = new ObjectMap<Box, Array<Float>>();

	public static function rulesOf(b:Box):Null<Array<Float>>
		return ruleMap.get(b);

	public static function clearRules(b:Box)
		ruleMap.remove(b);

	// Compute used column count N, column width W, and column gap per CSS Multicol §3.4.
	public static function metrics(st:BoxStyle, availW:Float):{count:Int, width:Float, gap:Float} {
		var r = st.rare;
		var colGap = Lens.isAuto(st.columnGap) ? st.text.size : Math.max(0, Lens.resolve(st.columnGap, availW, st.text.size));
		var cc = r.columnCount;
		var cw = r.columnWidth;
		var n = 1;
		if (Math.isNaN(cw) && cc > 0) {
			n = cc;
		} else if (!Math.isNaN(cw) && cc == 0) {
			n = cw > 0 ? Std.int(Math.max(1, Math.floor((availW + colGap) / (cw + colGap)))) : 1;
		} else if (!Math.isNaN(cw) && cc > 0) {
			var fit = cw > 0 ? Std.int(Math.max(1, Math.floor((availW + colGap) / (cw + colGap)))) : 1;
			n = fit < cc ? fit : cc;
		}
		var w = Math.max(0, (availW - (n - 1) * colGap) / n);
		return {count: n, width: w, gap: colGap};
	}

	// Lay out the children of a multi-column block container `box` into `frag`.
	// Returns the resulting content height.
	public static function layout(flow:BlockFlow, box:Box, frag:Int, space:Space, w:Float, heightSpec:Float, ox:Float, oy:Float, positioned:Positioned,
			fixed:Positioned):Float {
		var st = box.style;
		var m = metrics(st, w);
		var n = m.count, colW = m.width, colGap = m.gap;
		var rtl = st.rtl;
		var frags = space.fragments;
		var r = st.rare;
		var wantRules = r.columnRuleStyle != "none" && r.columnRuleStyle != "hidden" && r.columnRuleStyle != "" && r.columnRuleWidth > 0;
		var rules:Null<Array<Float>> = wantRules ? [] : null;

		var hasLines = box.first != null && !BlockFlow.hasInFlowBlock(box) && !BlockFlow.onlyOutOfFlow(box);
		var curY = 0.0;

		if (hasLines) {
			var rowH = layoutSegment(flow, box, null, null, true, frag, space, n, colW, colGap, heightSpec, ox, oy + curY, rtl, positioned, fixed, rules);
			curY += rowH;
		} else {
			// Partition direct children into flow runs separated by `column-span: all` spanners.
			var c = box.first;
			while (c != null) {
				if (!c.absolute && !c.floating && c.blockLevel && c.style.columnSpanAll) {
					// Spanner: laid out at full container width `w`
					var cs = space.child(w, heightSpec);
					cs.positioned = positioned;
					cs.fixed = fixed;
					cs.exclusions = null;
					var sm = c.style.model();
					var mt = BlockFlow.res(sm.margin[0], w), mb = BlockFlow.res(sm.margin[2], w);
					var cf = flow.child(c, cs);
					var ch = frags.height(cf);
					frags.adopt(frag, cf, ox + c.marginLeft, oy + curY + mt);
					curY += mt + ch + mb;
					c = c.next;
				} else {
					var start = c;
					while (c != null && !(!c.absolute && !c.floating && c.blockLevel && c.style.columnSpanAll)) c = c.next;
					var stop = c;
					var remH = Math.isNaN(heightSpec) ? Math.NaN : Math.max(0, heightSpec - curY);
					var rowH = layoutSegment(flow, box, start, stop, false, frag, space, n, colW, colGap, remH, ox, oy + curY, rtl, positioned, fixed, rules);
					curY += rowH;
				}
			}
		}

		if (rules != null && rules.length > 0) ruleMap.set(box, rules) else ruleMap.remove(box);
		return curY;
	}

	static function layoutSegment(flow:BlockFlow, box:Box, start:Null<Box>, stop:Null<Box>, isLines:Bool, frag:Int, space:Space, n:Int, colW:Float,
			colGap:Float, heightSpec:Float, ox:Float, oy:Float, rtl:Bool, positioned:Positioned, fixed:Positioned, rules:Null<Array<Float>>):Float {
		var frags = space.fragments;

		// Helper to lay out one column fragment using a Breaks fragmentainer on a given Fragments target.
		function layCol(target:Fragments, colH:Float, token:Null<BreakToken>, recordPos:Bool):{frag:Int, height:Float, next:Null<BreakToken>} {
			var breaks = new Breaks(colH, token);
			var pos = recordPos ? positioned : Positioned.take();
			var fix = recordPos ? fixed : Positioned.take();
			var cs = makeColSpace(space, target, colW, colH, breaks, pos, fix);
			var res = flow.layoutMulticolSlice(box, start, stop, isLines, cs, colW);
			if (breaks.decide()) {
				// Target pass with decided break point
				var pos2 = recordPos ? positioned : Positioned.take();
				var fix2 = recordPos ? fixed : Positioned.take();
				var cs2 = makeColSpace(space, target, colW, colH, breaks, pos2, fix2);
				res = flow.layoutMulticolSlice(box, start, stop, isLines, cs2, colW);
				if (!recordPos) {
					pos2.give();
					fix2.give();
				}
			}
			if (!recordPos) {
				pos.give();
				fix.give();
			}
			return {frag: res.frag, height: res.height, next: breaks.token()};
		}

		// Determine column height: explicit heightSpec if constrained, else balanced across N columns.
		var colH:Float;
		if (!Math.isNaN(heightSpec)) {
			colH = Math.max(1, heightSpec);
		} else if (n <= 1) {
			colH = 1e9;
		} else {
			// Measure total unfragmented height at width colW, in the same Fragments: the boxes in it cache theirs by their
			// number there (in one of its own, read from this one after: memory of neither, Wikipedia's front page blank).
			var full = layCol(frags, 1e9, null, false);
			var totalH = full.height;
			if (totalH <= 0) return 0;

			// Binary search for minimum column height that fits in <= n columns.
			var lo = Math.max(1.0, Math.ceil(totalH / n));
			var hi = Math.max(lo, Math.ceil(totalH));

			function fitsInN(h:Float):Bool {
				var tok:Null<BreakToken> = null;
				for (i in 0...n) {
					var r = layCol(frags, h, tok, false);
					tok = r.next;
					if (tok == null) return true;
				}
				return false;
			}

			if (fitsInN(lo)) {
				colH = lo;
			} else {
				for (_ in 0...8) {
					if (hi - lo <= 1.0) break;
					var mid = Math.floor((lo + hi) * 0.5);
					if (fitsInN(mid)) hi = mid else lo = mid + 1;
				}
				colH = hi;
			}
		}

		// Final pass: lay out columns into the real `space.fragments` and adopt them at their column x positions.
		var tok:Null<BreakToken> = null;
		var colIndex = 0;
		var maxH = 0.0;
		var maxCols = !Math.isNaN(heightSpec) ? n + 64 : n;
		var colHeights:Array<Float> = [];

		while (colIndex < maxCols) {
			// For the last balanced column (when auto height), allow remaining content to finish cleanly.
			var hLimit = Math.isNaN(heightSpec) && colIndex == n - 1 ? 1e9 : colH;
			var r = layCol(frags, hLimit, tok, true);
			var colX = rtl ? ox + (n - 1 - colIndex) * (colW + colGap) : ox + colIndex * (colW + colGap);
			frags.adopt(frag, r.frag, colX, oy);
			if (r.height > maxH) maxH = r.height;
			colHeights.push(r.height);
			colIndex++;
			tok = r.next;
			if (tok == null) break;
		}

		// Record column rules between adjacent populated columns.
		if (rules != null && colHeights.length > 1 && maxH > 0) {
			var ruleH = !Math.isNaN(heightSpec) ? heightSpec : maxH;
			for (i in 0...colHeights.length - 1) {
				var rx = rtl ? ox + (n - 1 - i) * (colW + colGap) - colGap * 0.5 : ox + (i + 1) * colW + i * colGap + colGap * 0.5;
				rules.push(rx);
				rules.push(oy);
				rules.push(oy + ruleH);
			}
		}

		return !Math.isNaN(heightSpec) ? heightSpec : maxH;
	}

	static function makeColSpace(parent:Space, frags:Fragments, colW:Float, colH:Float, breaks:Breaks, pos:Positioned, fix:Positioned):Space {
		var s = new Space(frags, parent.fonts, colW, colH);
		s.fragmentation = breaks;
		s.pageTop = 0;
		s.reserve = 0;
		s.positioned = pos;
		s.fixed = fix;
		s.exact = true;
		return s;
	}
}
