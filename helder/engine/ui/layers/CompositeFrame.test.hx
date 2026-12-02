package helder.engine.ui.layers;

import helder.tools.test.Test;
import helder.engine.ui.box.Mover;

// The compositor's frames: what a fixed or sticky box (a mover) is moved by
// at the compositor's offsets, against the program's frame it was drawn in
function tests() {
	describe("CompositeFrame's movers", () -> {
		// (a frame drawn with the viewport at 0, 300; quads in it moved by the scroll since, and by a mover's move)
		function frame():{f:CompositeFrame, top:Int} {
			var f = new CompositeFrame(), l = new helder.engine.ui.draw.Layer(null, true);
			@:privateAccess {
				l.frame[1] = 300;
				l.frame[3] = 2000;
				return {f: f, top: f.frameOf(l, -1)};
			}
		}
		test("a fixed box's quads where the window is, at any of the compositor's offsets", () -> {
			var t = frame(), f = t.f, out = [];
			@:privateAccess {
				var m = f.addMover(t.top, Mover.anchored().offset);
				for (y in [300.0, 450, 0, 1999]) {
					var now = [0.0, y];
					f.moverAt(m, now);
					out.push(f.shift(t.top, now, false) + f.moved[1]);
				}
			}
			equals(out, [0.0, 0.0, 0.0, 0.0]);
		});
		test("a sticky box's: its scroller's shift and its stuck move since, as Sticky has it at that offset", () -> {
			var t = frame(), f = t.f, out = [];
			// (laid at 500, 24 high, stuck 0 below the viewport's top, in a containing block from 400 to 900)
			var data = [0.0, 100, 0, 300, 0, 300, Math.NaN, Math.NaN, 500, 24, 0, 100, 400, 900, 0, Math.NaN];
			@:privateAccess {
				var m = f.addMover(t.top, Mover.sticky(data, null).offset);
				for (y in [300.0, 600, 800, 1000]) {
					var now = [0.0, y];
					f.moverAt(m, now);
					// (where it shows in the window: drawn at 500 - 300, moved since)
					out.push(200 + f.shift(t.top, now, false) + f.moved[1]);
				}
			}
			// (at 300 in flow at 200; at 600 and 800 stuck at the top; at 1000 its block's end, 876, is 124 above)
			equals(out, [200.0, 0.0, 0.0, -124.0]);
		});
	});
	describe("CompositeFrame's tiles", () -> {
		// (a 1024 x 768 window at scale 1 scrolled to 300 of a 3000 px document, recorded far past it, its tiles
		// rows 0 to 2 (content 0 to 1536) and columns 0 and 1)
		function frame():{f:CompositeFrame, top:Int} {
			var f = new CompositeFrame(), l = new helder.engine.ui.draw.Layer(null, true);
			@:privateAccess {
				l.frame[1] = 300;
				l.frame[3] = 2232;
				for (k in 14...18) l.frame[k] = k % 2 == 0 ? -1e300 : 1e300;
				f.width = 1024;
				f.height = 768;
				var top = f.frameOf(l, -1);
				f.groups.push(0);
				f.tileAt.push(0);
				for (v in [top, -1, 0, 0, 1024, 768, 0, 0, 0, 0, 0, 0, 0, -300, 1, 0]) f.groupData.push(v);
				for (j in 0...3) for (i in 0...2) {
					f.tiles.push(i);
					f.tiles.push(j);
				}
				return {f: f, top: top};
			}
		}
		test("a scroll past the tiles shows a strip of nothing", () -> {
			var t = frame();
			equals([for (y in [0.0, 300, 768, 900]) t.f.uncovered([0, y])], [false, false, false, true]);
		});
		test("the compositor reaches as far as the tiles cover, not as far as the recording", () -> {
			var t = frame();
			t.f.fit();
			@:privateAccess equals(t.f.reach, [0.0, 0.0, -300.0, 468.0]);
		});
		test("a stretch past the document's end shows its end, not a strip of nothing", () -> {
			var f = new CompositeFrame(), l = new helder.engine.ui.draw.Layer(null, true);
			@:privateAccess {
				// (a 1536 px document scrolled to its end, 768, its tiles all of it)
				l.frame[1] = 768;
				l.frame[3] = 768;
				for (k in 14...18) l.frame[k] = k % 2 == 0 ? -1e300 : 1e300;
				f.width = 1024;
				f.height = 768;
				var top = f.frameOf(l, -1);
				f.groups.push(0);
				f.tileAt.push(0);
				for (v in [top, -1, 0, 0, 1024, 768, 0, 0, 0, 0, 0, 0, 0, -768, 1, 0]) f.groupData.push(v);
				for (j in 0...3) for (i in 0...2) {
					f.tiles.push(i);
					f.tiles.push(j);
				}
			}
			equals([f.uncovered([0, 768]), f.uncovered([0, 800])], [false, false]);
		});
		test("no offset within the reach is shown blank", () -> {
			var t = frame(), blank = 0;
			t.f.fit();
			@:privateAccess for (k in 0...200) {
				var y = 300 + Math.max(t.f.reach[2], Math.min(t.f.reach[3], (k - 100) * 13.7));
				if (t.f.uncovered([0, y])) blank++;
			}
			equals(blank, 0);
		});
	});
}
