package helder.web.encoding;

import haxe.io.Bytes;
import helder.tools.test.Test;
import helder.web.encoding.Encodings;

private function fnvStep(h:Int, cp:Int):Int {
	h = (h ^ (cp & 0xff)) * 16777619;
	h = (h ^ ((cp >>> 8) & 0xff)) * 16777619;
	return h;
}

private function hashString(s:String):String {
	var h:Int = 0x811c9dc5;
	for (i in 0...s.length) h = fnvStep(h, StringTools.fastCodeAt(s, i));
	return StringTools.hex(h, 8).toLowerCase();
}

private function hexUnits(s:String):String {
	var parts = [for (i in 0...s.length) "0x" + StringTools.hex(StringTools.fastCodeAt(s, i)).toLowerCase()];
	return parts.join(",");
}

private function bytesOf(arr:Array<Int>):Bytes {
	var b = Bytes.alloc(arr.length);
	for (i in 0...arr.length) b.set(i, arr[i]);
	return b;
}

function tests() {
	describe("Encoding", () -> {
		test("resolves all 228 WHATWG labels and trims only ASCII whitespace", () -> {
			var groups:Array<{name:String, labels:Array<String>}> = [
				{name: "utf-8", labels: ["unicode-1-1-utf-8", "unicode11utf8", "unicode20utf8", "utf-8", "utf8", "x-unicode20utf8"]},
				{name: "ibm866", labels: ["866", "cp866", "csibm866", "ibm866"]},
				{name: "iso-8859-2", labels: ["csisolatin2", "iso-8859-2", "iso-ir-101", "iso8859-2", "iso88592", "iso_8859-2", "iso_8859-2:1987", "l2", "latin2"]},
				{name: "iso-8859-3", labels: ["csisolatin3", "iso-8859-3", "iso-ir-109", "iso8859-3", "iso88593", "iso_8859-3", "iso_8859-3:1988", "l3", "latin3"]},
				{name: "iso-8859-4", labels: ["csisolatin4", "iso-8859-4", "iso-ir-110", "iso8859-4", "iso88594", "iso_8859-4", "iso_8859-4:1988", "l4", "latin4"]},
				{name: "iso-8859-5", labels: ["csisolatincyrillic", "cyrillic", "iso-8859-5", "iso-ir-144", "iso8859-5", "iso88595", "iso_8859-5", "iso_8859-5:1988"]},
				{name: "iso-8859-6", labels: ["arabic", "asmo-708", "csiso88596e", "csiso88596i", "csisolatinarabic", "ecma-114", "iso-8859-6", "iso-8859-6-e", "iso-8859-6-i", "iso-ir-127", "iso8859-6", "iso88596", "iso_8859-6", "iso_8859-6:1987"]},
				{name: "iso-8859-7", labels: ["csisolatingreek", "ecma-118", "elot_928", "greek", "greek8", "iso-8859-7", "iso-ir-126", "iso8859-7", "iso88597", "iso_8859-7", "iso_8859-7:1987", "sun_eu_greek"]},
				{name: "iso-8859-8", labels: ["csiso88598e", "csisolatinhebrew", "hebrew", "iso-8859-8", "iso-8859-8-e", "iso-ir-138", "iso8859-8", "iso88598", "iso_8859-8", "iso_8859-8:1988", "visual"]},
				{name: "iso-8859-8-i", labels: ["csiso88598i", "iso-8859-8-i", "logical"]},
				{name: "iso-8859-10", labels: ["csisolatin6", "iso-8859-10", "iso-ir-157", "iso8859-10", "iso885910", "l6", "latin6"]},
				{name: "iso-8859-13", labels: ["iso-8859-13", "iso8859-13", "iso885913"]},
				{name: "iso-8859-14", labels: ["iso-8859-14", "iso8859-14", "iso885914"]},
				{name: "iso-8859-15", labels: ["csisolatin9", "iso-8859-15", "iso8859-15", "iso885915", "iso_8859-15", "l9"]},
				{name: "iso-8859-16", labels: ["iso-8859-16"]},
				{name: "koi8-r", labels: ["cskoi8r", "koi", "koi8", "koi8-r", "koi8_r"]},
				{name: "koi8-u", labels: ["koi8-ru", "koi8-u"]},
				{name: "macintosh", labels: ["csmacintosh", "mac", "macintosh", "x-mac-roman"]},
				{name: "windows-874", labels: ["dos-874", "iso-8859-11", "iso8859-11", "iso885911", "tis-620", "windows-874"]},
				{name: "windows-1250", labels: ["cp1250", "windows-1250", "x-cp1250"]},
				{name: "windows-1251", labels: ["cp1251", "windows-1251", "x-cp1251"]},
				{name: "windows-1252", labels: ["ansi_x3.4-1968", "ascii", "cp1252", "cp819", "csisolatin1", "ibm819", "iso-8859-1", "iso-ir-100", "iso8859-1", "iso88591", "iso_8859-1", "iso_8859-1:1987", "l1", "latin1", "us-ascii", "windows-1252", "x-cp1252"]},
				{name: "windows-1253", labels: ["cp1253", "windows-1253", "x-cp1253"]},
				{name: "windows-1254", labels: ["cp1254", "csisolatin5", "iso-8859-9", "iso-ir-148", "iso8859-9", "iso88599", "iso_8859-9", "iso_8859-9:1989", "l5", "latin5", "windows-1254", "x-cp1254"]},
				{name: "windows-1255", labels: ["cp1255", "windows-1255", "x-cp1255"]},
				{name: "windows-1256", labels: ["cp1256", "windows-1256", "x-cp1256"]},
				{name: "windows-1257", labels: ["cp1257", "windows-1257", "x-cp1257"]},
				{name: "windows-1258", labels: ["cp1258", "windows-1258", "x-cp1258"]},
				{name: "x-mac-cyrillic", labels: ["x-mac-cyrillic", "x-mac-ukrainian"]},
				{name: "gbk", labels: ["chinese", "csgb2312", "csiso58gb231280", "gb2312", "gb_2312", "gb_2312-80", "gbk", "iso-ir-58", "x-gbk"]},
				{name: "gb18030", labels: ["gb18030"]},
				{name: "big5", labels: ["big5", "big5-hkscs", "cn-big5", "csbig5", "x-x-big5"]},
				{name: "euc-jp", labels: ["cseucpkdfmtjapanese", "euc-jp", "x-euc-jp"]},
				{name: "iso-2022-jp", labels: ["csiso2022jp", "iso-2022-jp"]},
				{name: "shift_jis", labels: ["csshiftjis", "ms932", "ms_kanji", "shift-jis", "shift_jis", "sjis", "windows-31j", "x-sjis"]},
				{name: "euc-kr", labels: ["cseuckr", "csksc56011987", "euc-kr", "iso-ir-149", "korean", "ks_c_5601-1987", "ks_c_5601-1989", "ksc5601", "ksc_5601", "windows-949"]},
				{name: "utf-16be", labels: ["unicodefffe", "utf-16be"]},
				{name: "utf-16le", labels: ["csunicode", "iso-10646-ucs-2", "ucs-2", "unicode", "unicodefeff", "utf-16", "utf-16le"]},
				{name: "x-user-defined", labels: ["x-user-defined"]}
			];
			var count = 0;
			for (g in groups) {
				for (lbl in g.labels) {
					count++;
					var dec = new TextDecoder(" \t\n\x0c\r" + lbl.toUpperCase() + " \t\r\n");
					equals(dec.encoding, g.name);
				}
			}
			// 228 total labels minus 6 replacement labels = 222 TextDecoder labels
			equals(count, 222);

			// Replacement labels resolve in Encodings.fromLabel but throw RangeError in TextDecoder
			for (lbl in ["csiso2022kr", "hz-gb-2312", "iso-2022-cn", "iso-2022-cn-ext", "iso-2022-kr", "replacement"]) {
				equals(Encodings.fromLabel(lbl), REPLACEMENT);
				var errName = "";
				try new TextDecoder(lbl) catch (e:EncodingError) errName = e.name;
				equals(errName, "RangeError");
			}

			// Non-ASCII whitespace (VT, NBSP, BOM) must NOT be trimmed
			for (bad in ["\x0butf-8", "utf-8\x0b", "\u00a0utf-8", "\ufeffutf-8", "", "utf-32", "latin-1"]) {
				equals(Encodings.fromLabel(bad), null);
			}
		});

		test("matches WHATWG reference for all 28 single-byte encodings and x-user-defined across 0x00..0xFF", () -> {
			var all256 = Bytes.alloc(256);
			for (i in 0...256) all256.set(i, i);
			var expected:Array<{enc:String, hash:String}> = [
				{enc: "ibm866", hash: "1d036885"},
				{enc: "iso-8859-2", hash: "2a1501f2"},
				{enc: "iso-8859-3", hash: "629257a3"},
				{enc: "iso-8859-4", hash: "edbb5b8c"},
				{enc: "iso-8859-5", hash: "f1fe7d6a"},
				{enc: "iso-8859-6", hash: "463cd454"},
				{enc: "iso-8859-7", hash: "6cd5aef8"},
				{enc: "iso-8859-8", hash: "03f84785"},
				{enc: "iso-8859-8-i", hash: "03f84785"},
				{enc: "iso-8859-10", hash: "b889462b"},
				{enc: "iso-8859-13", hash: "402fbfd2"},
				{enc: "iso-8859-14", hash: "4ab581d7"},
				{enc: "iso-8859-15", hash: "ed813380"},
				{enc: "iso-8859-16", hash: "0fa51654"},
				{enc: "koi8-r", hash: "6da1cd4e"},
				{enc: "koi8-u", hash: "4c5afe26"},
				{enc: "macintosh", hash: "034c7245"},
				{enc: "windows-874", hash: "1aa4640d"},
				{enc: "windows-1250", hash: "9ee33060"},
				{enc: "windows-1251", hash: "e61d8b9f"},
				{enc: "windows-1252", hash: "27509e00"},
				{enc: "windows-1253", hash: "73691c45"},
				{enc: "windows-1254", hash: "4ec1689e"},
				{enc: "windows-1255", hash: "6a7345c3"},
				{enc: "windows-1256", hash: "ebeb1568"},
				{enc: "windows-1257", hash: "db3e09f1"},
				{enc: "windows-1258", hash: "eee99d3a"},
				{enc: "x-mac-cyrillic", hash: "82deb27b"},
				{enc: "x-user-defined", hash: "56a8e0c5"}
			];
			for (row in expected) {
				var dec = new TextDecoder(row.enc);
				var got = dec.decode(all256);
				equals(got.length, 256);
				equals(row.enc + ":" + hashString(got), row.enc + ":" + row.hash);
			}
			// Fatal mode on an unmapped single-byte slot (iso-8859-3 0xA5 is unmapped)
			var errName = "";
			try new TextDecoder("iso-8859-3", {fatal: true}).decode(bytesOf([0xa5])) catch (e:EncodingError) errName = e.name;
			equals(errName, "TypeError");
		});

		test("matches WHATWG reference exhaustively across all 2-byte and 3-byte CJK tables", () -> {
			var sweeps:Array<{enc:String, hash:String}> = [
				{enc: "gbk", hash: "f2320d7a"},
				{enc: "gb18030", hash: "f2320d7a"},
				{enc: "big5", hash: "250eaf37"},
				{enc: "euc-jp", hash: "5a876b65"},
				{enc: "shift_jis", hash: "29b7083e"},
				{enc: "euc-kr", hash: "b3ef4f51"}
			];
			var pair = Bytes.alloc(2);
			for (row in sweeps) {
				var dec = new TextDecoder(row.enc);
				var h:Int = 0x811c9dc5;
				for (lead in 0x80...0x100) {
					pair.set(0, lead);
					for (trail in 0...0x100) {
						pair.set(1, trail);
						var s = dec.decode(pair);
						for (i in 0...s.length) h = fnvStep(h, StringTools.fastCodeAt(s, i));
						h = (h ^ 0xfe) * 16777619;
					}
				}
				equals(row.enc + ":" + StringTools.hex(h, 8).toLowerCase(), row.enc + ":" + row.hash);
			}

			// EUC-JP JIS0212 3-byte sweep
			var eucJp = new TextDecoder("euc-jp");
			var tri = Bytes.alloc(3);
			tri.set(0, 0x8f);
			var h212:Int = 0x811c9dc5;
			for (lead in 0xa1...0xff) {
				tri.set(1, lead);
				for (trail in 0xa1...0xff) {
					tri.set(2, trail);
					var s = eucJp.decode(tri);
					for (i in 0...s.length) h212 = fnvStep(h212, StringTools.fastCodeAt(s, i));
					h212 = (h212 ^ 0xfe) * 16777619;
				}
			}
			equals(StringTools.hex(h212, 8).toLowerCase(), "fda9bf0c");

			// ISO-2022-JP JIS0208 sweep
			var iso = new TextDecoder("iso-2022-jp");
			var seq = bytesOf([0x1b, 0x24, 0x42, 0, 0]);
			var hIso:Int = 0x811c9dc5;
			for (lead in 0x21...0x7f) {
				seq.set(3, lead);
				for (trail in 0x21...0x7f) {
					seq.set(4, trail);
					var s = iso.decode(seq);
					for (i in 0...s.length) hIso = fnvStep(hIso, StringTools.fastCodeAt(s, i));
					hIso = (hIso ^ 0xfe) * 16777619;
				}
			}
			equals(StringTools.hex(hIso, 8).toLowerCase(), "579de7ce");
		});

		test("decodes multi-byte edge cases and byte-by-byte streaming identically", () -> {
			var cases:Array<{enc:String, bytes:Array<Int>, expected:String}> = [
				{
					enc: "gb18030",
					bytes: [0x80, 0x81, 0x40, 0xfe, 0xfe, 0x81, 0x30, 0x81, 0x30, 0x82, 0x35, 0x8f, 0x33, 0x90, 0x30, 0x81, 0x30, 0xe3, 0x32, 0x9a, 0x35, 0x84, 0x31, 0x95, 0x33, 0x81, 0x30, 0x81, 0x41, 0x81, 0x30, 0x41, 0x81, 0x41, 0xff],
					expected: "0x20ac,0x4e02,0xe4c5,0x80,0x9fa6,0xd800,0xdc00,0xdbff,0xdfff,0xfeff,0xfffd,0x30,0x4e04,0xfffd,0x30,0x41,0x4e04,0xfffd"
				},
				{
					enc: "gbk",
					bytes: [0x80, 0x81, 0x40, 0x84, 0x31, 0xa4, 0x37, 0x81, 0x30, 0x81, 0x41, 0x81],
					expected: "0x20ac,0x4e02,0xfffd,0xfffd,0x30,0x4e04,0xfffd"
				},
				{
					enc: "big5",
					bytes: [0x88, 0x62, 0x88, 0x64, 0x88, 0xa3, 0x88, 0xa5, 0x87, 0x40, 0xa1, 0x40, 0xfe, 0xfe, 0x81, 0x41, 0x81, 0x80, 0x81],
					expected: "0xca,0x304,0xca,0x30c,0xea,0x304,0xea,0x30c,0x43f0,0x3000,0x79d4,0xfffd,0x41,0xfffd,0xfffd"
				},
				{
					enc: "euc-jp",
					bytes: [0x41, 0x8e, 0xa1, 0x8e, 0xdf, 0x8e, 0x41, 0x8f, 0xa2, 0xaf, 0x8f, 0x41, 0xa4, 0xa2, 0xa1, 0x41, 0x8f, 0xa1, 0x41, 0x8e],
					expected: "0x41,0xff61,0xff9f,0xfffd,0x41,0x2d8,0xfffd,0x41,0x3042,0xfffd,0x41,0xfffd,0x41,0xfffd"
				},
				{
					enc: "iso-2022-jp",
					bytes: [0x41, 0x1b, 0x28, 0x4a, 0x5c, 0x7e, 0x41, 0x1b, 0x28, 0x49, 0x21, 0x5f, 0x1b, 0x24, 0x42, 0x24, 0x22, 0x1b, 0x28, 0x42, 0x42, 0x1b, 0x24, 0x40, 0x1b, 0x28, 0x42, 0x1b, 0x24, 0x1b, 0x1b, 0x24],
					expected: "0x41,0xa5,0x203e,0x41,0xff61,0xff9f,0x3042,0x42,0xfffd,0xfffd,0x24,0xfffd,0xfffd,0x24"
				},
				{
					enc: "shift_jis",
					bytes: [0x41, 0x80, 0xa1, 0xdf, 0x82, 0xa0, 0xf0, 0x40, 0xf9, 0xfc, 0x81, 0x39, 0x81, 0x7f, 0xfe, 0x81],
					expected: "0x41,0x80,0xff61,0xff9f,0x3042,0xe000,0xe757,0xfffd,0x39,0xfffd,0x7f,0xfffd,0xfffd"
				},
				{
					enc: "euc-kr",
					bytes: [0x41, 0xb0, 0xa1, 0x81, 0x41, 0xc7, 0xd1, 0xb1, 0xdb, 0x81, 0x30, 0x81, 0xff, 0x81],
					expected: "0x41,0xac00,0xac02,0xd55c,0xae00,0xfffd,0x30,0xfffd,0xfffd"
				},
				{
					enc: "utf-16le",
					bytes: [0xff, 0xfe, 0x41, 0x00, 0x3d, 0xd8, 0x00, 0xde, 0x00, 0xd8, 0x42, 0x00, 0x00, 0xdc, 0x43],
					expected: "0x41,0xd83d,0xde00,0xfffd,0x42,0xfffd,0xfffd"
				},
				{
					enc: "utf-16be",
					bytes: [0xfe, 0xff, 0x00, 0x41, 0xd8, 0x3d, 0xde, 0x00, 0xd8, 0x00, 0x00, 0x42, 0xdc, 0x00, 0x43],
					expected: "0x41,0xd83d,0xde00,0xfffd,0x42,0xfffd,0xfffd"
				}
			];

			for (c in cases) {
				var dec = new TextDecoder(c.enc);
				var whole = dec.decode(bytesOf(c.bytes));
				equals(c.enc + ":whole:" + hexUnits(whole), c.enc + ":whole:" + c.expected);

				// Byte-by-byte streaming must match whole decode bit-for-bit
				var sdec = new TextDecoder(c.enc);
				var acc = new StringBuf();
				var one = Bytes.alloc(1);
				for (b in c.bytes) {
					one.set(0, b);
					acc.add(sdec.decode(one, {stream: true}));
				}
				acc.add(sdec.decode());
				equals(c.enc + ":stream:" + hexUnits(acc.toString()), c.enc + ":stream:" + c.expected);
			}

			// GB18030 pointer 7457 special exception -> U+E7C7 (0x82 0x35 0x90 0x37)
			// pointer = ((0x82-0x81)*10 + 5)*126 + (0x90-0x81) = 15*126 + 15 = 1905; *10 + 7... wait:
			// 7457 = 745 * 10 + 7; 745 = 5 * 126 + 115; 5 -> lead=0x81, second=0x35, third=0x81+115=0xf4, fourth=0x37
			var p7457 = new TextDecoder("gb18030").decode(bytesOf([0x81, 0x35, 0xf4, 0x37]));
			equals(hexUnits(p7457), "0xe7c7");
		});

		test("handles UTF-8 streaming, BOM stripping across chunks, and fatal errors", () -> {
			// BOM split 1 byte at a time after an empty chunk
			var d = new TextDecoder("utf-8");
			equals(d.decode(Bytes.alloc(0), {stream: true}), "");
			equals(d.decode(bytesOf([0xef]), {stream: true}), "");
			equals(d.decode(bytesOf([0xbb]), {stream: true}), "");
			equals(d.decode(bytesOf([0xbf, 0xef, 0xbb, 0xbf, 0x41])), "\ufeffA");

			// ignoreBOM: true keeps leading BOM
			var di = new TextDecoder("utf-8", {ignoreBOM: true});
			equals(di.decode(bytesOf([0xef, 0xbb, 0xbf, 0x41])), "\ufeffA");

			// BOM not stripped after a non-BOM character in an earlier stream chunk
			var d2 = new TextDecoder("utf-8");
			equals(d2.decode(bytesOf([0x41]), {stream: true}), "A");
			equals(d2.decode(bytesOf([0xef, 0xbb, 0xbf, 0x42])), "\ufeffB");

			// Multi-byte emoji split across 4 stream chunks
			var d3 = new TextDecoder("utf-8");
			equals(d3.decode(bytesOf([0xf0]), {stream: true}), "");
			equals(d3.decode(bytesOf([0x9f]), {stream: true}), "");
			equals(d3.decode(bytesOf([0x98]), {stream: true}), "");
			equals(d3.decode(bytesOf([0x80])), "😀");

			// Flush truncated sequence with decode()
			equals(d3.decode(bytesOf([0xc2]), {stream: true}), "");
			equals(hexUnits(d3.decode()), "0xfffd");
			// After flush, decoder is reset and strips a new BOM
			equals(d3.decode(bytesOf([0xef, 0xbb, 0xbf, 0x5a])), "Z");

			// Maximal subpart replacement: E0 9F, ED A0 80, F0 8F, F4 90
			var bad = bytesOf([0xe0, 0x9f, 0x41, 0xed, 0xa0, 0x80, 0xf0, 0x8f, 0xf4, 0x90]);
			equals(hexUnits(new TextDecoder().decode(bad)), "0xfffd,0xfffd,0x41,0xfffd,0xfffd,0xfffd,0xfffd,0xfffd,0xfffd,0xfffd");

			// Fatal mode in streaming preserves bomSeen state before failure
			var df = new TextDecoder("utf-8", {fatal: true});
			var threw = false;
			try df.decode(bytesOf([0x41, 0xff, 0x42]), {stream: true}) catch (e:EncodingError) threw = e.name == "TypeError";
			equals(threw, true);
			equals(df.decode(bytesOf([0xef, 0xbb, 0xbf, 0x43])), "C");

			// Replacement internal decoder
			var rep = TextDecoder.forEncoding(REPLACEMENT);
			equals(rep.decode(Bytes.alloc(0)), "");
			equals(hexUnits(rep.decode(bytesOf([0x41, 0x42, 0x43]))), "0xfffd");
		});

		test("TextEncoder encodes USVStrings and handles encodeInto boundaries", () -> {
			var enc = new TextEncoder();
			equals(enc.encoding, "utf-8");
			equals(enc.encode("").length, 0);
			// Lone high surrogate, valid pair, lone low surrogate
			var s = "A" + String.fromCharCode(0xd800) + "😀" + String.fromCharCode(0xdc00) + "é";
			var b = enc.encode(s);
			equals(new TextDecoder("utf-8", {fatal: true}).decode(b), "A\ufffd😀\ufffdé");

			// encodeInto stops cleanly before a 4-byte surrogate pair when only 3 bytes remain
			var buf = Bytes.alloc(6);
			var r1 = enc.encodeInto("A😀Z", buf, 1, 4);
			equals(r1.read, 1);
			equals(r1.written, 1);
			equals(buf.get(1), 0x41);

			// Exact fit for A + emoji (1 + 4 = 5 bytes, 3 UTF-16 code units)
			var r2 = enc.encodeInto("A😀Z", buf, 1, 5);
			equals(r2.read, 3);
			equals(r2.written, 5);
			equals(new TextDecoder().decodeRange(buf, 1, 5), "A😀");
		});

		test("JS WebGlobals TextEncoder and TextDecoder support legacy encodings, streaming, and WebIDL checks", () -> {
			helder.js.Seed.libInit();
			helder.js.Seed.libInstallAll();
			helder.js.eval.Eval.install();
			var res:Dynamic = helder.js.eval.Eval.run('(() => {
				const out = [];
				const d1 = new TextDecoder("shift_jis");
				out.push(d1.encoding);
				out.push(d1.decode(new Uint8Array([0x82, 0xa0])));

				const d2 = new TextDecoder("utf-8");
				out.push(d2.decode(new Uint8Array([0xf0, 0x9f]), {stream: true}) + d2.decode(new Uint8Array([0x98, 0x80])));

				// Detached ArrayBuffer returns empty string and flushes pending stream
				const d3 = new TextDecoder("utf-8");
				d3.decode(new Uint8Array([0xc2]), {stream: true});
				const ab = new ArrayBuffer(2);
				ab.transfer();
				out.push(d3.decode(ab).charCodeAt(0).toString(16));

				// replacement label throws RangeError
				let err1 = "";
				try { new TextDecoder("iso-2022-kr"); } catch (e) { err1 = e.name; }
				out.push(err1);

				// invalid options throws TypeError
				let err2 = "";
				try { new TextDecoder("utf-8", 123); } catch (e) { err2 = e.name; }
				out.push(err2);

				// DataView slice decoding
				const raw = new Uint8Array([0x00, 0x80, 0x00]).buffer;
				out.push(new TextDecoder("windows-1252").decode(new DataView(raw, 1, 1)));

				return out.join("|");
			})()');
			equals(helder.js.Seed.text(res), "shift_jis|あ|😀|fffd|RangeError|TypeError|€");
		});

		test("LegacyEncoder encodes all WHATWG legacy encodings, HTML fallback, queries, and forms", () -> {
			// Canonical names (§4.2)
			equals(Encodings.canonicalName(UTF_8), "UTF-8");
			equals(Encodings.canonicalName(ISO_2022_JP), "ISO-2022-JP");
			equals(Encodings.canonicalName(GBK), "GBK");
			equals(Encodings.canonicalName(GB18030), "gb18030");
			equals(Encodings.canonicalName(BIG5), "Big5");
			equals(Encodings.canonicalName(SHIFT_JIS), "Shift_JIS");
			equals(Encodings.canonicalName(WINDOWS_1252), "windows-1252");

			// Single-byte + HTML error fallback
			equals(LegacyEncoder.encode("A€😀", "windows-1252").toHex().toLowerCase(), "418026233132383531323b");

			// GBK vs GB18030
			equals(LegacyEncoder.encode("€", "gbk").toHex().toLowerCase(), "80");
			equals(LegacyEncoder.encode("€", "gb18030").toHex().toLowerCase(), "a2e3");
			equals(LegacyEncoder.encode("😀", "gb18030").toHex().toLowerCase(), "9439fc36");
			equals(LegacyEncoder.encode("😀", "gbk").toString(), "&#128512;");

			// Big5 (including duplicate-pointer preference + Hong Kong exclusions)
			equals(LegacyEncoder.encode("中", "big5").toHex().toLowerCase(), "a4a4");

			// EUC-JP, Shift_JIS, ISO-2022-JP, EUC-KR
			equals(LegacyEncoder.encode("あ", "euc-jp").toHex().toLowerCase(), "a4a2");
			equals(LegacyEncoder.encode("あ", "shift_jis").toHex().toLowerCase(), "82a0");
			equals(LegacyEncoder.encode("★星★", "iso-2022-jp").toHex().toLowerCase(), "1b2442217a4031217a1b2842");
			equals(LegacyEncoder.encode("한", "euc-kr").toHex().toLowerCase(), "c7d1");

			// x-user-defined: ASCII direct, non-ASCII HTML fallback
			equals(LegacyEncoder.encode("A☺", "x-user-defined").toString(), "A&#9786;");

			// Query & form encoding
			equals(LegacyEncoder.encodeQuery("q=あ", "shift_jis", true), "q=%82%A0");
			equals(LegacyEncoder.encodeForm("a b+€", "windows-1252"), "a+b%2B%80");
		});

		test("SIMD/SWAR UTF-8 and single-byte ASCII fast paths handle all lane alignments and boundaries", () -> {
			var dec = new TextDecoder("utf-8");
			// Pure ASCII lengths 0..40 (covering 1..16, 17..32, 33..40) + embedded NUL at every lane 0..16
			for (len in 0...41) {
				var b = Bytes.alloc(len);
				for (i in 0...len) b.set(i, 65 + (i % 26));
				var s = dec.decode(b);
				equals(s.length, len);
				if (len > 0) equals(StringTools.fastCodeAt(s, len - 1), 65 + ((len - 1) % 26));
			}
			// Embedded NUL preserved at every lane 0..16
			for (lane in 0...17) {
				var b = Bytes.alloc(32);
				for (i in 0...32) b.set(i, 97);
				b.set(lane, 0);
				var s = dec.decode(b);
				equals(s.length, 32);
				equals(StringTools.fastCodeAt(s, lane), 0);
			}
			// Non-ASCII UTF-8 (2-byte, 3-byte, 4-byte, invalid 0xFF) at every lane 0..17, with unaligned offsets 0..7
			var samples = [
				{bytes: [0xC3, 0xA9], expected: "é"},
				{bytes: [0xE3, 0x81, 0x82], expected: "あ"},
				{bytes: [0xF0, 0x9F, 0x98, 0x80], expected: "😀"},
				{bytes: [0xFF], expected: "\u{FFFD}"}
			];
			for (off in 0...8) {
				for (lane in 0...18) {
					for (sample in samples) {
						var tail = 19;
						var total = off + lane + sample.bytes.length + tail;
						var b = Bytes.alloc(total);
						for (i in 0...total) b.set(i, 97); // 'a'
						for (k in 0...sample.bytes.length) b.set(off + lane + k, sample.bytes[k]);
						var got = dec.decodeRange(b, off, lane + sample.bytes.length + tail, false);
						var exp = StringTools.lpad("", "a", lane) + sample.expected + StringTools.lpad("", "a", tail);
						equals(got, exp);
					}
				}
			}
			// BOM + pure ASCII of lengths 0..35
			for (len in 0...36) {
				var b = Bytes.alloc(3 + len);
				b.set(0, 0xEF);
				b.set(1, 0xBB);
				b.set(2, 0xBF);
				for (i in 0...len) b.set(3 + i, 48 + (i % 10));
				equals(dec.decode(b).length, len);
			}
			// Single-byte windows-1252 with 0x80 (€) at every lane 0..17
			var w1252 = new TextDecoder("windows-1252");
			for (lane in 0...18) {
				var b = Bytes.alloc(36);
				for (i in 0...36) b.set(i, 98); // 'b'
				b.set(lane, 0x80);
				var got = w1252.decode(b);
				equals(got, StringTools.lpad("", "b", lane) + "€" + StringTools.lpad("", "b", 35 - lane));
			}
		});
	});
}
