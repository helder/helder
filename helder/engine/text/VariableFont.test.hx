package helder.engine.text;

import haxe.ds.Vector;
import haxe.io.Bytes;
import haxe.io.BytesOutput;
import helder.engine.text.GlyphAtlas.AtlasGlyph;
import helder.tools.test.Test;

// Variable font tests: avar piecewise-linear mapping, gvar shared tuples +
// private point numbers + IUP (Interpolate Untouched Points), HVAR advance
// width deltas, MVAR metric deltas, CSS axis propagation (instanceFor), and
// GlyphAtlas cache separation per variation instance.
function tests() {
	describe("VariableFont", () -> {
		#if (helder.os == "macos" && target.name == "hxmc")
		test("a variable font is drawn after another, its bytes still there", () -> {
			var bytes = helder.core.Embed.bytes("helder/engine/text/fonts/Inter.ttf");
			function font(n:Int):FontFile {
				var b = Bytes.alloc(bytes.length + n);
				b.blit(0, bytes, 0, bytes.length);
				return FontFile.parse(b);
			}
			function draw(f:FontFile, char:String):String {
				var pool = helder.platform.apple.objc.Runtime.objc_autoreleasePoolPush(), out = new Shaping.GlyphBitmap();
				Shaping.backend().rasterize(f, f.glyph(char.charCodeAt(0)), 40, 0, out);
				helder.platform.apple.objc.Runtime.objc_autoreleasePoolPop(pool);
				return out.width + "x" + out.height + " " + out.pixels.sub(0, out.width * out.height).toHex();
			}
			var first = font(1);
			draw(first, "a");
			draw(font(2), "a");
			// (what was freed written over)
			var n:hxmc.I64 = bytes.length + 1, junk = [for (i in 0...200) hxmc.unsafe.LibC.malloc(n)];
			for (p in junk) hxmc.unsafe.LibC.memset(p, 0xFF, n);
			for (p in junk) hxmc.unsafe.LibC.free(p);
			assert(draw(first, "R") == draw(font(3), "R"));
		});
		#end

		test("avar piecewise-linear segment mapping transforms normalized axis coords", () -> {
			// Build fvar (1 axis: wght 100..400..900) + avar mapping 0.5 -> 0.25
			var fvar = buildFvar([{tag: "wght", min: 100, def: 400, max: 900}]);
			var avar = buildAvar([
				[[-1.0, -1.0], [0.0, 0.0], [0.5, 0.25], [1.0, 1.0]]
			]);
			var buf = new BytesOutput();
			var fvarOff = 0;
			buf.write(fvar);
			var avarOff = buf.length;
			buf.write(avar);
			var vars = new Variations(buf.getBytes(), fvarOff, avarOff, -1);

			// wght=650 -> raw normalized = (650-400)/(900-400) = 0.5 -> avar maps to 0.25
			var c = vars.normalize(["wght" => 650]);
			assert(Math.abs(c[0] - 0.25) < 0.001, 'expected ~0.25, got ${c[0]}');

			// wght=775 -> raw normalized = 0.75 -> halfway between (0.5->0.25) and (1.0->1.0) = 0.625
			var c2 = vars.normalize(["wght" => 775]);
			assert(Math.abs(c2[0] - 0.625) < 0.001, 'expected ~0.625, got ${c2[0]}');

			// wght=250 -> raw normalized = -0.5 -> linear segment (-1->-1 to 0->0) = -0.5
			var c3 = vars.normalize(["wght" => 250]);
			assert(Math.abs(c3[0] - (-0.5)) < 0.001, 'expected ~-0.5, got ${c3[0]}');
		});

		test("gvar shared tuples + private points + IUP interpolates untouched contour points", () -> {
			// 4-point contour: (0,0), (100,0), (100,100), (0,100), plus 4 phantom points (n=8)
			// Touch only points 0 (dx=+20, dy=0) and 2 (dx=+60, dy=+40) at peak wght=+1.0.
			// Point 1 has x=100 (same as pt 2 -> dx=+60), y=0 (same as pt 0 -> dy=0).
			// Point 3 has x=0 (same as pt 0 -> dx=+20), y=100 (same as pt 2 -> dy=+40).
			var fvar = buildFvar([{tag: "wght", min: 100, def: 400, max: 900}]);
			var gvar = buildGvarIup();
			var buf = new BytesOutput();
			var fvarOff = 0;
			buf.write(fvar);
			var gvarOff = buf.length;
			buf.write(gvar);
			var vars = new Variations(buf.getBytes(), fvarOff, -1, gvarOff);

			var xs = Vector.fromArrayCopy([0.0, 100.0, 100.0, 0.0, 0.0, 200.0, 0.0, 0.0]);
			var ys = Vector.fromArrayCopy([0.0, 0.0, 100.0, 100.0, 0.0, 0.0, 0.0, 0.0]);
			var dx = Vector.fromArrayCopy([0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]);
			var dy = Vector.fromArrayCopy([0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]);
			vars.deltas(0, [0.5], 8, xs, ys, [3], dx, dy);

			// At scalar 0.5: pt0=(+10,0), pt1=(+30,0), pt2=(+30,+20), pt3=(+10,+20)
			assert(Math.abs(dx[0] - 10) < 0.01 && Math.abs(dy[0] - 0) < 0.01);
			assert(Math.abs(dx[1] - 30) < 0.01 && Math.abs(dy[1] - 0) < 0.01);
			assert(Math.abs(dx[2] - 30) < 0.01 && Math.abs(dy[2] - 20) < 0.01);
			assert(Math.abs(dx[3] - 10) < 0.01 && Math.abs(dy[3] - 20) < 0.01);
		});

		test("HVAR advance deltas and MVAR metric deltas apply to variable FontFile instances", () -> {
			var fvar = buildFvar([{tag: "wght", min: 100, def: 400, max: 900}]);
			var hvar = buildHvar([0, 100]); // glyph 0 delta=0, glyph 1 delta=+100 at wght=+1.0
			var mvar = buildMvar([
				{tag: "hasc", delta: 80},
				{tag: "hdsc", delta: -40},
				{tag: "hlgp", delta: 20},
			]);
			var buf = new BytesOutput();
			var fvarOff = 0;
			buf.write(fvar);
			var hvarOff = buf.length;
			buf.write(hvar);
			var mvarOff = buf.length;
			buf.write(mvar);
			var vars = new Variations(buf.getBytes(), fvarOff, -1, -1, hvarOff, mvarOff);

			equals(vars.hasHvar(), true);
			assert(Math.abs(vars.advanceDelta(1, [0.5]) - 50) < 0.01);
			assert(Math.abs(vars.advanceDelta(1, [1.0]) - 100) < 0.01);
			assert(Math.abs(vars.metricDelta("hasc", [0.5]) - 40) < 0.01);
			assert(Math.abs(vars.metricDelta("hdsc", [1.0]) - (-40)) < 0.01);
			assert(Math.abs(vars.metricDelta("hlgp", [1.0]) - 20) < 0.01);

			// Also verify end-to-end on a real minimal TrueType font with fvar + HVAR + MVAR
			var ttf = buildMinimalVarTtf(fvar, hvar, mvar);
			var base = FontFile.parse(ttf);
			var baseAdv = base.advance(1);
			var baseAsc = base.ascender;
			var baseDesc = base.descender;
			var baseGap = base.lineGap;

			var bold = base.instance(["wght" => 900]);
			equals(bold.advance(1), baseAdv + 100);
			equals(bold.ascender, baseAsc + 80);
			equals(bold.descender, baseDesc - 40);
			equals(bold.lineGap, baseGap + 20);
		});

		test("instanceFor propagates CSS weight/stretch/oblique/variation-settings and GlyphAtlas separates instances", () -> {
			var inter = FontFile.parse(helder.core.Embed.bytes("helder/engine/text/fonts/Inter.ttf"));
			var light = inter.instanceFor(300);
			var bold = inter.instanceFor(700);
			// Explicit font-variation-settings overrides CSS font-weight
			var overridden = inter.instanceFor(300, 100, false, 0, 0, ["wght" => 800]);

			equals(light.weight, 300);
			equals(bold.weight, 700);
			equals(overridden.weight, 800);
			assert(light.variationKey != bold.variationKey);
			assert(bold.variationKey != overridden.variationKey);

			var g = inter.glyph("H".code);
			assert(light.advance(g) < bold.advance(g));
			assert(bold.advance(g) < overridden.advance(g));

			// GlyphAtlas caches distinct bitmaps for distinct variable instances
			var atlas = new GlyphAtlas(256, 256);
			var bLight = atlas.get(light, g, 24, 0);
			var bBold = atlas.get(bold, g, 24, 0);
			assert(bLight != null && bBold != null);
			assert(bLight != bBold);
			// Bold glyph has strictly more ink coverage than light glyph
			inline function ink(ag:AtlasGlyph):Int {
				var sum = 0;
				for (y in 0...ag.h)
					for (x in 0...ag.w)
						sum += atlas.pixels.get((ag.y + y) * atlas.width + ag.x + x);
				return sum;
			}
			assert(ink(bBold) > ink(bLight), 'expected bold ink (${ink(bBold)}) > light ink (${ink(bLight)})');
		});
	});
}

private function u16(o:BytesOutput, v:Int) {
	o.writeByte((v >> 8) & 0xFF);
	o.writeByte(v & 0xFF);
}

private function s16(o:BytesOutput, v:Int) {
	u16(o, v & 0xFFFF);
}

private function u32(o:BytesOutput, v:Int) {
	o.writeByte((v >> 24) & 0xFF);
	o.writeByte((v >> 16) & 0xFF);
	o.writeByte((v >> 8) & 0xFF);
	o.writeByte(v & 0xFF);
}

private function fixed(o:BytesOutput, v:Float) {
	u32(o, Math.round(v * 65536));
}

private function f2dot14(o:BytesOutput, v:Float) {
	s16(o, Math.round(v * 16384));
}

private function buildFvar(axes:Array<{tag:String, min:Float, def:Float, max:Float}>):Bytes {
	var o = new BytesOutput();
	u16(o, 1);
	u16(o, 0);
	u16(o, 16); // axesArrayOffset
	u16(o, 2); // reserved
	u16(o, axes.length);
	u16(o, 20); // axisSize
	u16(o, 0); // instanceCount
	u16(o, 0); // instanceSize
	for (a in axes) {
		o.writeString(a.tag);
		fixed(o, a.min);
		fixed(o, a.def);
		fixed(o, a.max);
		u16(o, 0); // flags
		u16(o, 256); // nameID
	}
	return o.getBytes();
}

private function buildAvar(maps:Array<Array<Array<Float>>>):Bytes {
	var o = new BytesOutput();
	u16(o, 1);
	u16(o, 0);
	u16(o, 0); // reserved
	u16(o, maps.length);
	for (m in maps) {
		u16(o, m.length);
		for (p in m) {
			f2dot14(o, p[0]);
			f2dot14(o, p[1]);
		}
	}
	return o.getBytes();
}

// Builds a 1-axis, 1-glyph gvar with shared tuple [+1.0], private point numbers [0, 2],
// and deltas dx=[+20, +60], dy=[0, +40].
private function buildGvarIup():Bytes {
	// Serialized glyph variation data for glyph 0
	var gdata = new BytesOutput();
	// Serialized tuple data: private point numbers [0, 2], dx=[20, 60], dy=[0, 40]
	var tdata = new BytesOutput();
	tdata.writeByte(2); // 2 points
	tdata.writeByte(1); // byte run of 2 points: 0, +2
	tdata.writeByte(0);
	tdata.writeByte(2);
	// dx: run of 2 bytes: 20, 60
	tdata.writeByte(1);
	tdata.writeByte(20);
	tdata.writeByte(60);
	// dy: run of 2 bytes: 0, 40
	tdata.writeByte(1);
	tdata.writeByte(0);
	tdata.writeByte(40);
	var tb = tdata.getBytes();

	u16(gdata, 1); // tupleVariationCount = 1 (no shared points)
	u16(gdata, 8); // dataOffset (4 + 4 bytes tuple header)
	u16(gdata, tb.length); // variationDataSize
	u16(gdata, 0x2000 | 0); // PRIVATE_POINT_NUMBERS | sharedTupleIndex 0
	gdata.write(tb);
	var gb = gdata.getBytes();
	if ((gb.length & 1) != 0) {
		var pad = new BytesOutput();
		pad.write(gb);
		pad.writeByte(0);
		gb = pad.getBytes();
	}

	var o = new BytesOutput();
	u16(o, 1); // major
	u16(o, 0); // minor
	u16(o, 1); // axisCount
	u16(o, 1); // sharedTupleCount
	var sharedOff = 20 + 4; // after 20-byte header + 2 uint16 offsets
	u32(o, sharedOff);
	u16(o, 1); // glyphCount
	u16(o, 0); // short offsets
	u32(o, sharedOff + 2); // glyphVariationDataArrayOffset
	// offsets[0..1] (in units of 2 bytes)
	u16(o, 0);
	u16(o, gb.length >> 1);
	// sharedTuple[0]: peak = +1.0
	f2dot14(o, 1.0);
	o.write(gb);
	return o.getBytes();
}

// Single-axis ItemVariationStore with 1 region (0..1..1) and 1 ItemVariationData table.
private function buildVarStore(deltas:Array<Int>):Bytes {
	var o = new BytesOutput();
	u16(o, 1); // format
	u32(o, 12); // variationRegionListOffset
	u16(o, 1); // itemVariationDataCount
	u32(o, 22); // itemVariationDataOffsets[0] (12 + 4 + 6 = 22)
	// VariationRegionList (at 12): 1 axis, 1 region (0, 1, 1)
	u16(o, 1);
	u16(o, 1);
	f2dot14(o, 0.0);
	f2dot14(o, 1.0);
	f2dot14(o, 1.0);
	// ItemVariationData (at 22): itemCount, wordDeltaCount=1 (s16), regionIndexCount=1
	u16(o, deltas.length);
	u16(o, 1);
	u16(o, 1);
	u16(o, 0); // regionIndexes[0] = 0
	for (d in deltas) s16(o, d);
	return o.getBytes();
}

private function buildHvar(advDeltas:Array<Int>):Bytes {
	var store = buildVarStore(advDeltas);
	var o = new BytesOutput();
	u16(o, 1);
	u16(o, 0);
	u32(o, 20); // itemVariationStoreOffset
	u32(o, 0); // direct glyphId mapping
	u32(o, 0);
	u32(o, 0);
	o.write(store);
	return o.getBytes();
}

private function buildMvar(records:Array<{tag:String, delta:Int}>):Bytes {
	var store = buildVarStore([for (r in records) r.delta]);
	var storeOff = 12 + records.length * 8;
	var o = new BytesOutput();
	u16(o, 1);
	u16(o, 0);
	u16(o, 0); // reserved
	u16(o, 8); // valueRecordSize
	u16(o, records.length);
	u16(o, storeOff);
	for (i in 0...records.length) {
		o.writeString(records[i].tag);
		u16(o, 0); // outer
		u16(o, i); // inner
	}
	o.write(store);
	return o.getBytes();
}

// Appends fvar, HVAR, and MVAR tables to a minimal valid TrueType font built via FontEncoder.
private function buildMinimalVarTtf(fvar:Bytes, hvar:Bytes, mvar:Bytes):Bytes {
	var base = FontEncoder.encode({
		family: "VarTest",
		unitsPerEm: 1000,
		ascender: 800,
		descender: -200,
		lineGap: 100,
		glyphs: [
			{codes: [], advance: 500, contours: []},
			{
				codes: ["A".code],
				advance: 600,
				contours: [[{x: 0, y: 0, on: true}, {x: 500, y: 0, on: true}, {x: 500, y: 700, on: true}, {x: 0, y: 700, on: true}]]
			}
		]
	});
	// Extract existing tables from base sfnt and add fvar, HVAR, MVAR
	var numTables = (base.get(4) << 8) | base.get(5);
	var tbls:Array<{tag:String, data:Bytes}> = [];
	for (i in 0...numTables) {
		var r = 12 + i * 16;
		var tag = base.getString(r, 4);
		var off = (base.get(r + 8) << 24) | (base.get(r + 9) << 16) | (base.get(r + 10) << 8) | base.get(r + 11);
		var len = (base.get(r + 12) << 24) | (base.get(r + 13) << 16) | (base.get(r + 14) << 8) | base.get(r + 15);
		tbls.push({tag: tag, data: base.sub(off, len)});
	}
	tbls.push({tag: "fvar", data: fvar});
	tbls.push({tag: "HVAR", data: hvar});
	tbls.push({tag: "MVAR", data: mvar});
	tbls.sort((a, b) -> a.tag < b.tag ? -1 : a.tag > b.tag ? 1 : 0);

	var o = new BytesOutput();
	u32(o, 0x00010000);
	u16(o, tbls.length);
	u16(o, 0);
	u16(o, 0);
	u16(o, 0);
	var offset = 12 + tbls.length * 16;
	for (t in tbls) {
		o.writeString(t.tag);
		u32(o, 0);
		u32(o, offset);
		u32(o, t.data.length);
		offset += (t.data.length + 3) & ~3;
	}
	for (t in tbls) {
		o.write(t.data);
		while ((o.length & 3) != 0) o.writeByte(0);
	}
	return o.getBytes();
}
