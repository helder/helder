package helder.engine.text;

import haxe.io.Bytes;
import helder.engine.text.GlyphAtlas.GlyphRequest;
import helder.engine.text.TextShaper.ShapeRequest;
import helder.engine.ui.flow.InlineShaper;
import helder.engine.ui.flow.InlineShaper.InlineShapeRequest;
import helder.tools.test.Test;

function tests() {
	describe("TextShaper & Parallel GlyphAtlas", () -> {
		var hanken = FontFile.parse(sys.io.File.getBytes("tests/fonts/HankenGrotesk-Regular.ttf"));
		var inter = FontFile.parse(sys.io.File.getBytes("helder/engine/text/fonts/Inter.ttf"));
		var sysFonts = SystemFonts.get();
		var fallbacks = sysFonts.fallbacks();

		function makeSet(primary:FontFile, size:Float):FontSet
			return new FontSet(primary, fallbacks, size, cp -> sysFonts.fallbackFor(cp), cp -> sysFonts.emojiFor(cp));

		function assertLayoutsEqual(a:TextLayout, b:TextLayout, label:String) {
			equals(a.glyphCount, b.glyphCount);
			equals(a.lines.length, b.lines.length);
			equals(a.direction, b.direction);
			assert(Math.abs(a.width - b.width) < 1e-9, label + " width");
			assert(Math.abs(a.height - b.height) < 1e-9, label + " height");
			assert(Math.abs(a.minWidth - b.minWidth) < 1e-9, label + " minWidth");
			for (l in 0...a.lines.length) {
				var la = a.lines[l], lb = b.lines[l];
				equals(la.start, lb.start);
				equals(la.end, lb.end);
				equals(la.glyphStart, lb.glyphStart);
				equals(la.glyphEnd, lb.glyphEnd);
				assert(Math.abs(la.width - lb.width) < 1e-9, label + " line width");
				assert(Math.abs(la.top - lb.top) < 1e-9, label + " line top");
				assert(Math.abs(la.height - lb.height) < 1e-9, label + " line height");
				assert(Math.abs(la.baseline - lb.baseline) < 1e-9, label + " line baseline");
			}
			for (g in 0...a.glyphCount) {
				equals(a.glyphId(g), b.glyphId(g));
				equals(a.glyphFont(g).id, b.glyphFont(g).id);
				equals(a.glyphCluster(g), b.glyphCluster(g));
				equals(a.glyphLevel(g), b.glyphLevel(g));
				equals(a.glyphHidden(g), b.glyphHidden(g));
				assert(a.glyphX(g) == b.glyphX(g), label + " glyphX " + g);
				assert(a.glyphAdvance(g) == b.glyphAdvance(g), label + " glyphAdvance " + g);
				assert(a.glyphOffsetX(g) == b.glyphOffsetX(g), label + " glyphOffsetX " + g);
				assert(a.glyphOffsetY(g) == b.glyphOffsetY(g), label + " glyphOffsetY " + g);
			}
		}

		test("parallel TextShaper.shapeBatch is bit-identical to serial across ASCII, Latin, Arabic/Hebrew RTL, emoji, and fallbacks", () -> {
			var set16 = makeSet(hanken, 16);
			var set14 = makeSet(inter, 14);
			var samples = [
				"The quick brown fox jumps over the lazy dog. Office waffle figure AVATAR To Wa.",
				"Café résumé naïve über façade — typographic kerning & ligatures: fi fl ffi ffl.",
				"مرحبا بالعالم! هذا نص عربي لاختبار التشكيل والربط في الاتجاه من اليمين إلى اليسار.",
				"שלום עולם! טקסט בעברית לבדיקת כיווניות מימין לשמאל.",
				"Mixed bidi: Hello مرحبا 123 שלום (world) [test] 456!",
				"Emoji & symbols: 🚀🔥✨🎉👨‍👩‍👧‍👦 café → ← ↑ ↓ ∑ ∞",
				"CJK fallback: 日本語のテキストと中文测试以及한국어 텍스트.",
				"Short line\nSecond line with\ttab stop and   spaces."
			];
			var requests:Array<ShapeRequest> = [];
			for (rep in 0...4) {
				for (i in 0...samples.length) {
					var s = samples[i];
					var fs = (i + rep) % 2 == 0 ? set16 : set14;
					var maxW = i % 3 == 0 ? 180.0 : i % 3 == 1 ? 320.0 : Math.NaN;
					requests.push(new ShapeRequest(s, fs, 1.4, maxW, null, 0, i == 1 ? 0.5 : 0.0, i == 0 ? 1.0 : 0.0));
				}
			}
			var serial = TextShaper.shapeBatch(requests, false);
			var parallel = TextShaper.shapeBatch(requests, true, 4);
			equals(parallel.length, serial.length);
			for (i in 0...requests.length)
				assertLayoutsEqual(serial[i], parallel[i], "req " + i);
		});

		test("parallel InlineShaper.shapeBatch matches serial with deduplication, RTL, and overrides", () -> {
			var set = makeSet(hanken, 16);
			var words = [
				"Hello", "world", "office", "waffle", "AVATAR", "Hello", "café", "résumé",
				"مرحبا", "بالعالم", "שלום", "עולם", "🚀🔥", "日本語", "fi-fl", "kerning",
				"paragraph", "shaping", "parallel", "deterministic", "glyphs", "atlas", "world", "batch"
			];
			var requests:Array<InlineShapeRequest> = [];
			for (i in 0...words.length) {
				var w = words[i];
				var flags = (i >= 8 && i <= 11) ? InlineShaper.RTL : (i == 12 ? InlineShaper.OVERRIDE : 0);
				requests.push(new InlineShapeRequest(set, 1, w, 0, w.length, flags, i % 5 == 0 ? 0.25 : 0.0, 0.0));
			}
			var sSerial = new InlineShaper();
			var sParallel = new InlineShaper();
			var rSerial = sSerial.shapeBatch(requests, false);
			var rParallel = sParallel.shapeBatch(requests, true, 4);

			equals(sParallel.entries, sSerial.entries);
			equals(sParallel.glyphs, sSerial.glyphs);
			for (i in 0...requests.length) {
				var eA = rSerial[i], eB = rParallel[i];
				equals(eB, eA);
				equals(sParallel.glyphStart(eB), sSerial.glyphStart(eA));
				equals(sParallel.glyphCount(eB), sSerial.glyphCount(eA));
				equals(sParallel.plain(eB), sSerial.plain(eA));
				assert(sParallel.width(eB) == sSerial.width(eA), "word width " + i);
				var n = sSerial.glyphCount(eA);
				var gA = sSerial.glyphStart(eA), gB = sParallel.glyphStart(eB);
				for (k in 0...n) {
					equals(sParallel.id(gB + k), sSerial.id(gA + k));
					equals(sParallel.face(gB + k).id, sSerial.face(gA + k).id);
					equals(sParallel.cluster(gB + k), sSerial.cluster(gA + k));
					assert(sParallel.advance(gB + k) == sSerial.advance(gA + k), "adv");
					assert(sParallel.dx(gB + k) == sSerial.dx(gA + k), "dx");
					assert(sParallel.dy(gB + k) == sSerial.dy(gA + k), "dy");
				}
			}
		});

		test("parallel GlyphAtlas.prepareBatch produces byte-identical atlas pixels and shelf layout", () -> {
			var chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.,!?@#%&()";
			var reqs:Array<GlyphRequest> = [];
			for (i in 0...chars.length) {
				var cp = chars.charCodeAt(i);
				var f = i % 2 == 0 ? hanken : inter;
				var g = f.glyph(cp);
				var sub = (i % 3) * 20;
				var oblique = i % 7 == 0;
				var blur = i % 11 == 0 ? 1.5 : 0.0;
				var ink = i % 2 == 0 ? 0x000000 : 0xFFFFFF;
				reqs.push(new GlyphRequest(f, g, 18, sub, oblique, blur, ink));
			}
			// Include duplicates to verify deduplication preserves first-seen order.
			reqs.push(reqs[0]);
			reqs.push(reqs[5]);

			var serialAtlas = new GlyphAtlas(512, 512);
			var parallelAtlas = new GlyphAtlas(512, 512);
			serialAtlas.begin();
			parallelAtlas.begin();

			for (r in reqs)
				serialAtlas.get(r.font, r.glyph, r.size, r.sub, r.oblique, r.blur, r.ink);

			var committed = parallelAtlas.prepareBatch(reqs, true, 4);
			assert(committed == chars.length, "committed unique glyphs");
			equals(parallelAtlas.dirtyX0, serialAtlas.dirtyX0);
			equals(parallelAtlas.dirtyY0, serialAtlas.dirtyY0);
			equals(parallelAtlas.dirtyX1, serialAtlas.dirtyX1);
			equals(parallelAtlas.dirtyY1, serialAtlas.dirtyY1);
			equals(parallelAtlas.pixels.compare(serialAtlas.pixels), 0);
			assert(parallelAtlas.dirtyRects.length >= 4, "tracked dirty rects");
			parallelAtlas.clean();
			equals(parallelAtlas.dirtyX1, 0);
			equals(parallelAtlas.dirtyRects.length, 0);
		});

		test("thread-safe GlyphAtlas staging queue commits off-main-thread rasterized bitmaps accurately", () -> {
			var chars = "ABCDEFGHIJKLMNOPQRSTUVWX";
			var direct = new GlyphAtlas(512, 512);
			var staged = new GlyphAtlas(512, 512);
			direct.begin();
			staged.begin();

			var reqs = [for (i in 0...chars.length) new GlyphRequest(hanken, hanken.glyph(chars.charCodeAt(i)), 20, 0, false, 0.0, 0x111111)];
			for (r in reqs)
				direct.get(r.font, r.glyph, r.size, r.sub, r.oblique, r.blur, r.ink);

			#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
			FontFile.enterParallel();
			var done = new sys.thread.Lock();
			var dispatched = 0;
			var half = Std.int(reqs.length / 2);
			if (helder.core.jobs.Pool.dispatch(() -> {
				for (i in 0...half)
					staged.enqueueStaged(staged.rasterizeStaged(reqs[i]));
				done.release();
			})) dispatched++;
			for (i in half...reqs.length)
				staged.enqueueStaged(staged.rasterizeStaged(reqs[i]));
			for (_ in 0...dispatched)
				done.wait();
			FontFile.leaveParallel();
			#else
			for (r in reqs)
				staged.enqueueStaged(staged.rasterizeStaged(r));
			#end

			var n = staged.drainStaged();
			equals(n, reqs.length);
			equals(staged.drainStaged(), 0);
			assert(staged.dirtyX1 > staged.dirtyX0, "dirty region marked for batched upload");

			function glyphPixels(a:GlyphAtlas, g:GlyphAtlas.AtlasGlyph):Bytes {
				var b = Bytes.alloc(g.w * g.h);
				for (y in 0...g.h)
					b.blit(y * g.w, a.pixels, (g.y + y) * a.width + g.x, g.w);
				return b;
			}
			for (r in reqs) {
				var ga = require(direct.get(r.font, r.glyph, r.size, r.sub, r.oblique, r.blur, r.ink));
				var gb = require(staged.get(r.font, r.glyph, r.size, r.sub, r.oblique, r.blur, r.ink));
				equals(gb.w, ga.w);
				equals(gb.h, ga.h);
				equals(gb.left, ga.left);
				equals(gb.top, ga.top);
				equals(glyphPixels(staged, gb).compare(glyphPixels(direct, ga)), 0);
			}
		});

		test("clean single-threaded fallback when Jobs.workers == 0", () -> {
			var prev = helder.core.jobs.Jobs.workers;
			helder.core.jobs.Jobs.workers = 0;
			try {
				equals(TextShaper.workerCount(), 1);
				var set = makeSet(hanken, 16);
				var reqs = [for (i in 0...20) new ShapeRequest("Fallback check " + i, set, 1.2, 200)];
				var res = TextShaper.shapeBatch(reqs, true, 4);
				equals(res.length, 20);
				for (i in 0...20)
					assert(res[i].glyphCount > 0, "shaped " + i);
			} catch (e:Dynamic) {
				helder.core.jobs.Jobs.workers = prev;
				throw e;
			}
			helder.core.jobs.Jobs.workers = prev;
		});
	});
}
