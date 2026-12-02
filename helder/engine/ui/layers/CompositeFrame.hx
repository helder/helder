package helder.engine.ui.layers;

import haxe.io.Bytes;
import helder.gfx.*;
import helder.core.*;
import helder.engine.ui.draw.Layer;

// What the compositor draws a frame from (Compositor): the program's last
// frame walked whole once more (Page.paint's second walk, the Renderer's
// composite), each quad tagged with the scroller whose content it is (moved
// by that one's scroll and those around it), the one its clip is in, and a
// scrollbar's thumb (moved along its track); a tiled scroller's tiles kept
// as tiles, all of those drawn over what its layer was recorded over, cut
// to its clip where they fall at the compositor's offsets. Filled on the
// program's thread, then read by the compositor's only (two, in turn).
@:allow(helder.engine.ui, helder.platform)
class CompositeFrame {
	public static inline var STRIDE = 224;
	static inline var GROUP = 16;
	// the quads, an instance each, their runs' textures (the Renderer's QuadBatch, not uploaded)
	final batch = new QuadBatch(STRIDE, 256, true);
	final textures:Array<Null<Texture>> = [];
	// per quad: the frame its content is in, its clip's, the thumb it is ((frame << 1) | y; -1: none)
	final content:Array<Int> = [];
	final clip:Array<Int> = [];
	final thumb:Array<Int> = [];
	// per quad: the mover it is in, its clip's (-1: none); the movers: each its
	// scroller's frame, its move as drawn (x, y), its move as a function of
	// that scroller's offsets (a fixed or sticky box's, helder.engine.ui.box.Mover's:
	// main's movers, sampled at the compositor's offsets)
	final mover:Array<Int> = [];
	final clipMover:Array<Int> = [];
	final moverFrame:Array<Int> = [];
	final moverDrawn:Array<Float> = [];
	final moverOffset:Array<(Float, Float, Array<Float>) -> Void> = [];
	final moved = [0.0, 0.0];
	// (a thumb's quads' edges before the grid: its quad, x0, y0, x1, y1, in device pixels)
	final thumbEdges:Array<Float> = [];
	// the scrollers' frames: their layers, the frame around each (-1: none),
	// their offsets as drawn, their thumbs (per axis: track's start and
	// length, thumb's length, range, start), their ranges (per axis: least
	// offset, how far it scrolls), and how far each scrolls from its offsets
	// and still shows what its content was recorded over (per axis back and on);
	// whether its offsets are the program's own since its last frame (a scroll of its own, a layout clamping it)
	final layers:Array<Layer> = [];
	final owns:Array<Bool> = [];
	final parents:Array<Int> = [];
	final offsets:Array<Float> = [];
	final bars:Array<Float> = [];
	final ranges:Array<Float> = [];
	final reach:Array<Float> = [];
	// (and their clips, x0, y0, x1, y1, in the coordinates of the content each is in)
	final clips:Array<Float> = [];
	// the tiles: per group, where its quads go (the quad before which),
	// its frame and its clip's, its clip (x0, y0, x1, y1, its corners'
	// radii), its tiles' raster origin and translation as drawn (rx, ry,
	// tx, ty), its opacity (GROUP floats); its tiles (i, j, texture), from tileAt
	final groups:Array<Int> = [];
	final groupData:Array<Float> = [];
	final tileAt:Array<Int> = [];
	final tiles:Array<Int> = [];
	final tileTextures:Array<Texture> = [];
	// the frame's size (device pixels), scale, background; whether it snaps
	public var width(default, null) = 0;
	public var height(default, null) = 0;
	public var scale(default, null) = 1.0;
	public var background(default, null) = 0;
	var snap = true;
	// the renderer's: pipeline, its slots, the corners and indices, the atlas, a blank texture, the sampler
	var pipeline:Null<Pipeline> = null;
	var atlasSlot = 0;
	var imageSlot = 0;
	var corners:Null<Buffer> = null;
	var indices:Null<Buffer> = null;
	var atlas:Null<Texture> = null;
	var blank:Null<Texture> = null;
	var sampler:Null<Sampler> = null;
	// (whether it was filled: a frame drew it)
	public var ready(default, null) = false;
	// the backdrops drawn: what they read moves with what is under them, so the program draws such a frame
	public var backdrops = 0;
	// (when the program painted it, Page.now's)
	public var paintedAt = 0.0;
	// (the compositor's: the ring of instance buffers it is drawn from, their size)
	var buffers:Array<Buffer> = [];
	var capacity = 0;

	public function new() {}

	function clear() {
		batch.clear();
		textures.resize(0);
		textures.push(null);
		content.resize(0);
		clip.resize(0);
		thumb.resize(0);
		mover.resize(0);
		clipMover.resize(0);
		moverFrame.resize(0);
		moverDrawn.resize(0);
		moverOffset.resize(0);
		thumbEdges.resize(0);
		layers.resize(0);
		owns.resize(0);
		parents.resize(0);
		offsets.resize(0);
		ranges.resize(0);
		reach.resize(0);
		clips.resize(0);
		bars.resize(0);
		groups.resize(0);
		groupData.resize(0);
		tileAt.resize(0);
		tiles.resize(0);
		tileTextures.resize(0);
		backdrops = 0;
		ready = false;
	}

	// (a mover in frame f's content, moved by offset: its index)
	function addMover(f:Int, offset:(Float, Float, Array<Float>) -> Void):Int {
		offset(offsets[2 * f], offsets[2 * f + 1], moved);
		moverFrame.push(f);
		moverDrawn.push(moved[0]);
		moverDrawn.push(moved[1]);
		moverOffset.push(offset);
		return moverFrame.length - 1;
	}

	// (mover m's move at the compositor's offsets from its move as drawn, into moved)
	function moverAt(m:Int, now:Array<Float>) {
		var f = moverFrame[m];
		moverOffset[m](now[2 * f], now[2 * f + 1], moved);
		moved[0] -= moverDrawn[2 * m];
		moved[1] -= moverDrawn[2 * m + 1];
	}

	// (scroller l's frame, made the first time: its offsets, ranges and thumbs
	// as its host drew it (Layer.frame))
	function frameOf(l:Layer, parent:Int):Int {
		var i = layers.indexOf(l);
		if (i >= 0) return i;
		var q = l.frame;
		layers.push(l);
		owns.push(q[18] != 0);
		parents.push(parent);
		offsets.push(q[0]);
		offsets.push(q[1]);
		ranges.push(0);
		ranges.push(q[2]);
		ranges.push(0);
		ranges.push(q[3]);
		for (k in 14...18)
			reach.push(q[k]);
		for (k in 10...14)
			clips.push(q[k]);
		for (x in [true, false]) {
			var o = x ? 4 : 7;
			bars.push(q[o]);
			bars.push(q[o + 1]);
			bars.push(q[o + 2]);
			bars.push(q[x ? 2 : 3]);
			bars.push(0);
		}
		return layers.length - 1;
	}

	// (the offset of scroller frame f at the compositor's, in points: its
	// own and those around it, less as drawn; content moves the other way)
	inline function shift(f:Int, now:Array<Float>, x:Bool):Float {
		var d = 0.0;
		while (f >= 0) {
			d += offsets[2 * f + (x ? 0 : 1)] - now[2 * f + (x ? 0 : 1)];
			f = parents[f];
		}
		return d;
	}

	// (shift at offsets within their ranges: a stretch past an edge shows what is at it, stretched, not what is
	// past it)
	function within(f:Int, now:Array<Float>, x:Bool):Float {
		var d = 0.0;
		while (f >= 0) {
			var k = 2 * f + (x ? 0 : 1), r = 4 * f + (x ? 0 : 2);
			d += offsets[k] - Math.max(ranges[r], Math.min(ranges[r + 1], now[k]));
			f = parents[f];
		}
		return d;
	}

	// (where frame f's thumb along x starts at its offset v, as Scrolling.thumb does, unstretched)
	inline function thumbAt(f:Int, x:Bool, v:Float):Float {
		var o = f * 10 + (x ? 0 : 5), max = bars[o + 3];
		var k = max > 0 ? (v - bars[o + 4]) / max : 0;
		return bars[o] + (bars[o + 1] - bars[o + 2]) * Math.max(0, Math.min(1, k));
	}

	// how many quads compose may write at most
	public function quads():Int
		return batch.count + Std.int(tiles.length / 2);

	// the quads at the compositor's offsets (now: per frame, x then y) into
	// out from 0, their runs into runTextures and runs (first quad, count):
	// the quads' count
	public function compose(now:Array<Float>, out:Bytes, runTextures:Array<Null<Texture>>, runs:Array<Int>):Int {
		runTextures.resize(0);
		runs.resize(0);
		outTextures = runTextures;
		outRuns = runs;
		runTexture = null;
		runFirst = k = 0;
		var sh = now, te = 0;
		var s = scale, n = batch.count, src = batch.bytes, g = 0;
		// (each quad's run texture, by the template's runs)
		var r = 0, rEnd = batch.draws() > 0 ? batch.runs[1] + batch.runs[2] : 0;
		for (i in 0...n + 1) {
			// (the tiles before quad i)
			while (g < groups.length && groups[g] == i) {
				tileGroup(g, sh, out);
				g++;
			}
			if (i == n) break;
			while (r < batch.draws() - 1 && i >= batch.runs[r * 3 + 1] + batch.runs[r * 3 + 2])
				r++;
			var f = content[i], c = clip[i], b = thumb[i], o = k * STRIDE;
			run(textures[batch.runs[r * 3]]);
			if (o + STRIDE > out.length) break;
			out.blit(o, src, i * STRIDE, STRIDE);
			// (on the pixel grid as drawn, and moved only by scrolls: kept on it)
			var grid = snap && src.getFloat(i * STRIDE + 192) != -1e9;
			var dx = f >= 0 ? shift(f, sh, true) * s : 0.0, dy = f >= 0 ? shift(f, sh, false) * s : 0.0;
			if (mover[i] >= 0) {
				moverAt(mover[i], now);
				dx += moved[0] * s;
				dy += moved[1] * s;
			}
			if (b >= 0) {
				var tf = b >> 1, tx = b & 1 == 0;
				var d = (thumbAt(tf, tx, now[2 * tf + (tx ? 0 : 1)]) - thumbAt(tf, tx, offsets[2 * tf + (tx ? 0 : 1)])) * s;
				if (tx) dx += d else dy += d;
			}
			if (grid) {
				// (a thumb's edges each on the grid where they fall, as the program's: its length may change by a pixel)
				while (te < thumbEdges.length && thumbEdges[te] < i)
					te += 5;
				if (b >= 0 && te < thumbEdges.length && thumbEdges[te] == i) {
					var tx = b & 1 == 0, d = tx ? dx : dy, e = thumbEdges;
					along(out, o, tx, Math.fround(e[te + (tx ? 1 : 2)] + d), Math.fround(e[te + (tx ? 3 : 4)] + d));
					if (tx) dx = 0 else dy = 0;
				}
				dx = Math.fround(dx);
				dy = Math.fround(dy);
			}
			if (dx != 0 || dy != 0) move(out, o, dx, dy);
			var cm = clipMover[i];
			if (c >= 0 || cm >= 0) {
				var mx = 0.0, my = 0.0;
				if (cm >= 0) {
					moverAt(cm, now);
					mx = moved[0];
					my = moved[1];
				}
				var cx = ((c >= 0 ? shift(c, sh, true) : 0) + mx) * s, cy = ((c >= 0 ? shift(c, sh, false) : 0) + my) * s;
				if (snap) {
					cx = Math.fround(cx);
					cy = Math.fround(cy);
				}
				if (cx != 0 || cy != 0) moveClip(out, o, cx, cy);
			}
			k++;
		}
		if (k > runFirst) {
			runTextures.push(runTexture);
			runs.push(runFirst);
			runs.push(k - runFirst);
		}
		return k;
	}

	// whether a tiled scroller shows a cell at the offsets now that none of
	// its tiles covers: what it would show blank (a scroll past its tiles)
	public function uncovered(now:Array<Float>):Bool {
		for (g in 0...groups.length) if (bare(g, now, 1)) return true;
		return false;
	}

	// each tiled scroller's reach cut to what its tiles cover: the
	// compositor keeps its offsets within reach (Compositor.offsetsNow), so
	// it waits at their edge for the program's next frame, never showing a
	// strip of nothing; along each axis, then across (a diagonal scroll's
	// corner), the other axis held where that fails
	public function fit() {
		var at = offsets.copy(), step = helder.engine.ui.draw.Renderer.TILE / scale / 4;
		for (g in 0...groups.length) {
			var f = Std.int(groupData[g * GROUP]);
			if (f < 0 || bare(g, at, 0)) continue;
			for (a in 0...2)
				for (on in [false, true]) {
					var k = 4 * f + 2 * a + (on ? 1 : 0), o = offsets[2 * f + a], dir = on ? 1 : -1;
					var limit = Math.min(Math.abs(reach[k]), on ? ranges[4 * f + 2 * a + 1] - o : o), good = 0.0, bad = -1.0;
					function covered(d:Float):Bool {
						at[2 * f + a] = o + dir * d;
						var c = !bare(g, at, 0);
						at[2 * f + a] = o;
						return c;
					}
					while (good < limit) {
						var d = Math.min(limit, good + step);
						if (!covered(d)) {
							bad = d;
							break;
						}
						good = d;
					}
					if (bad >= 0) {
						for (_ in 0...8) {
							var m = (good + bad) / 2;
							if (covered(m)) good = m else bad = m;
						}
						good = Math.ffloor(good * scale) / scale;
					}
					reach[k] = dir * Math.max(0, Math.min(Math.abs(reach[k]), good));
				}
			for (cx in 0...2)
				for (cy in 0...2) {
					at[2 * f] = offsets[2 * f] + reach[4 * f + cx];
					at[2 * f + 1] = offsets[2 * f + 1] + reach[4 * f + 2 + cy];
					if (bare(g, at, 0)) reach[4 * f + cx] = 0;
				}
			at[2 * f] = offsets[2 * f];
			at[2 * f + 1] = offsets[2 * f + 1];
		}
	}

	// (whether tile group g leaves a cell of what it shows at the offsets now uncovered; slack: device pixels at its
	// edges let go, the grid's rounding)
	function bare(g:Int, now:Array<Float>, slack:Float):Bool {
		var d = groupData, s = scale, T = helder.engine.ui.draw.Renderer.TILE;
		var o = g * GROUP, f = Std.int(d[o]), c = Std.int(d[o + 1]);
		var cdx = c >= 0 ? within(c, now, true) * s : 0.0, cdy = c >= 0 ? within(c, now, false) * s : 0.0;
		var cx0 = Math.max(d[o + 2] + cdx, 0), cy0 = Math.max(d[o + 3] + cdy, 0);
		var cx1 = Math.min(d[o + 4] + cdx, width), cy1 = Math.min(d[o + 5] + cdy, height);
		if (cx1 <= cx0 || cy1 <= cy0) return false;
		var fx = (d[o + 12] + within(f, now, true) - d[o + 10]) * s, fy = (d[o + 13] + within(f, now, false) - d[o + 11]) * s;
		var first = tileAt[g], last = g + 1 < tileAt.length ? tileAt[g + 1] : Std.int(tiles.length / 2);
		for (j in Math.floor((cy0 + slack - fy) / T)...Math.ceil((cy1 - slack - fy) / T))
			for (i in Math.floor((cx0 + slack - fx) / T)...Math.ceil((cx1 - slack - fx) / T)) {
				var t = first;
				while (t < last && (tiles[2 * t] != i || tiles[2 * t + 1] != j))
					t++;
				if (t == last) return true;
			}
		return false;
	}

	// (an unturned quad's edges along x (else y) at e0, e1: its corners, half size and centre there)
	function along(b:Bytes, o:Int, x:Bool, e0:Float, e1:Float) {
		var m = 1.0, w = width, h = height, k = x ? 0 : 4;
		var a = e0 - m, z = e1 + m;
		for (c in 0...3) {
			var p = o + c * 16, v = c == (x ? 1 : 2) ? z : a;
			if (x) {
				b.setFloat(p, v / w * 2 - 1);
				b.setFloat(p + 8, v);
			} else {
				b.setFloat(p + 4, 1 - v / h * 2);
				b.setFloat(p + 12, v);
			}
		}
		var half = (e1 - e0) / 2, centre = (e0 + e1) / 2, i = Math.ffloor(centre);
		b.setFloat(o + 64 + k, half);
		b.setFloat(o + 72 + k, half + m);
		b.setFloat(o + 192 + k, i);
		b.setFloat(o + 200 + k, centre - i);
	}

	// (compose's: the quads written, the run open, where the runs go)
	var k = 0;
	var runTexture:Null<Texture> = null;
	var runFirst = 0;
	var outTextures:Array<Null<Texture>> = [];
	var outRuns:Array<Int> = [];

	// (the next quad's texture: a run of its own where it changes)
	function run(t:Null<Texture>) {
		if (k > runFirst && t != runTexture) {
			outTextures.push(runTexture);
			outRuns.push(runFirst);
			outRuns.push(k - runFirst);
			runFirst = k;
		}
		runTexture = t;
	}

	// (a quad's corners, centre moved by dx, dy device pixels)
	function move(b:Bytes, o:Int, dx:Float, dy:Float) {
		var w = width, h = height;
		for (c in 0...3) {
			var p = o + c * 16;
			b.setFloat(p, b.getFloat(p) + dx / w * 2);
			b.setFloat(p + 4, b.getFloat(p + 4) - dy / h * 2);
			b.setFloat(p + 8, b.getFloat(p + 8) + dx);
			b.setFloat(p + 12, b.getFloat(p + 12) + dy);
		}
		var ix = b.getFloat(o + 192);
		if (ix == -1e9) return;
		var cx = ix + b.getFloat(o + 200) + dx, cy = b.getFloat(o + 196) + b.getFloat(o + 204) + dy;
		var fx = Math.ffloor(cx), fy = Math.ffloor(cy);
		b.setFloat(o + 192, fx);
		b.setFloat(o + 196, fy);
		b.setFloat(o + 200, cx - fx);
		b.setFloat(o + 204, cy - fy);
	}

	function moveClip(b:Bytes, o:Int, dx:Float, dy:Float) {
		b.setFloat(o + 160, b.getFloat(o + 160) + dx);
		b.setFloat(o + 164, b.getFloat(o + 164) + dy);
		b.setFloat(o + 168, b.getFloat(o + 168) + dx);
		b.setFloat(o + 172, b.getFloat(o + 172) + dy);
	}

	// (group g's tiles where they fall now, cut to its clip and the frame, as helder.engine.ui.draw.Renderer.drawTiles cuts them)
	function tileGroup(g:Int, now:Array<Float>, out:Bytes) {
		var d = groupData, o = g * GROUP, f = Std.int(d[o]), c = Std.int(d[o + 1]), s = scale, T = helder.engine.ui.draw.Renderer.TILE;
		var cdx = c >= 0 ? within(c, now, true) * s : 0.0, cdy = c >= 0 ? within(c, now, false) * s : 0.0;
		if (snap) {
			cdx = Math.fround(cdx);
			cdy = Math.fround(cdy);
		}
		var cx0 = Math.max(d[o + 2] + cdx, 0), cy0 = Math.max(d[o + 3] + cdy, 0);
		var cx1 = Math.min(d[o + 4] + cdx, width), cy1 = Math.min(d[o + 5] + cdy, height);
		var radii = d, at = o + 6;
		var rx = d[o + 10], ry = d[o + 11], tx = d[o + 12] + shift(f, now, true), ty = d[o + 13] + shift(f, now, false), alpha = d[o + 14];
		var fx = (tx - rx) * s, fy = (ty - ry) * s;
		if (snap) {
			fx = Math.fround(fx);
			fy = Math.fround(fy);
		}
		var first = tileAt[g], last = g + 1 < tileAt.length ? tileAt[g + 1] : Std.int(tiles.length / 2);
		for (t in first...last) {
			var x0 = tiles[2 * t] * T + fx, y0 = tiles[2 * t + 1] * T + fy;
			var qx0 = Math.max(x0, cx0), qy0 = Math.max(y0, cy0), qx1 = Math.min(x0 + T, cx1), qy1 = Math.min(y0 + T, cy1);
			if (qx1 <= qx0 || qy1 <= qy0 || k * STRIDE + STRIDE > out.length) continue;
			run(tileTextures[t]);
			tile(out, k * STRIDE, qx0, qy0, qx1, qy1, (qx0 - x0) / T, (qy0 - y0) / T, (qx1 - x0) / T, (qy1 - y0) / T, alpha, cx0, cy0, cx1, cy1, radii, at);
			k++;
		}
	}

	// (a tile's quad as helder.engine.ui.draw.Renderer.quad writes it for drawTiles: flat, a GPU
	// texture, a pixel's margin, white at alpha, under the clip)
	function tile(b:Bytes, o:Int, x0:Float, y0:Float, x1:Float, y1:Float, u0:Float, v0:Float, u1:Float, v1:Float, alpha:Float, c0:Float, c1:Float,
			c2:Float, c3:Float, radii:Array<Float>, at:Int) {
		var m = 1.0, w = width, h = height;
		var ax = x0 - m, ay = y0 - m, bx = x1 + m, by = y1 + m;
		var hx = (x1 - x0) / 2, hy = (y1 - y0) / 2;
		var mu = (u1 - u0) * m / (x1 - x0), mv = (v1 - v0) * m / (y1 - y0);
		inline function corner(at:Int, X:Float, Y:Float) {
			b.setFloat(at, X / w * 2 - 1);
			b.setFloat(at + 4, 1 - Y / h * 2);
			b.setFloat(at + 8, X);
			b.setFloat(at + 12, Y);
		}
		corner(o, ax, ay);
		corner(o + 16, bx, ay);
		corner(o + 32, ax, by);
		b.setFloat(o + 48, u0 - mu);
		b.setFloat(o + 52, v0 - mv);
		b.setFloat(o + 56, u1 + mu);
		b.setFloat(o + 60, v1 + mv);
		b.setFloat(o + 64, hx);
		b.setFloat(o + 68, hy);
		b.setFloat(o + 72, hx + m);
		b.setFloat(o + 76, hy + m);
		for (i in 0...3)
			b.setFloat(o + 80 + i * 4, alpha);
		b.setFloat(o + 92, alpha);
		for (i in 0...4)
			b.setFloat(o + 96 + i * 4, 0);
		b.setFloat(o + 112, 0);
		b.setFloat(o + 116, 0);
		b.setFloat(o + 120, 0);
		b.setFloat(o + 124, 0);
		b.setFloat(o + 128, -1e9);
		b.setFloat(o + 132, -1e9);
		b.setFloat(o + 136, 1e9);
		b.setFloat(o + 140, 1e9);
		b.setFloat(o + 144, 2);
		b.setFloat(o + 148, 0);
		b.setFloat(o + 152, 0);
		b.setFloat(o + 156, 0);
		b.setFloat(o + 160, c0);
		b.setFloat(o + 164, c1);
		b.setFloat(o + 168, c2);
		b.setFloat(o + 172, c3);
		for (i in 0...4)
			b.setFloat(o + 176 + i * 4, radii[at + i]);
		var cx = (x0 + x1) / 2, cy = (y0 + y1) / 2, ix = Math.ffloor(cx), iy = Math.ffloor(cy);
		b.setFloat(o + 192, ix);
		b.setFloat(o + 196, iy);
		b.setFloat(o + 200, cx - ix);
		b.setFloat(o + 204, cy - iy);
		b.setFloat(o + 208, -1e9);
		b.setFloat(o + 212, -1e9);
		b.setFloat(o + 216, 1e9);
		b.setFloat(o + 220, 1e9);
	}

	// (a pass's clear colour: argb premultiplied, as every pixel drawn)
	@:hxmc.unsafe(gc) public static function clearTo(c:Commands, argb:Int) {
		var a = (argb >>> 24) / 255;
		c.float((argb >> 16 & 0xFF) / 255 * a);
		c.float((argb >> 8 & 0xFF) / 255 * a);
		c.float((argb & 0xFF) / 255 * a);
		c.float(a);
	}
}
