package helder.ui.layers;

import helder.test.Test;
import helder.ui.box.Mover;

// The compositor's frames: what a fixed or sticky box (a mover) is moved by
// at the compositor's offsets, against the program's frame it was drawn in
function tests() {
	describe("CompositeFrame's movers", () -> {
		// (a frame drawn with the viewport at 0, 300; quads in it moved by the scroll since, and by a mover's move)
		function frame():{f:CompositeFrame, top:Int} {
			var f = new CompositeFrame(), l = new helder.ui.draw.Layer(null, true);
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
}
