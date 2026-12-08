package helder.engine.ui;

import helder.tools.test.Test;
import helder.engine.text.FontEncoder;
import helder.engine.text.FontFile;
import helder.engine.text.SystemFonts;

// The CSS engine's text (EngineText): its lines, min-content widths,
// carets, hits, selections and baselines; a span's font; a font replaced in
// place shaped again; a font's hyphens and language.
function tests() {
	final engine = new EngineText();
	final font = new Font("sans-serif", 14, 400, false, 1.25);
	// (the same sums in another order: their last bits apart on a target)
	function near(a:Float, b:Float)
		equals(Math.abs(a - b) < 1e-6, true, '$a, $b');
	describe("engine text", () -> {
		test("a line-through of a paragraph not drawn yet", () -> {
			var p = engine.layout("Buy milk", font, Math.NaN);
			equals(p.decoration(0, 8, LineThrough, 1).length, 1);
		});
		test("lines of the line height, min-content no wider than the text", () -> {
			for (t in [{text: "Hello world", lines: 1}, {text: "a\nbb\nccc", lines: 3}, {text: "", lines: 1}]) {
				var p = engine.layout(t.text, font, Math.NaN);
				equals(p.lineCount, t.lines);
				near(p.height, t.lines * 17.5);
				equals(p.minWidth <= p.width + 1e-6, true);
				equals(p.baseline > 0 && p.baseline < 17.5, true);
			}
			var hello = engine.layout("Hello world", font, Math.NaN);
			near(hello.minWidth, Math.max(engine.layout("Hello", font, Math.NaN).width, engine.layout("world", font, Math.NaN).width));
			var p = engine.layout("The quick brown fox jumps over the lazy dog", font, 120);
			equals(p.lineCount > 1, true);
			equals(p.width <= 120, true);
			near(p.height, p.lineCount * 17.5);
		});
		test("carets and hits, across hard breaks", () -> {
			var p = engine.layout("a\nbb\nccc", font, Math.NaN);
			for (i in 0...9) near(p.caret(i).y, (i < 2 ? 0 : i < 5 ? 1 : 2) * 17.5);
			for (i in [0, 2, 5]) near(p.caret(i).x, 0);
			equals(p.caret(4).x > p.caret(3).x, true);
			equals([for (y in [5.0, 25.0, 40.0]) p.hit(0, y)], [0, 2, 5]);
			equals([for (y in [5.0, 25.0, 40.0]) p.hit(100, y)], [1, 4, 8]);
		});
		test("a selection's rectangles", () -> {
			var p = engine.layout("The quick brown fox jumps over the lazy dog", font, 120);
			var r = p.selection(4, 30);
			equals(r.length > 1, true);
			near(r[0].x, p.caret(4).x);
			near(r[0].y, p.caret(4).y);
			for (s in r) equals(s.width > 0, true);
		});
		test("an empty text: a line of its height", () -> {
			var p = engine.layout("", font, 100);
			equals(p.lineCount, 1);
			equals(p.height, 17.5);
			equals(p.caret(0).height, 17.5);
		});
		test("a span in its own font: as wide as that font lays it", () -> {
			var bold = new Font("sans-serif", 14, 700, false, 1.25);
			var p = engine.layout("The quick fox", font, Math.NaN, [new TextSpan(4, 9, bold)]);
			near(p.caret(9).x - p.caret(4).x, engine.layout("quick", bold, Math.NaN).width);
		});
		test("spans in its own font: drawn at its baseline", () -> {
			var p = engine.layout("import { x }", font, Math.NaN, [new TextSpan(0, 6, font), new TextSpan(7, 10, font)]);
			near(p.baseline, engine.layout("import { x }", font, Math.NaN).baseline);
			for (r in p.runs(200, Left)) near(r.y[0], p.baseline);
		});
		test("a larger span: its glyphs on the line's baseline", () -> {
			var big = new Font("sans-serif", 20, 400, false, 1.25), p = engine.layout("a big b", font, Math.NaN, [new TextSpan(2, 5, big)]);
			var ys = [for (r in p.runs(200, Left)) for (y in r.y) y];
			for (y in ys) near(y, ys[0]);
		});
		test("a font replaced: the same text shaped again", () -> {
			var box = [[{x: 0.0, y: 0.0, on: true}, {x: 0.0, y: 500.0, on: true}, {x: 100.0, y: 500.0, on: true}, {x: 100.0, y: 0.0, on: true}]];
			function face(name:String, glyphs:Array<FontGlyph>)
				return FontEncoder.encode({family: "Replaced", postScriptName: name, unitsPerEm: 1000, ascender: 800, descender: -200, glyphs: glyphs});
			var fonts = new SystemFonts();
			var file = fonts.add(face("A", [{codes: [], advance: 500, contours: []}, {codes: [97], advance: 500, contours: box}, {codes: [98], advance: 300, contours: box}]))[0];
			var text = new EngineText(fonts), f = new Font("Replaced", 10, 400, false, 1.2);
			near(text.layout("ab", f, Math.NaN).width, 8);
			near(text.layout("ab", f, 100).width, 8);
			// (the glyphs in another order, other advances: the old shaping's would be wrong)
			file.replace(FontFile.parse(face("B", [
				{codes: [], advance: 500, contours: []},
				{codes: [120], advance: 100, contours: box},
				{codes: [97], advance: 800, contours: box},
				{codes: [98], advance: 300, contours: box}
			])));
			near(text.layout("ab", f, Math.NaN).width, 11);
			near(text.layout("ab", f, 100).width, 11);
		});
		test("a document's faces, there later: the same text in them", () -> {
			var fonts = new helder.engine.ui.box.FontMatch(), text = new EngineText(null, fonts), f = new Font("Web, sans-serif", 10, 400, false, 1.2);
			equals(text.layout("ab", f, Math.NaN).width == 20, false);
			fonts.faces.add("Web", FontFile.parse(sys.io.File.getBytes("tests/flow/fixtures/Ahem.ttf")));
			near(text.layout("ab", f, Math.NaN).width, 20);
			near(text.layout("ab", f, 100).width, 20);
		});
		test("hyphens: auto by the font's language", () -> {
			helder.engine.text.Hyphenation.add(helder.engine.text.hyphenation.Nl.patterns());
			var fonts = new SystemFonts();
			fonts.add(helder.core.Embed.bytes("helder/engine/text/fonts/Inter.ttf"));
			var text = new EngineText(fonts);
			function lines(t:String, hyphens:Hyphens, ?lang:String)
				return text.layout(t, new Font("Inter", 16, 400, false, 1.25, 0, 0, Normal, null, "", hyphens, lang), 50).lineCount;
			equals(lines("woordenboek", Manual, "nl"), 1);
			equals(lines("woordenboek", Auto, "nl"), 3);
			equals(lines("woordenboek", Auto, "ja"), 1);
			equals(lines("woordenboek", Auto), 1);
			equals(lines("woor­denboek", None, "nl"), 1);
			equals(lines("woor­denboek", Manual, "nl"), 2);
		});
	});
}
