package helder.pdf.doc;

import helder.core.Bitmap;
import helder.engine.canvas.Blend.Blender;
import helder.engine.canvas.Blend;
import helder.engine.canvas.Canvas;
import helder.engine.canvas.Filter;
import helder.engine.canvas.Glyphs;
import helder.engine.canvas.Gradient.LinearGradient;
import helder.engine.canvas.Gradient.RadialGradient;
import helder.engine.canvas.Matrix;
import helder.engine.canvas.Paint;
import helder.engine.canvas.Path;
import helder.engine.canvas.ShapedRun;
import helder.engine.canvas.Stroke;

import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.engine.canvas.ColorGlyphs;
import helder.engine.canvas.Gradient;
import helder.pdf.doc.Recorder;
import helder.pdf.doc.PdfFonts;
import helder.engine.text.FontFile;

// A Document as a PDF (1.7): a page a recording, its calls as vectors.
// Paths as PDF's (m, l, c, h; f, f*, S; W n for clips, q and Q for saves),
// colours with their opacity and blend mode in an ExtGState, linear and
// radial gradients as axial and radial shadings (their stops a stitching
// function, their alpha a luminosity soft mask), images as image
// XObjects with their alpha as a soft mask, layers as transparency groups.
// What PDF cannot say (conic gradients, patterns, a gradient's reflect or
// repeat, erasing) is drawn on the CPU into an image of its own (the page's
// size, at `fallbackScale`). Streams Flate-compressed (helder.web.image's
// zlib).
//
// Text recorded as text (Recorder's Text ops, from GlyphText) is PDF text:
// each face one embedded subset font for the document (PdfFonts), each
// glyph placed where the layout put it (Tm, TJ), filled (Tr 0: a colour, or
// a linear or radial gradient as a pattern) or stroked (Tr 1, the pen in
// the painter's units, as a path's). What text cannot show as drawn is
// drawn apart and its text made invisible (Tr 3), so that copy and search
// still find it: a paint PDF's text cannot have (a pattern, a conic
// gradient, an unbounded operator: its outlines, then the CPU's), colour
// glyphs (COLR's layers as fills, CBDT's and sbix's bitmaps as images).
// Text in a layer with a filter (a shadow's copy) is outlines alone, so each
// character is found once. Characters ToUnicode cannot say glyph by glyph
// (a cluster of several glyphs, a glyph shown before for other characters,
// a right-to-left run in visual order) are an ActualText span of them in
// their logical order. Links, anchors, bookmarks, page labels and the
// document's information are Document's.
class PdfWriter {
	public var fallbackScale = 2.0;

	final objects:Array<Null<Bytes>> = [null];
	var resources:Resources;
	// (the page's resources' object: its forms' too)
	var resourcesId = 0;
	final fonts:PdfFonts;

	public function new() {
		fonts = new PdfFonts(this);
	}

	public static function write(doc:Document):Bytes
		return new PdfWriter().document(doc);

	@:allow(helder.pdf.doc)
	function reserve():Int {
		objects.push(null);
		return objects.length - 1;
	}

	@:allow(helder.pdf.doc)
	function set(id:Int, s:String)
		objects[id] = Bytes.ofString(s);

	@:allow(helder.pdf.doc)
	function stream(id:Int, dict:String, data:Bytes, compress = true) {
		var body = compress ? helder.core.compress.Deflate.zlib(data) : data;
		var b = new BytesBuffer();
		b.addString('<< $dict${compress ? " /Filter /FlateDecode" : ""} /Length ${body.length} >>\nstream\n');
		b.addBytes(body, 0, body.length);
		b.addString("\nendstream");
		objects[id] = b.getBytes();
	}

	@:allow(helder.pdf.doc)
	function add(s:String):Int {
		var id = reserve();
		set(id, s);
		return id;
	}

	public function document(doc:Document):Bytes {
		var pagesId = reserve();
		var kids = [for (_ in doc.pages) reserve()];
		for (i in 0...doc.pages.length)
			page(doc, i, kids[i], pagesId);
		set(pagesId, '<< /Type /Pages /Kids [${[for (k in kids) '$k 0 R'].join(" ")}] /Count ${kids.length} >>');
		fonts.write();
		var cat = new StringBuf();
		cat.add('<< /Type /Catalog /Pages $pagesId 0 R');
		var outline = outlines(doc, kids);
		if (outline > 0) cat.add(' /Outlines $outline 0 R /PageMode /UseOutlines');
		var dests = names(doc, kids);
		if (dests != "") cat.add(' /Names << /Dests << /Names [$dests] >> >>');
		var labels = pageLabels(doc);
		if (labels != "") cat.add(' /PageLabels << /Nums [$labels] >>');
		if (doc.lang != null) cat.add(' /Lang ${textString(doc.lang)}');
		var meta = reserve();
		stream(meta, "/Type /Metadata /Subtype /XML", xmp(doc), false);
		cat.add(' /Metadata $meta 0 R >>');
		var catalog = add(cat.toString());
		var info = add(infoDict(doc));
		var out = new BytesBuffer();
		// (the header, then a comment of bytes past ASCII: a binary file)
		var head = Bytes.ofHex("255044462d312e370a25e2e3cfd30a");
		out.addBytes(head, 0, head.length);
		var offsets = [0];
		var pos = head.length;
		for (i in 1...objects.length) {
			offsets.push(pos);
			var s = Bytes.ofString('$i 0 obj\n');
			out.addBytes(s, 0, s.length);
			var o = objects[i];
			out.addBytes(o, 0, o.length);
			var e = Bytes.ofString("\nendobj\n");
			out.addBytes(e, 0, e.length);
			pos += s.length + o.length + e.length;
		}
		var xref = new StringBuf();
		xref.add('xref\n0 ${objects.length}\n0000000000 65535 f \n');
		for (i in 1...objects.length)
			xref.add(StringTools.lpad(Std.string(offsets[i]), "0", 10) + " 00000 n \n");
		xref.add('trailer\n<< /Size ${objects.length} /Root $catalog 0 R /Info $info 0 R >>\nstartxref\n$pos\n%%EOF\n');
		out.addString(xref.toString());
		return out.getBytes();
	}

	function page(doc:Document, index:Int, id:Int, parent:Int) {
		var r = doc.pages[index];
		resources = new Resources();
		resourcesId = reserve();
		var content = new StringBuf();
		// (canvas units: y down from the top left)
		content.add('1 0 0 -1 0 ${r.height} cm\n');
		body(r, 0, r.ops.length, content, true);
		var cid = reserve();
		stream(cid, "", Bytes.ofString(content.toString()));
		set(resourcesId, resources.dict());
		var annots = [];
		for (l in doc.links)
			if (l.page == index) {
				var rect = '[${num(l.x)} ${num(r.height - l.y - l.h)} ${num(l.x + l.w)} ${num(r.height - l.y)}]';
				var target = l.uri != null ? '/A << /S /URI /URI ${byteString(l.uri)} >>' : '/Dest ${textString(l.name)}';
				annots.push(add('<< /Type /Annot /Subtype /Link /Rect $rect /Border [0 0 0] /F 4 $target >>'));
			}
		var a = annots.length > 0 ? ' /Annots [${[for (x in annots) '$x 0 R'].join(" ")}]' : "";
		set(id, '<< /Type /Page /Parent $parent 0 R /MediaBox [0 0 ${r.width} ${r.height}] /Resources $resourcesId 0 R /Contents $cid 0 R$a'
			+ ' /Group << /S /Transparency /CS /DeviceRGB >> >>');
	}

	// a place on a page as a destination (y its top, in the page's units; x null: the reader's)
	function dest(doc:Document, kids:Array<Int>, page:Int, x:Null<Float>, y:Float):String
		return '[${kids[page]} 0 R /XYZ ${x == null ? "null" : num(x)} ${num(doc.pages[page].height - y)} null]';

	// the named destinations' tree: one leaf, its names in the order of their strings' bytes
	function names(doc:Document, kids:Array<Int>):String {
		var byName = new Map<String, String>();
		for (a in doc.anchors)
			if (a.page >= 0 && a.page < kids.length) byName.set(a.name, dest(doc, kids, a.page, a.x, a.y));
		var list = [for (k in byName.keys()) k];
		list.sort((a, b) -> {
			var x = stringBytes(a), y = stringBytes(b);
			for (i in 0...(x.length < y.length ? x.length : y.length))
				if (x[i] != y[i]) return x[i] - y[i];
			return x.length - y.length;
		});
		return [for (k in list) '${textString(k)} ${byName.get(k)}'].join(" ");
	}

	// (a text string's bytes as textString writes it)
	static function stringBytes(s:String):Array<Int> {
		var out = [], ascii = true;
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c < 32 || c > 126) ascii = false;
		}
		if (ascii) return [for (i in 0...s.length) StringTools.fastCodeAt(s, i)];
		out.push(0xFE);
		out.push(0xFF);
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			out.push(c >> 8);
			out.push(c & 255);
		}
		return out;
	}

	// the bookmarks as the outline's items, each one's parent the last shallower one before it (0: none)
	function outlines(doc:Document, kids:Array<Int>):Int {
		var list = [for (b in doc.bookmarks) if (b.page >= 0 && b.page < kids.length) b];
		if (list.length == 0) return 0;
		var root = reserve();
		var ids = [for (_ in list) reserve()];
		var children:Array<Array<Int>> = [for (_ in list) []], top = [], stack:Array<Int> = [];
		for (i in 0...list.length) {
			while (stack.length > 0 && list[stack[stack.length - 1]].level >= list[i].level)
				stack.pop();
			if (stack.length == 0) top.push(i) else children[stack[stack.length - 1]].push(i);
			stack.push(i);
		}
		function count(i:Int):Int {
			var n = 0;
			for (c in children[i])
				n += 1 + count(c);
			return n;
		}
		function items(of:Array<Int>, up:Int) {
			for (k in 0...of.length) {
				var i = of[k], b = new StringBuf();
				b.add('<< /Title ${textString(list[i].title)} /Parent $up 0 R /Dest ${dest(doc, kids, list[i].page, null, list[i].y)}');
				if (k > 0) b.add(' /Prev ${ids[of[k - 1]]} 0 R');
				if (k + 1 < of.length) b.add(' /Next ${ids[of[k + 1]]} 0 R');
				var c = children[i];
				if (c.length > 0) b.add(' /First ${ids[c[0]]} 0 R /Last ${ids[c[c.length - 1]]} 0 R /Count ${count(i)}');
				b.add(" >>");
				set(ids[i], b.toString());
				items(c, ids[i]);
			}
		}
		items(top, root);
		set(root, '<< /Type /Outlines /First ${ids[top[0]]} 0 R /Last ${ids[top[top.length - 1]]} 0 R /Count ${list.length} >>');
		return root;
	}

	function pageLabels(doc:Document):String {
		var list = [for (l in doc.labels) if (l.page >= 0 && l.page < doc.pages.length) l];
		if (list.length == 0) return "";
		list.sort((a, b) -> a.page - b.page);
		var b = new StringBuf();
		// (the first range starts at the first page: numbers as usual before the first label)
		if (list[0].page != 0) b.add("0 << /S /D >> ");
		for (l in list) {
			var s = switch l.style {
				case "decimal": "D";
				case "lower-roman": "r";
				case "upper-roman": "R";
				case "lower-alpha": "a";
				case "upper-alpha": "A";
				case _: null;
			}
			b.add('${l.page} <<${s == null ? "" : ' /S /$s'}${l.prefix != "" ? ' /P ${textString(l.prefix)}' : ""}${l.start != 1 ? ' /St ${l.start}' : ""} >> ');
		}
		return StringTools.trim(b.toString());
	}

	function infoDict(doc:Document):String {
		var b = new StringBuf();
		b.add("<<");
		for (e in [
			["Title", doc.title],
			["Author", doc.author],
			["Subject", doc.subject],
			["Keywords", doc.keywords],
			["Creator", doc.creator],
			["Producer", doc.producer]
		])
			if (e[1] != null) b.add(' /${e[0]} ${textString(e[1])}');
		if (doc.created != null) b.add(' /CreationDate (${pdfDate(doc.created)})');
		if (doc.modified != null) b.add(' /ModDate (${pdfDate(doc.modified)})');
		b.add(" >>");
		return b.toString();
	}

	static function two(v:Int):String
		return StringTools.lpad(Std.string(v), "0", 2);

	static function pdfDate(d:Date):String
		return 'D:${d.getUTCFullYear()}${two(d.getUTCMonth() + 1)}${two(d.getUTCDate())}${two(d.getUTCHours())}${two(d.getUTCMinutes())}${two(d.getUTCSeconds())}Z';

	static function isoDate(d:Date):String
		return '${d.getUTCFullYear()}-${two(d.getUTCMonth() + 1)}-${two(d.getUTCDate())}T${two(d.getUTCHours())}:${two(d.getUTCMinutes())}:${two(d.getUTCSeconds())}Z';

	// the information again as XMP (Dublin Core's, XMP's and PDF's schemas)
	function xmp(doc:Document):Bytes {
		var esc = s -> StringTools.htmlEscape(s, true);
		var b = new StringBuf();
		b.add('<?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>\n<x:xmpmeta xmlns:x="adobe:ns:meta/">\n');
		b.add('<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\n<rdf:Description rdf:about=""');
		b.add(' xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:pdf="http://ns.adobe.com/pdf/1.3/">\n');
		b.add("<dc:format>application/pdf</dc:format>\n");
		if (doc.title != null) b.add('<dc:title><rdf:Alt><rdf:li xml:lang="x-default">${esc(doc.title)}</rdf:li></rdf:Alt></dc:title>\n');
		if (doc.author != null) b.add('<dc:creator><rdf:Seq><rdf:li>${esc(doc.author)}</rdf:li></rdf:Seq></dc:creator>\n');
		if (doc.subject != null) b.add('<dc:description><rdf:Alt><rdf:li xml:lang="x-default">${esc(doc.subject)}</rdf:li></rdf:Alt></dc:description>\n');
		if (doc.keywords != null) {
			b.add("<dc:subject><rdf:Bag>");
			for (k in doc.keywords.split(","))
				if (StringTools.trim(k) != "") b.add('<rdf:li>${esc(StringTools.trim(k))}</rdf:li>');
			b.add('</rdf:Bag></dc:subject>\n<pdf:Keywords>${esc(doc.keywords)}</pdf:Keywords>\n');
		}
		if (doc.lang != null) b.add('<dc:language><rdf:Bag><rdf:li>${esc(doc.lang)}</rdf:li></rdf:Bag></dc:language>\n');
		if (doc.producer != null) b.add('<pdf:Producer>${esc(doc.producer)}</pdf:Producer>\n');
		if (doc.creator != null) b.add('<xmp:CreatorTool>${esc(doc.creator)}</xmp:CreatorTool>\n');
		if (doc.created != null) b.add('<xmp:CreateDate>${isoDate(doc.created)}</xmp:CreateDate>\n');
		if (doc.modified != null) b.add('<xmp:ModifyDate>${isoDate(doc.modified)}</xmp:ModifyDate>\n');
		b.add('</rdf:Description>\n</rdf:RDF>\n</x:xmpmeta>\n<?xpacket end="w"?>');
		return Bytes.ofString(b.toString(), UTF8);
	}

	// a text string: printable ASCII as it is, else UTF-16BE after its byte order mark
	static function textString(s:String):String {
		var ascii = true;
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c < 32 || c > 126) ascii = false;
		}
		if (ascii) return byteString(s);
		var b = new StringBuf();
		b.add("<FEFF");
		for (i in 0...s.length)
			b.add(StringTools.hex(StringTools.fastCodeAt(s, i), 4));
		b.add(">");
		return b.toString();
	}

	// a string of bytes (a URI's UTF-8) as a literal, its parentheses and backslashes escaped
	static function byteString(s:String):String {
		var bytes = Bytes.ofString(s, UTF8), b = new StringBuf();
		b.add("(");
		for (i in 0...bytes.length) {
			var c = bytes.get(i);
			if (c == "(".code || c == ")".code || c == "\\".code) {
				b.addChar("\\".code);
				b.addChar(c);
			} else if (c < 32 || c > 126) {
				b.addChar("\\".code);
				for (k in [6, 3, 0])
					b.addChar("0".code + ((c >> k) & 7));
			} else b.addChar(c);
		}
		b.add(")");
		return b.toString();
	}

	// ops from..to into content; a layer's ops into a group of their own (asText: text as text, not in a
	// layer with a filter, a shadow's copy)
	function body(r:Recorder, from:Int, to:Int, out:StringBuf, asText:Bool) {
		var i = from;
		while (i < to) {
			var o = r.ops[i];
			switch o.kind {
				case Save:
					out.add("q\n");
				case Restore:
					out.add("Q\n");
				case Layer:
					// (its ops up to its restore: a transparency group drawn with its alpha and blend)
					var depth = 0, j = i + 1;
					while (j < to) {
						var k = r.ops[j].kind;
						if (k == Save || k == Layer) depth++;
						if (k == Restore) {
							if (depth == 0) break;
							depth--;
						}
						j++;
					}
					var inner = new StringBuf();
					body(r, i + 1, j, inner, asText && o.filter == null);
					var fid = reserve();
					stream(fid, '/Type /XObject /Subtype /Form /BBox [0 0 ${r.width} ${r.height}] /Group << /S /Transparency /CS /DeviceRGB >> /Resources $resourcesId 0 R', Bytes.ofString(inner.toString()));
					resources.forms.push(fid);
					var gs = resources.state(o.alpha, o.alpha, o.blend);
					// (the group in the canvas's units, as the page's content around it)
					out.add('q /$gs gs /Fm$fid Do Q\n');
					i = j;
				case Clip:
					path(o.path, o.matrix, out);
					out.add(o.evenOdd ? "W* n\n" : "W n\n");
				case Fill | StrokePath:
					paintOp(r, o, out);
				case Text:
					if (asText) {
						i = text(r, i, to, out);
						continue;
					}
					paintOp(r, o.outlined(), out);
				case Clear:
					if (((o.color >>> 24) & 255) > 0) {
						out.add('q ${rgb(o.color)} rg /${resources.state(((o.color >>> 24) & 255) / 255, 1, null)} gs 0 0 ${r.width} ${r.height} re f Q\n');
					}
				case ClearRect | Pixels:
					fallback(r, o, out);
				case Image:
					image(o, out);
			}
			i++;
		}
	}

	static final BYTE_STR:Array<String> = [for (i in 0...256) num(i / 255)];
	static final HEX_CODES:Array<Int> = [48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 65, 66, 67, 68, 69, 70];

	static inline function addHex4(out:StringBuf, v:Int) {
		out.addChar(HEX_CODES[(v >> 12) & 15]);
		out.addChar(HEX_CODES[(v >> 8) & 15]);
		out.addChar(HEX_CODES[(v >> 4) & 15]);
		out.addChar(HEX_CODES[v & 15]);
	}

	// (a number written straight into a StringBuf: at most four decimals, never an exponent)
	static function addNum(out:StringBuf, v:Float) {
		var n = Math.fround(v * 10000);
		if (n == 0 || !Math.isFinite(n)) {
			out.addChar("0".code);
			return;
		}
		if (n < 0) {
			out.addChar("-".code);
			n = -n;
		}
		var whole = Math.ffloor(n / 10000), frac = Std.int(n - whole * 10000);
		if (whole < 2147483647) out.add(Std.int(whole)) else out.add(whole);
		if (frac > 0) {
			out.addChar(".".code);
			var d0 = Std.int(frac / 1000), r0 = frac - d0 * 1000;
			var d1 = Std.int(r0 / 100), r1 = r0 - d1 * 100;
			var d2 = Std.int(r1 / 10), d3 = r1 - d2 * 10;
			out.addChar(48 + d0);
			if (r0 > 0) {
				out.addChar(48 + d1);
				if (r1 > 0) {
					out.addChar(48 + d2);
					if (d3 > 0) out.addChar(48 + d3);
				}
			}
		}
	}

	// (a number as PDF writes one: at most four decimals, never an exponent)
	static function num(v:Float):String {
		var b = new StringBuf();
		addNum(b, v);
		return b.toString();
	}

	static inline function addRgb(out:StringBuf, c:Int) {
		out.add(BYTE_STR[(c >> 16) & 255]);
		out.addChar(" ".code);
		out.add(BYTE_STR[(c >> 8) & 255]);
		out.addChar(" ".code);
		out.add(BYTE_STR[c & 255]);
	}

	static function rgb(c:Int):String
		return BYTE_STR[(c >> 16) & 255] + " " + BYTE_STR[(c >> 8) & 255] + " " + BYTE_STR[c & 255];

	// a path through m into canvas units
	static function path(p:Path, m:Matrix, out:StringBuf) {
		var pts = p.points;
		// (axis-aligned rectangle: one re operator instead of four lines and a close)
		if (p.verbCount == 5 && m.b == 0 && m.c == 0 && p.verbs[0] == Path.MOVE && p.verbs[1] == Path.LINE && p.verbs[2] == Path.LINE
			&& p.verbs[3] == Path.LINE && p.verbs[4] == Path.CLOSE) {
			var x0 = pts[0], y0 = pts[1], x1 = pts[2], y1 = pts[3], x2 = pts[4], y2 = pts[5], x3 = pts[6], y3 = pts[7];
			if ((y0 == y1 && x1 == x2 && y2 == y3 && x3 == x0) || (x0 == x1 && y1 == y2 && x2 == x3 && y3 == y0)) {
				var ax = m.a * x0 + m.e, ay = m.d * y0 + m.f;
				var bx = m.a * x2 + m.e, by = m.d * y2 + m.f;
				var rx = ax < bx ? ax : bx, ry = ay < by ? ay : by;
				addNum(out, rx);
				out.addChar(" ".code);
				addNum(out, ry);
				out.addChar(" ".code);
				addNum(out, Math.abs(bx - ax));
				out.addChar(" ".code);
				addNum(out, Math.abs(by - ay));
				out.add(" re\n");
				return;
			}
		}
		var pi = 0;
		inline function pt(k:Int) {
			addNum(out, m.mapX(pts[k], pts[k + 1]));
			out.addChar(" ".code);
			addNum(out, m.mapY(pts[k], pts[k + 1]));
			out.addChar(" ".code);
		}
		var lx = 0.0, ly = 0.0;
		for (i in 0...p.verbCount)
			switch p.verbs[i] {
				case Path.MOVE:
					pt(pi);
					out.add("m\n");
					lx = pts[pi];
					ly = pts[pi + 1];
					pi += 2;
				case Path.LINE:
					pt(pi);
					out.add("l\n");
					lx = pts[pi];
					ly = pts[pi + 1];
					pi += 2;
				case Path.QUAD:
					// (as a cubic: its control points two thirds of the way to the quadratic's)
					var cx = pts[pi], cy = pts[pi + 1], x = pts[pi + 2], y = pts[pi + 3];
					var c1x = lx + 2 / 3 * (cx - lx), c1y = ly + 2 / 3 * (cy - ly), c2x = x + 2 / 3 * (cx - x), c2y = y + 2 / 3 * (cy - y);
					addNum(out, m.mapX(c1x, c1y));
					out.addChar(" ".code);
					addNum(out, m.mapY(c1x, c1y));
					out.addChar(" ".code);
					addNum(out, m.mapX(c2x, c2y));
					out.addChar(" ".code);
					addNum(out, m.mapY(c2x, c2y));
					out.addChar(" ".code);
					pt(pi + 2);
					out.add("c\n");
					lx = x;
					ly = y;
					pi += 4;
				case Path.CUBIC:
					pt(pi);
					pt(pi + 2);
					pt(pi + 4);
					out.add("c\n");
					lx = pts[pi + 4];
					ly = pts[pi + 5];
					pi += 6;
				case _:
					out.add("h\n");
			}
	}

	// whether a paint is one PDF has: a colour, a linear or radial gradient padded, a bounded blend mode
	static function plainPaint(p:Paint):Bool {
		var s = p.shader;
		var plain = s == null || ((Std.isOfType(s, LinearGradient) || Std.isOfType(s, RadialGradient)) && (cast s : Gradient).spread == Gradient.PAD);
		return plain && !(p.blend != null && p.blend.unbounded);
	}

	// a paint as the graphics state's: its opacity and blend mode, its colour or pattern, to fill or stroke with
	function setPaint(r:Recorder, p:Paint, m:Matrix, stroke:Bool, out:StringBuf) {
		var s = p.shader;
		var alpha = p.alpha * (s == null ? ((p.color >>> 24) & 255) / 255 : 1);
		var smask = s != null ? gradientMask(r, cast s, m) : -1;
		var gs = resources.state(alpha, alpha, p.blend, smask);
		out.add("/");
		out.add(gs);
		out.add(" gs\n");
		if (s == null) {
			addRgb(out, p.color);
			out.add(stroke ? " RG\n" : " rg\n");
		} else {
			var pat = shadingPattern(r, cast s, m);
			out.add('/Pattern ${stroke ? "CS" : "cs"} /P$pat ${stroke ? "SCN" : "scn"}\n');
		}
	}

	static function pen(st:Stroke, out:StringBuf) {
		addNum(out, st.width);
		out.add(" w ");
		out.add(st.cap.kind);
		out.add(" J ");
		out.add(st.join.kind);
		out.add(" j ");
		addNum(out, st.miterLimit);
		out.add(" M\n");
		if (st.dash != null && st.dash.valid()) out.add('[${[for (d in st.dash.intervals) num(d)].join(" ")}] ${num(st.dash.offset)} d\n');
	}

	static inline function addCm(out:StringBuf, m:Matrix) {
		addNum(out, m.a);
		out.addChar(" ".code);
		addNum(out, m.b);
		out.addChar(" ".code);
		addNum(out, m.c);
		out.addChar(" ".code);
		addNum(out, m.d);
		out.addChar(" ".code);
		addNum(out, m.e);
		out.addChar(" ".code);
		addNum(out, m.f);
		out.add(" cm\n");
	}

	function paintOp(r:Recorder, o:Op, out:StringBuf) {
		var stroke = o.kind == StrokePath;
		if (!plainPaint(o.paint)) {
			fallback(r, o, out);
			return;
		}
		out.add("q\n");
		setPaint(r, o.paint, o.matrix, stroke, out);
		if (stroke) {
			// (a stroke in its own units: the transform made the PDF's, the pen with it)
			addCm(out, o.matrix);
			pen(o.stroke, out);
			path(o.path, Matrix.IDENTITY, out);
			out.add("S\nQ\n");
		} else {
			path(o.path, o.matrix, out);
			out.add(o.evenOdd ? "f*\nQ\n" : "f\nQ\n");
		}
	}

	// ---- text

	// consecutive Text ops of one text, their characters apart (a layout's lines, its runs of faces): its
	// glyphs in the order drawn, cut where all the glyphs before show characters before all those after;
	// a piece of one glyph whose characters ToUnicode can say is shown as it is, the others are each an
	// ActualText span of their characters in order (the next op after them returned)
	function text(r:Recorder, from:Int, to:Int, out:StringBuf):Int {
		var firstOp = r.ops[from], s = firstOp.run.text;
		// (fast path: a lone op of monotonic 1:1 non-ignorable glyphs that all map cleanly into ToUnicode)
		if (from + 1 >= to || r.ops[from + 1].kind != Text || r.ops[from + 1].run.text != s) {
			var run = firstOp.run, cnt = run.count;
			if (cnt > 0) {
				var simple = true, prevEnd = -1;
				for (k in 0...cnt) {
					var st = run.start(k), en = run.end(k);
					if (st < prevEnd || en <= st) {
						simple = false;
						break;
					}
					if (prevEnd >= 0 && st > prevEnd) {
						simple = false;
						break;
					}
					prevEnd = en;
				}
				if (simple && prevEnd == s.length) {
					var f = fonts.get(run.face);
					var allMapped = true;
					for (k in 0...cnt) {
						if (!f.map(run.id(k), s.substring(run.start(k), run.end(k)))) {
							allMapped = false;
							break;
						}
					}
					if (allMapped) {
						textPart(r, firstOp, 0, cnt, out);
						return from + 1;
					}
				}
			}
		}
		var j = from;
		var hulls:Array<Array<Int>> = [];
		while (j < to && r.ops[j].kind == Text && r.ops[j].run.text == s) {
			var run = r.ops[j].run, lo = 0x7FFFFFFF, hi = -1;
			for (k in 0...run.count) {
				if (run.start(k) < lo) lo = run.start(k);
				if (run.end(k) > hi) hi = run.end(k);
			}
			var apart = true;
			for (h in hulls)
				if (lo < h[1] && h[0] < hi) apart = false;
			if (!apart && hulls.length > 0) break;
			hulls.push([lo, hi]);
			j++;
		}
		var ops:Array<Int> = [], idx:Array<Int> = [];
		for (k in from...j)
			for (g in 0...r.ops[k].run.count) {
				ops.push(k);
				idx.push(g);
			}
		var n = ops.length;
		inline function runOf(q:Int):ShapedRun
			return r.ops[ops[q]].run;
		var after = [for (_ in 0...n + 1) 0x7FFFFFFF];
		var q = n - 1;
		while (q >= 0) {
			var st = runOf(q).start(idx[q]);
			after[q] = st < after[q + 1] ? st : after[q + 1];
			q--;
		}
		// (the pieces: glyphs a to b, characters lo to hi)
		var cuts:Array<Cut> = [];
		var a = 0, lo = 0x7FFFFFFF, hi = -1;
		for (q in 0...n) {
			var run = runOf(q), g = idx[q];
			if (run.start(g) < lo) lo = run.start(g);
			if (run.end(g) > hi) hi = run.end(g);
			if (hi > after[q + 1]) continue;
			cuts.push({a: a, b: q + 1, lo: lo, hi: hi});
			a = q + 1;
			lo = 0x7FFFFFFF;
			hi = -1;
		}
		var pieces:Array<{a:Int, b:Int, actual:Null<String>}> = [];
		for (i in 0...cuts.length) {
			var p = cuts[i], hi = p.hi;
			// (the default ignorable characters after it, which no glyph shows: a joiner, a selector)
			var limit = i + 1 < cuts.length ? cuts[i + 1].lo : s.length;
			while (hi < limit) {
				var c = StringTools.fastCodeAt(s, hi), len = 1;
				if (c >= 0xD800 && c < 0xDC00 && hi + 1 < s.length) {
					c = 0x10000 + ((c - 0xD800) << 10) + (StringTools.fastCodeAt(s, hi + 1) - 0xDC00);
					len = 2;
				}
				if (!ignorable(c)) break;
				hi += len;
			}
			var t = hi > p.lo ? s.substring(p.lo, hi) : "";
			var actual:Null<String> = t;
			if (p.b - p.a == 1) {
				var run = runOf(p.a);
				if (fonts.get(run.face).map(run.id(idx[p.a]), t)) actual = null;
			} else {
				// (where a glyph has its characters to itself, its ToUnicode says them too: for readers without ActualText)
				var shared = new Map<Int, Int>();
				for (x in p.a...p.b) {
					var st = runOf(x).start(idx[x]);
					shared.set(st, (shared.get(st) ?? 0) + 1);
				}
				for (x in p.a...p.b) {
					var rx = runOf(x), gx = idx[x], f = fonts.get(rx.face);
					if (shared.get(rx.start(gx)) == 1 && !f.mapped(rx.id(gx)) && rx.end(gx) > rx.start(gx)) f.map(rx.id(gx), s.substring(rx.start(gx), rx.end(gx)));
				}
			}
			pieces.push({a: p.a, b: p.b, actual: actual});
		}
		var k = 0;
		while (k < pieces.length) {
			var p = pieces[k], b = p.b;
			if (p.actual == null)
				while (k + 1 < pieces.length && pieces[k + 1].actual == null)
					b = pieces[++k].b;
			if (p.actual != null) out.add('/Span << /ActualText ${textString(p.actual)} >> BDC\n');
			var q = p.a;
			while (q < b) {
				var e = q;
				while (e < b && ops[e] == ops[q])
					e++;
				textPart(r, r.ops[ops[q]], idx[q], idx[e - 1] + 1, out);
				q = e;
			}
			if (p.actual != null) out.add("EMC\n");
			k++;
		}
		return j;
	}

	// (Unicode's default ignorable code points: drawn as nothing)
	static function ignorable(c:Int):Bool
		return c == 0xAD || c == 0x34F || c == 0x61C || c == 0x115F || c == 0x1160 || c == 0x17B4 || c == 0x17B5 || (c >= 0x180B && c <= 0x180F)
			|| (c >= 0x200B && c <= 0x200F) || (c >= 0x202A && c <= 0x202E) || (c >= 0x2060 && c <= 0x206F) || c == 0x3164 || (c >= 0xFE00 && c <= 0xFE0F)
			|| c == 0xFEFF || c == 0xFFA0 || (c >= 0xFFF0 && c <= 0xFFF8) || (c >= 0x1BCA0 && c <= 0x1BCA3) || (c >= 0x1D173 && c <= 0x1D17A)
			|| (c >= 0xE0000 && c <= 0xE0FFF);

	// whether text shows a glyph as it is drawn (not a colour one)
	static function colourGlyph(face:FontFile, g:Int, size:Float):Bool
		return face.bitmapsOnly || ColorGlyphs.has(face, g, size);

	// glyphs a to b of a Text op as a text object
	function textPart(r:Recorder, o:Op, a:Int, b:Int, out:StringBuf) {
		var run = o.run, face = run.face, f = fonts.get(face);
		if (resources.fonts.indexOf(f) < 0) resources.fonts.push(f);
		var stroke = o.stroke != null, visible = plainPaint(o.paint);
		var size = run.size, sx = size * run.scaleX;
		var hasColor = face.bitmapsOnly || face.hasColor;
		var colour:Null<Array<Bool>> = hasColor ? [for (k in a...b) colourGlyph(face, run.id(k), size)] : null;
		if (!visible) {
			// (a paint text cannot have: the outlines, drawn as a path is)
			var part = new ShapedRun(face, size);
			part.scaleX = run.scaleX;
			part.skew = run.skew;
			for (k in a...b)
				part.push(run.id(k), run.x(k), run.y(k), run.start(k), run.end(k));
			var g = new Glyphs();
			g.addRun(part);
			var p = new Op(stroke ? StrokePath : Fill, o.matrix);
			p.path = g.path;
			p.paint = o.paint;
			p.stroke = o.stroke;
			paintOp(r, p, out);
		} else if (colour != null)
			for (k in a...b)
				if (colour[k - a]) colourGlyphDrawn(r, o, k, out);
		out.add("q\n");
		addCm(out, o.matrix);
		if (visible) {
			setPaint(r, o.paint, o.matrix, stroke, out);
			if (stroke) pen(o.stroke, out);
		}
		out.add("BT\n/");
		out.add(f.name);
		out.add(" 1 Tf\n");
		var mode = -1, open = false, hexOpen = false, px = 0.0, py = 0.0;
		var invSx = 1000 / sx, advScale = sx / 1000, invEm = 1000 / face.unitsPerEm;
		for (k in a...b) {
			var want = !visible || (colour != null && colour[k - a]) ? 3 : stroke ? 1 : 0;
			if (want != mode) {
				if (hexOpen) {
					out.addChar(">".code);
					hexOpen = false;
				}
				if (open) out.add("] TJ\n");
				open = false;
				out.add(want);
				out.add(" Tr\n");
				mode = want;
			}
			var x = run.x(k), y = run.y(k), g = run.id(k);
			if (open && Math.abs(y - py) < 1e-4) {
				// (the pen moved from the advance's end to where the layout put the glyph)
				var adj = (px - x) * invSx;
				if (Math.abs(adj) >= 0.01) {
					if (hexOpen) {
						out.addChar(">".code);
						hexOpen = false;
					}
					addNum(out, adj);
					out.addChar(" ".code);
				}
			} else {
				if (hexOpen) {
					out.addChar(">".code);
					hexOpen = false;
				}
				if (open) out.add("] TJ\n");
				addNum(out, sx);
				out.add(" 0 ");
				addNum(out, run.skew * sx);
				out.addChar(" ".code);
				addNum(out, -size);
				out.addChar(" ".code);
				addNum(out, x);
				out.addChar(" ".code);
				addNum(out, y);
				out.add(" Tm\n[");
				open = true;
			}
			if (!hexOpen) {
				out.addChar("<".code);
				hexOpen = true;
			}
			addHex4(out, f.code(g));
			// (the width a reader advances by: W's, whole thousandths)
			px = x + Math.round(face.advance(g) * invEm) * advScale;
			py = y;
		}
		if (hexOpen) out.addChar(">".code);
		if (open) out.add("] TJ\n");
		out.add("ET\nQ\n");
	}

	// a colour glyph as it looks: drawn by ColorGlyphs into a recording of its
	// own, written as the page's ops are (COLR's paints as paths, clips,
	// transparency groups with their blend modes, linear and radial gradients
	// as shadings; what PDF cannot say, a conic gradient, an image), a
	// bitmap's PNG as an image
	function colourGlyphDrawn(r:Recorder, o:Op, k:Int, out:StringBuf) {
		var run = o.run, sub = new Recorder(r.width, r.height);
		var m = o.matrix;
		sub.setTransform(m.a, m.b, m.c, m.d, m.e, m.f);
		ColorGlyphs.draw(sub, run.face, run.id(k), run.size, run.x(k), run.y(k), run.scaleX, run.skew, run.palette, o.paint.color, o.paint.alpha);
		body(sub, 0, sub.ops.length, out, false);
	}

	// ---- gradients and images

	// a gradient's shading: an axial or radial one over its stops (a stitching function of linear ones)
	function shading(g:Gradient, alpha:Bool):Int {
		var n = g.stopCount;
		var fns = [], bounds = [], encode = [];
		inline function c(i:Int):String {
			var col = g.stopColor(i);
			return alpha ? num(((col >>> 24) & 255) / 255) : rgb(col);
		}
		if (n == 1) fns.push(add('<< /FunctionType 2 /Domain [0 1] /C0 [${c(0)}] /C1 [${c(0)}] /N 1 >>'));
		for (i in 0...n - 1) {
			fns.push(add('<< /FunctionType 2 /Domain [0 1] /C0 [${c(i)}] /C1 [${c(i + 1)}] /N 1 >>'));
			if (i > 0) bounds.push(num(g.stopOffset(i)));
			encode.push("0 1");
		}
		var fn = fns.length == 1 ? fns[0] : add('<< /FunctionType 3 /Domain [${num(g.stopOffset(0))} ${num(g.stopOffset(n - 1))}] /Functions [${[for (f in fns) '$f 0 R'].join(" ")}] /Bounds [${bounds.join(" ")}] /Encode [${encode.join(" ")}] >>');
		var cs = alpha ? "/DeviceGray" : "/DeviceRGB";
		if (Std.isOfType(g, LinearGradient)) {
			var l:LinearGradient = cast g;
			return add('<< /ShadingType 2 /ColorSpace $cs /Coords [${num(l.x0)} ${num(l.y0)} ${num(l.x1)} ${num(l.y1)}] /Domain [${num(g.stopOffset(0))} ${num(g.stopOffset(n - 1))}] /Function $fn 0 R /Extend [true true] >>');
		}
		var rg:RadialGradient = cast g;
		return add('<< /ShadingType 3 /ColorSpace $cs /Coords [${num(rg.x0)} ${num(rg.y0)} ${num(rg.r0)} ${num(rg.x1)} ${num(rg.y1)} ${num(rg.r1)}] /Domain [${num(g.stopOffset(0))} ${num(g.stopOffset(n - 1))}] /Function $fn 0 R /Extend [true true] >>');
	}

	// (the gradient's space in the page's: the flip, the transform, its own matrix)
	static function patternMatrix(r:Recorder, g:Gradient, m:Matrix, flip = true):String {
		var t = (flip ? new Matrix(1, 0, 0, -1, 0, r.height) : new Matrix()).multiply(m).multiply(g.matrix);
		return '[${num(t.a)} ${num(t.b)} ${num(t.c)} ${num(t.d)} ${num(t.e)} ${num(t.f)}]';
	}

	function shadingPattern(r:Recorder, g:Gradient, m:Matrix):Int {
		var sh = shading(g, false);
		var id = add('<< /Type /Pattern /PatternType 2 /Shading $sh 0 R /Matrix ${patternMatrix(r, g, m)} >>');
		resources.patterns.push(id);
		return id;
	}

	// a gradient whose stops are not all opaque: its alpha as a luminosity soft mask (-1: none needed)
	function gradientMask(r:Recorder, g:Gradient, m:Matrix):Int {
		var opaque = true;
		for (i in 0...g.stopCount)
			if (((g.stopColor(i) >>> 24) & 255) < 255) opaque = false;
		if (opaque) return -1;
		var sh = shading(g, true);
		// (inside the mask's group the page's flip is already the space: its default)
		var pat = add('<< /Type /Pattern /PatternType 2 /Shading $sh 0 R /Matrix ${patternMatrix(r, g, m, false)} >>');
		var form = reserve();
		stream(form, '/Type /XObject /Subtype /Form /BBox [0 0 ${r.width} ${r.height}] /Group << /S /Transparency /CS /DeviceGray >> /Resources << /Pattern << /P$pat $pat 0 R >> >>',
			Bytes.ofString('/Pattern cs /P$pat scn 0 0 ${r.width} ${r.height} re f'));
		return add('<< /Type /Mask /S /Luminosity /G $form 0 R >>');
	}

	// a bitmap as an image XObject, one per distinct image (by the bitmap, then its pixels)
	function imageObject(b:Bitmap, smooth:Bool):Int {
		var k = smooth ? 1 : 0, known = images.get(b);
		if (known != null && known[k] >= 0) return use(known[k]);
		var key = '${b.width}x${b.height}/$k/' + haxe.crypto.Md5.make(b.pixels).toHex();
		var id = imageKeys.get(key) ?? encode(b, smooth);
		imageKeys.set(key, id);
		if (known == null) images.set(b, known = [-1, -1]);
		known[k] = id;
		return use(id);
	}

	// (the page's resources naming it once)
	function use(id:Int):Int {
		if (!resources.images.contains(id)) resources.images.push(id);
		return id;
	}

	final images = new haxe.ds.ObjectMap<Bitmap, Array<Int>>();
	final imageKeys = new Map<String, Int>();

	// (premultiplied undone: RGB, its alpha a soft mask)
	function encode(b:Bitmap, smooth:Bool):Int {
		var n = b.width * b.height, rgbBytes = Bytes.alloc(n * 3), a = Bytes.alloc(n), straight = b.straight(), hasAlpha = false;
		for (i in 0...n) {
			rgbBytes.set(i * 3, straight.get(i * 4));
			rgbBytes.set(i * 3 + 1, straight.get(i * 4 + 1));
			rgbBytes.set(i * 3 + 2, straight.get(i * 4 + 2));
			a.set(i, straight.get(i * 4 + 3));
			if (straight.get(i * 4 + 3) < 255) hasAlpha = true;
		}
		var smask = -1;
		if (hasAlpha) {
			smask = reserve();
			stream(smask, '/Type /XObject /Subtype /Image /Width ${b.width} /Height ${b.height} /ColorSpace /DeviceGray /BitsPerComponent 8', a);
		}
		var id = reserve();
		stream(id, '/Type /XObject /Subtype /Image /Width ${b.width} /Height ${b.height} /ColorSpace /DeviceRGB /BitsPerComponent 8${smooth ? " /Interpolate true" : ""}${smask >= 0 ? ' /SMask $smask 0 R' : ""}', rgbBytes);
		return id;
	}

	// A bitmap's file as it is, where it says the same pixels: a JPEG (its
	// orientation the image's matrix, not its pixels), a PNG's IDAT; the
	// XObject and the JPEG's orientation, null where it can't.
	function passthrough(b:Bitmap, smooth:Bool):Null<{id:Int, orientation:Int}> {
		var src = b.source;
		if (src == null) return null;
		var k = smooth ? 1 : 0, key = 'file/$k/' + haxe.crypto.Md5.make(src).toHex();
		var known = sources.get(key);
		if (known != null) {
			use(known.id);
			return known;
		}
		var interpolate = smooth ? " /Interpolate true" : "";
		var found:Null<{id:Int, orientation:Int}> = null;
		var j = PdfImages.jpeg(src);
		if (j != null) {
			var turned = j.orientation >= 5 && j.orientation <= 8;
			if ((turned ? j.height : j.width) != b.width || (turned ? j.width : j.height) != b.height) return null;
			var space = j.components == 1 ? "/DeviceGray" : j.components == 3 ? "/DeviceRGB" : "/DeviceCMYK";
			var id = reserve();
			stream(id, '/Type /XObject /Subtype /Image /Width ${j.width} /Height ${j.height} /ColorSpace $space /BitsPerComponent 8${j.inverted ? " /Decode [1 0 1 0 1 0 1 0]" : ""}$interpolate /Filter /DCTDecode', src, false);
			found = {id: id, orientation: j.orientation};
		} else {
			var p = PdfImages.png(src);
			if (p == null || p.width != b.width || p.height != b.height) return null;
			var id = reserve();
			stream(id, '/Type /XObject /Subtype /Image /Width ${p.width} /Height ${p.height} /ColorSpace ${p.colors == 1 ? "/DeviceGray" : "/DeviceRGB"} /BitsPerComponent 8$interpolate /Filter /FlateDecode /DecodeParms << /Predictor 15 /Colors ${p.colors} /BitsPerComponent 8 /Columns ${p.width} >>', p.data, false);
			found = {id: id, orientation: 1};
		}
		sources.set(key, found);
		use(found.id);
		return found;
	}

	final sources = new Map<String, {id:Int, orientation:Int}>();

	function image(o:Op, out:StringBuf) {
		var r = o.rect, img = o.image;
		// (the source rectangle cut out of the bitmap, whole pixels)
		var sx = Std.int(Math.max(0, Math.floor(r[0]))), sy = Std.int(Math.max(0, Math.floor(r[1])));
		var sw = Std.int(Math.min(img.width - sx, Math.ceil(r[0] + r[2]) - sx)), sh = Std.int(Math.min(img.height - sy, Math.ceil(r[1] + r[3]) - sy));
		if (sw <= 0 || sh <= 0) return;
		var gs = resources.state(o.paint.alpha, o.paint.alpha, o.paint.blend);
		// (the whole of an image whose file says it: that file, its orientation placed by the matrix)
		var whole = sx == 0 && sy == 0 && sw == img.width && sh == img.height;
		var file = whole ? passthrough(img, o.smooth) : null;
		if (file != null) {
			var kx = r[6] / r[2], ky = r[7] / r[3];
			var dx = r[4] - r[0] * kx, dy = r[5] - r[1] * ky, dw = img.width * kx, dh = img.height * ky;
			var t = PdfImages.oriented(file.orientation);
			var m = o.matrix.clone().multiply(new Matrix(dw * t[0], dh * t[3], dw * t[1], dh * t[4], dx + dw * t[2], dy + dh * t[5]));
			out.add('q /$gs gs ${num(m.a)} ${num(m.b)} ${num(m.c)} ${num(m.d)} ${num(m.e)} ${num(m.f)} cm /Im${file.id} Do Q\n');
			return;
		}
		var cut = img;
		if (sx != 0 || sy != 0 || sw != img.width || sh != img.height) {
			cut = new Bitmap(sw, sh);
			for (j in 0...sh)
				cut.pixels.blit(j * sw * 4, img.pixels, ((sy + j) * img.width + sx) * 4, sw * 4);
		}
		var id = imageObject(cut, o.smooth);
		var kx = r[6] / r[2], ky = r[7] / r[3];
		var dx = r[4] + (sx - r[0]) * kx, dy = r[5] + (sy - r[1]) * ky, dw = sw * kx, dh = sh * ky;
		var m = o.matrix.clone().multiply(new Matrix(dw, 0, 0, -dh, dx, dy + dh));
		out.add('q /$gs gs ${num(m.a)} ${num(m.b)} ${num(m.c)} ${num(m.d)} ${num(m.e)} ${num(m.f)} cm /Im$id Do Q\n');
	}

	// one call PDF cannot say drawn on the CPU, placed as an image
	function fallback(r:Recorder, o:Op, out:StringBuf) {
		var k = fallbackScale, w = Std.int(Math.ceil(r.width * k)), h = Std.int(Math.ceil(r.height * k));
		var c = new Canvas(w, h);
		c.scale(k, k);
		var m = o.matrix;
		c.transform(m.a, m.b, m.c, m.d, m.e, m.f);
		switch o.kind {
			case Fill:
				var p = new Paint().copyFrom(o.paint);
				p.blend = null;
				c.fill(o.path, p, o.evenOdd);
			case StrokePath:
				var p = new Paint().copyFrom(o.paint);
				p.blend = null;
				c.stroke(o.path, o.stroke, p);
			case ClearRect:
				// (erasing: the page's white over it)
				c.fillRect(o.rect[0], o.rect[1], o.rect[2], o.rect[3], Paint.solid(0xFFFFFFFF));
			case Pixels:
				c.resetTransform();
				c.scale(k, k);
				c.drawImage(o.image, 0, 0, o.image.width, o.image.height, o.rect[0], o.rect[1], o.image.width, o.image.height, new Paint(), false);
			case _:
		}
		var id = imageObject(c.bitmap, true);
		var gs = resources.state(1, 1, o.paint == null ? null : o.paint.blend);
		out.add('q /$gs gs ${r.width} 0 0 -${r.height} 0 ${r.height} cm /Im$id Do Q\n');
	}
}

// A page's resources as they are used
private class Resources {
	public final fonts:Array<EmbeddedFont> = [];
	public final states:Array<String> = [];
	public final patterns:Array<Int> = [];
	public final images:Array<Int> = [];
	public final forms:Array<Int> = [];
	final stateMap = new Map<String, String>();
	var opaqueState:Null<String> = null;

	public function new() {}

	// an ExtGState of these opacities and blend mode: its name
	public function state(fill:Float, stroke:Float, blend:Null<Blender>, smask = -1):String {
		if (fill >= 1 && stroke >= 1 && blend == null && smask < 0) {
			if (opaqueState == null) {
				var s = "<< /Type /ExtGState /ca 1 /CA 1 /BM /Normal >>";
				var name = "GS" + states.length;
				states.push(s);
				stateMap.set(s, name);
				opaqueState = name;
			}
			return opaqueState;
		}
		var bm = blend == null ? "Normal" : switch blend.code {
			case 0: "Multiply";
			case 1: "Screen";
			case 2: "Overlay";
			case 3: "Darken";
			case 4: "Lighten";
			case 5: "ColorDodge";
			case 6: "ColorBurn";
			case 7: "HardLight";
			case 8: "SoftLight";
			case 9: "Difference";
			case 10: "Exclusion";
			case 11: "Hue";
			case 12: "Saturation";
			case 13: "Color";
			case 14: "Luminosity";
			case _: "Normal";
		}
		var s = '<< /Type /ExtGState /ca ${fill > 1 ? 1 : fill} /CA ${stroke > 1 ? 1 : stroke} /BM /$bm${smask >= 0 ? ' /SMask $smask 0 R' : ""} >>';
		var name = stateMap.get(s);
		if (name == null) {
			name = "GS" + states.length;
			states.push(s);
			stateMap.set(s, name);
		}
		return name;
	}

	public function dict():String {
		var b = new StringBuf();
		b.add("<< /Font << ");
		for (f in fonts)
			b.add('/${f.name} ${f.id} 0 R ');
		b.add(">> /ExtGState << ");
		for (i in 0...states.length)
			b.add('/GS$i ${states[i]} ');
		b.add(">> /Pattern << ");
		for (p in patterns)
			b.add('/P$p $p 0 R ');
		b.add(">> /XObject << ");
		for (p in images)
			b.add('/Im$p $p 0 R ');
		for (p in forms)
			b.add('/Fm$p $p 0 R ');
		b.add(">> >>");
		return b.toString();
	}
}

@:structInit private class Cut {
	public var a:Int;
	public var b:Int;
	public var lo:Int;
	public var hi:Int;
}
