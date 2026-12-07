package helder.engine.text;

import haxe.io.Bytes;
import haxe.io.BytesOutput;
import helder.tools.test.Gen;
import helder.tools.test.Test;
import sys.io.File;

// COLR and CPAL read, variable COLRv1 deltas (VarIndexMap + ItemVariationStore),
// COLRv1 paint graph software rasterization, GlyphAtlas color glyph caching,
// and fuzz testing on mutated colour fonts.
function tests() {
	describe("Colr", () -> {
		test("the test font's paints: every base glyph's read", () -> {
			var f = FontFile.parse(File.getBytes("tests/text/colr/test_glyphs-glyf_colr_1.ttf"));
			var glyphs:Dynamic = haxe.Json.parse(File.getContent("tests/text/colr/glyphs.json"));
			var none = [for (g in (glyphs.test_glyphs : Array<Dynamic>)) if (f.colorPaint(f.glyph(g.cp)) == null) g.name];
			equals(none, []);
			equals(f.colr.palettes.length > 0, true);
		});

		test("GlyphAtlas.getColor rasterizes COLRv1 emoji and test glyphs in full color and caches them", () -> {
			var noto = FontFile.parse(File.getBytes("tests/text/colr/noto-colrv1-subset.ttf"));
			var glyphs:Dynamic = haxe.Json.parse(File.getContent("tests/text/colr/glyphs.json"));
			var atlas = new GlyphAtlas(256, 256);
			var firstCp:Int = (glyphs.noto : Array<Dynamic>)[0].cp;
			var gid = noto.glyph(firstCp);
			assert(gid != 0);

			var cg1 = atlas.getColor(noto, gid, 48);
			assert(cg1 != null);
			assert(cg1.width > 0 && cg1.height > 0);
			equals(cg1.pixels.length, cg1.width * cg1.height * 4);

			// Verify full-color non-monochrome pixels exist
			var nonZeroAlpha = 0;
			var colorful = 0;
			for (i in 0...cg1.width * cg1.height) {
				var o = i << 2;
				var r = cg1.pixels.get(o), g = cg1.pixels.get(o + 1), b = cg1.pixels.get(o + 2), a = cg1.pixels.get(o + 3);
				if (a > 0) nonZeroAlpha++;
				if (a > 20 && (r != g || g != b)) colorful++;
			}
			assert(nonZeroAlpha > 50, 'expected inked pixels, got $nonZeroAlpha');
			assert(colorful > 20, 'expected full-color pixels, got $colorful');

			// Second lookup hits the cache (same object reference)
			var cg2 = atlas.getColor(noto, gid, 48);
			assert(cg1 == cg2);

			// Custom palette produces a distinct cached bitmap
			var pal = [for (_ in 0...noto.colr.entries) 0xFF00FF00];
			var cg3 = atlas.getColor(noto, gid, 48, pal);
			assert(cg3 != null && cg3 != cg1);
		});

		test("COLRv1 rasterizer handles solid, linear/radial/sweep gradients, transforms, and composite modes", () -> {
			var testFont = FontFile.parse(File.getBytes("tests/text/colr/test_glyphs-glyf_colr_1.ttf"));
			var glyphs:Dynamic = haxe.Json.parse(File.getContent("tests/text/colr/glyphs.json"));
			var list:Array<Dynamic> = glyphs.test_glyphs;
			// Find representative glyphs covering gradients, transforms, and composites
			var checked = 0;
			for (item in list) {
				var name:String = item.name;
				if (name.indexOf("linear") >= 0 || name.indexOf("radial") >= 0 || name.indexOf("sweep") >= 0
					|| name.indexOf("composite") >= 0 || name.indexOf("transform") >= 0 || name.indexOf("rotate") >= 0) {
					var gid = testFont.glyph(item.cp);
					var bmp = ColrRasterizer.rasterize(testFont, gid, 32);
					assert(bmp != null, 'failed to rasterize $name');
					assert(bmp.width > 0 && bmp.height > 0, 'empty bitmap for $name');
					checked++;
					if (checked >= 12) break;
				}
			}
			assert(checked >= 6, 'expected at least 6 COLRv1 feature glyphs checked, got $checked');
		});

		test("COLRv1 variable paints apply VarIndexMap + ItemVariationStore deltas", () -> {
			// Build a minimal COLRv1 table with PaintVarTranslate (format 15) + PaintVarSolid (format 3)
			// + ItemVariationStore (1 axis, region 0..1..1, deltas: [dx=+200, dy=+100, alphaDelta=-8192 (-0.5)])
			var colrBytes = buildVarColrTable();
			var cpalBytes = buildSimpleCpal([0xFFFF0000]); // solid red
			var buf = new BytesOutput();
			buf.write(colrBytes);
			var cpalOff = buf.length;
			buf.write(cpalBytes);
			var colr = new Colr(buf.getBytes(), 0, colrBytes.length, cpalOff, cpalBytes.length);

			// Default coords (null): translate(0, 0) + Solid(0, 1.0)
			switch colr.paint(1) {
				case Transform(_, _, _, _, dx, dy, Solid(entry, alpha)):
					assert(Math.abs(dx) < 0.01 && Math.abs(dy) < 0.01);
					equals(entry, 0);
					assert(Math.abs(alpha - 1.0) < 0.01);
				case other:
					assert(false, 'unexpected default paint: $other');
			}

			// Varied coords ([0.5]): translate(+100, +50) + Solid(0, 0.75)
			switch colr.paint(1, [0.5]) {
				case Transform(_, _, _, _, dx, dy, Solid(entry, alpha)):
					assert(Math.abs(dx - 100) < 0.5, 'expected dx=100, got $dx');
					assert(Math.abs(dy - 50) < 0.5, 'expected dy=50, got $dy');
					equals(entry, 0);
					assert(Math.abs(alpha - 0.75) < 0.01, 'expected alpha=0.75, got $alpha');
				case other:
					assert(false, 'unexpected varied paint: $other');
			}
		});

		test("a mutated colour font: its paints read, or none", () -> {
			var seeds = [for (n in ["test_glyphs-glyf_colr_1.ttf", "noto-colrv1-subset.ttf"]) n => File.getBytes('tests/text/colr/$n')];
			property(mutated(seeds), b -> {
				var f = try FontFile.parse(b) catch (_:Dynamic) null;
				if (f == null) return;
				var c = try f.colr catch (e:Dynamic) {
					assert(false, 'COLR threw: $e');
					null;
				}
				if (c == null) return;
				for (g in 0...f.numGlyphs) {
					var e = try {
						f.colorPaint(g);
						null;
					} catch (e:Dynamic) Std.string(e);
					assert(e == null, e);
				}
			}, {cases: 100, seconds: 3, limit: 10, memory: 256});
		});
	});
}

private function u16(o:BytesOutput, v:Int) {
	o.writeByte((v >> 8) & 0xFF);
	o.writeByte(v & 0xFF);
}

private function s16(o:BytesOutput, v:Int)
	u16(o, v & 0xFFFF);

private function u24(o:BytesOutput, v:Int) {
	o.writeByte((v >> 16) & 0xFF);
	o.writeByte((v >> 8) & 0xFF);
	o.writeByte(v & 0xFF);
}

private function u32(o:BytesOutput, v:Int) {
	o.writeByte((v >> 24) & 0xFF);
	o.writeByte((v >> 16) & 0xFF);
	o.writeByte((v >> 8) & 0xFF);
	o.writeByte(v & 0xFF);
}

private function buildSimpleCpal(colors:Array<Int>):Bytes {
	var o = new BytesOutput();
	u16(o, 0); // version
	u16(o, colors.length); // numPaletteEntries
	u16(o, 1); // numPalettes
	u16(o, colors.length); // numColorRecords
	u32(o, 14); // colorRecordsArrayOffset
	u16(o, 0); // colorRecordIndices[0]
	for (c in colors) {
		// BGRA
		o.writeByte(c & 0xFF);
		o.writeByte((c >> 8) & 0xFF);
		o.writeByte((c >> 16) & 0xFF);
		o.writeByte((c >>> 24) & 0xFF);
	}
	return o.getBytes();
}

// COLRv1 header (34 bytes) + BaseGlyphList (10 bytes) + PaintVarTranslate (12 bytes)
// + PaintVarSolid (9 bytes) + ItemVariationStore (deltas: +200, +100, -8192).
private function buildVarColrTable():Bytes {
	var baseListOff = 34;
	var paintTranslateOff = baseListOff + 10; // 44
	var paintSolidOff = paintTranslateOff + 12; // 56
	var varStoreOff = paintSolidOff + 9; // 65

	var o = new BytesOutput();
	// COLRv1 header (34 bytes)
	u16(o, 1); // version
	u16(o, 0); // numBaseGlyphRecords (v0)
	u32(o, 0); // baseGlyphRecordsOffset
	u32(o, 0); // layerRecordsOffset
	u16(o, 0); // numLayerRecords
	u32(o, baseListOff); // baseGlyphListOffset
	u32(o, 0); // layerListOffset
	u32(o, 0); // clipListOffset
	u32(o, 0); // varIdxMapOffset (direct mapping: outer=0, inner=varIndex)
	u32(o, varStoreOff); // itemVariationStoreOffset

	// BaseGlyphList (10 bytes at 34): 1 record for glyph 1 -> PaintVarTranslate
	u32(o, 1);
	u16(o, 1); // glyphID
	u32(o, paintTranslateOff - baseListOff);

	// PaintVarTranslate (format 15, 12 bytes at 44): child=PaintVarSolid, dx=0, dy=0, varIndexBase=0
	o.writeByte(15);
	u24(o, paintSolidOff - paintTranslateOff);
	s16(o, 0);
	s16(o, 0);
	u32(o, 0);

	// PaintVarSolid (format 3, 9 bytes at 56): paletteIndex=0, alpha=1.0 (16384), varIndexBase=2
	o.writeByte(3);
	u16(o, 0);
	s16(o, 16384);
	u32(o, 2);

	// ItemVariationStore at 65: 1 axis, 1 region (0, 1, 1), 3 items: [200, 100, -8192]
	u16(o, 1); // format
	u32(o, 12); // variationRegionListOffset
	u16(o, 1); // itemVariationDataCount
	u32(o, 22); // itemVariationDataOffsets[0]
	// VariationRegionList
	u16(o, 1); // axisCount
	u16(o, 1); // regionCount
	s16(o, 0); // start 0.0
	s16(o, 16384); // peak 1.0
	s16(o, 16384); // end 1.0
	// ItemVariationData
	u16(o, 3); // itemCount
	u16(o, 1); // wordDeltaCount = 1 (s16)
	u16(o, 1); // regionIndexCount = 1
	u16(o, 0); // regionIndexes[0] = 0
	s16(o, 200); // inner 0: dx
	s16(o, 100); // inner 1: dy
	s16(o, -8192); // inner 2: alpha delta (-0.5 in F2DOT14)
	return o.getBytes();
}
