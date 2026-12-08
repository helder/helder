package helder.web.encoding;

// WHATWG Encoding Standard §4.2: the 40 canonical encodings and all 228 official
// labels (ASCII whitespace-trimmed, ASCII case-insensitive).
enum abstract Encoding(Int) to Int {
	// Single-byte encodings (0..26 match Tables.SINGLE_OFFSETS directly)
	var IBM866 = 0;
	var ISO_8859_2 = 1;
	var ISO_8859_3 = 2;
	var ISO_8859_4 = 3;
	var ISO_8859_5 = 4;
	var ISO_8859_6 = 5;
	var ISO_8859_7 = 6;
	var ISO_8859_8 = 7;
	var ISO_8859_10 = 8;
	var ISO_8859_13 = 9;
	var ISO_8859_14 = 10;
	var ISO_8859_15 = 11;
	var ISO_8859_16 = 12;
	var KOI8_R = 13;
	var KOI8_U = 14;
	var MACINTOSH = 15;
	var WINDOWS_874 = 16;
	var WINDOWS_1250 = 17;
	var WINDOWS_1251 = 18;
	var WINDOWS_1252 = 19;
	var WINDOWS_1253 = 20;
	var WINDOWS_1254 = 21;
	var WINDOWS_1255 = 22;
	var WINDOWS_1256 = 23;
	var WINDOWS_1257 = 24;
	var WINDOWS_1258 = 25;
	var X_MAC_CYRILLIC = 26;
	// Shares the iso-8859-8 index table (7)
	var ISO_8859_8_I = 27;

	// UTF-8, multi-byte, and miscellaneous encodings
	var UTF_8 = 28;
	var GBK = 29;
	var GB18030 = 30;
	var BIG5 = 31;
	var EUC_JP = 32;
	var ISO_2022_JP = 33;
	var SHIFT_JIS = 34;
	var EUC_KR = 35;
	var REPLACEMENT = 36;
	var UTF_16BE = 37;
	var UTF_16LE = 38;
	var X_USER_DEFINED = 39;
}

class Encodings {
	// Packed table of all 40 canonical encodings in Encoding enum order (0..39).
	// Each line is "canonicalName|label1,label2,..." (canonicalName is also a valid label).
	static final SPEC =
		"ibm866|866,cp866,csibm866\n" +
		"iso-8859-2|csisolatin2,iso-ir-101,iso8859-2,iso88592,iso_8859-2,iso_8859-2:1987,l2,latin2\n" +
		"iso-8859-3|csisolatin3,iso-ir-109,iso8859-3,iso88593,iso_8859-3,iso_8859-3:1988,l3,latin3\n" +
		"iso-8859-4|csisolatin4,iso-ir-110,iso8859-4,iso88594,iso_8859-4,iso_8859-4:1988,l4,latin4\n" +
		"iso-8859-5|csisolatincyrillic,cyrillic,iso-ir-144,iso8859-5,iso88595,iso_8859-5,iso_8859-5:1988\n" +
		"iso-8859-6|arabic,asmo-708,csiso88596e,csiso88596i,csisolatinarabic,ecma-114,iso-8859-6-e,iso-8859-6-i,iso-ir-127,iso8859-6,iso88596,iso_8859-6,iso_8859-6:1987\n" +
		"iso-8859-7|csisolatingreek,ecma-118,elot_928,greek,greek8,iso-ir-126,iso8859-7,iso88597,iso_8859-7,iso_8859-7:1987,sun_eu_greek\n" +
		"iso-8859-8|csiso88598e,csisolatinhebrew,hebrew,iso-8859-8-e,iso-ir-138,iso8859-8,iso88598,iso_8859-8,iso_8859-8:1988,visual\n" +
		"iso-8859-10|csisolatin6,iso-ir-157,iso8859-10,iso885910,l6,latin6\n" +
		"iso-8859-13|iso8859-13,iso885913\n" +
		"iso-8859-14|iso8859-14,iso885914\n" +
		"iso-8859-15|csisolatin9,iso8859-15,iso885915,iso_8859-15,l9\n" +
		"iso-8859-16|\n" +
		"koi8-r|cskoi8r,koi,koi8,koi8_r\n" +
		"koi8-u|koi8-ru\n" +
		"macintosh|csmacintosh,mac,x-mac-roman\n" +
		"windows-874|dos-874,iso-8859-11,iso8859-11,iso885911,tis-620\n" +
		"windows-1250|cp1250,x-cp1250\n" +
		"windows-1251|cp1251,x-cp1251\n" +
		"windows-1252|ansi_x3.4-1968,ascii,cp1252,cp819,csisolatin1,ibm819,iso-8859-1,iso-ir-100,iso8859-1,iso88591,iso_8859-1,iso_8859-1:1987,l1,latin1,us-ascii,x-cp1252\n" +
		"windows-1253|cp1253,x-cp1253\n" +
		"windows-1254|cp1254,csisolatin5,iso-8859-9,iso-ir-148,iso8859-9,iso88599,iso_8859-9,iso_8859-9:1989,l5,latin5,x-cp1254\n" +
		"windows-1255|cp1255,x-cp1255\n" +
		"windows-1256|cp1256,x-cp1256\n" +
		"windows-1257|cp1257,x-cp1257\n" +
		"windows-1258|cp1258,x-cp1258\n" +
		"x-mac-cyrillic|x-mac-ukrainian\n" +
		"iso-8859-8-i|csiso88598i,logical\n" +
		"utf-8|unicode-1-1-utf-8,unicode11utf8,unicode20utf8,utf8,x-unicode20utf8\n" +
		"gbk|chinese,csgb2312,csiso58gb231280,gb2312,gb_2312,gb_2312-80,iso-ir-58,x-gbk\n" +
		"gb18030|\n" +
		"big5|big5-hkscs,cn-big5,csbig5,x-x-big5\n" +
		"euc-jp|cseucpkdfmtjapanese,x-euc-jp\n" +
		"iso-2022-jp|csiso2022jp\n" +
		"shift_jis|csshiftjis,ms932,ms_kanji,shift-jis,sjis,windows-31j,x-sjis\n" +
		"euc-kr|cseuckr,csksc56011987,iso-ir-149,korean,ks_c_5601-1987,ks_c_5601-1989,ksc5601,ksc_5601,windows-949\n" +
		"replacement|csiso2022kr,hz-gb-2312,iso-2022-cn,iso-2022-cn-ext,iso-2022-kr\n" +
		"utf-16be|unicodefffe\n" +
		"utf-16le|csunicode,iso-10646-ucs-2,ucs-2,unicode,unicodefeff,utf-16\n" +
		"x-user-defined|";

	static var names:Null<Array<String>> = null;
	static var labels:Null<Map<String, Encoding>> = null;

	static function init():Void {
		if (names != null) return;
		var ns:Array<String> = [];
		var map = new Map<String, Encoding>();
		var lines = SPEC.split("\n");
		for (i in 0...lines.length) {
			var enc:Encoding = cast i;
			var line = lines[i];
			var bar = line.indexOf("|");
			var canonical = line.substr(0, bar);
			ns.push(canonical);
			map.set(canonical, enc);
			if (bar + 1 < line.length) {
				for (lbl in line.substr(bar + 1).split(",")) {
					if (lbl.length > 0) map.set(lbl, enc);
				}
			}
		}
		names = ns;
		labels = map;
	}

	// ASCII-lowercased canonical encoding name (TextDecoder.prototype.encoding).
	public static function name(enc:Encoding):String {
		if (enc == UTF_8) return "utf-8";
		init();
		var ns = names;
		return ns != null ? ns[(enc : Int)] : "utf-8";
	}

	// WHATWG Encoding Standard §4.2 canonical encoding name with standard casing
	// (used by document.characterSet and form submission _charset_).
	public static function canonicalName(enc:Encoding):String {
		return switch enc {
			case UTF_8: "UTF-8";
			case IBM866: "IBM866";
			case ISO_8859_2: "ISO-8859-2";
			case ISO_8859_3: "ISO-8859-3";
			case ISO_8859_4: "ISO-8859-4";
			case ISO_8859_5: "ISO-8859-5";
			case ISO_8859_6: "ISO-8859-6";
			case ISO_8859_7: "ISO-8859-7";
			case ISO_8859_8: "ISO-8859-8";
			case ISO_8859_8_I: "ISO-8859-8-I";
			case ISO_8859_10: "ISO-8859-10";
			case ISO_8859_13: "ISO-8859-13";
			case ISO_8859_14: "ISO-8859-14";
			case ISO_8859_15: "ISO-8859-15";
			case ISO_8859_16: "ISO-8859-16";
			case KOI8_R: "KOI8-R";
			case KOI8_U: "KOI8-U";
			case GBK: "GBK";
			case GB18030: "gb18030";
			case BIG5: "Big5";
			case EUC_JP: "EUC-JP";
			case ISO_2022_JP: "ISO-2022-JP";
			case SHIFT_JIS: "Shift_JIS";
			case EUC_KR: "EUC-KR";
			case UTF_16BE: "UTF-16BE";
			case UTF_16LE: "UTF-16LE";
			case _: name(enc);
		};
	}

	public static inline function isSingleByte(enc:Encoding):Bool
		return (enc : Int) <= 27;

	public static inline function singleByteTableIndex(enc:Encoding):Int
		return enc == ISO_8859_8_I ? 7 : (enc : Int);

	public static inline function isUtf(enc:Encoding):Bool
		return enc == UTF_8 || enc == UTF_16BE || enc == UTF_16LE;

	// WHATWG Encoding Standard §4.3: get an output encoding.
	public static inline function outputEncoding(enc:Encoding):Encoding
		return (enc == REPLACEMENT || enc == UTF_16BE || enc == UTF_16LE) ? UTF_8 : enc;

	static inline function isAsciiWhitespace(c:Int):Bool
		return c == 0x09 || c == 0x0a || c == 0x0c || c == 0x0d || c == 0x20;

	static function normalizeLabel(label:String):String {
		var lo = 0, hi = label.length;
		while (lo < hi && isAsciiWhitespace(StringTools.fastCodeAt(label, lo))) lo++;
		while (hi > lo && isAsciiWhitespace(StringTools.fastCodeAt(label, hi - 1))) hi--;
		var out = new StringBuf();
		for (i in lo...hi) {
			var c = StringTools.fastCodeAt(label, i);
			out.addChar(c >= 0x41 && c <= 0x5a ? c + 32 : c);
		}
		return out.toString();
	}

	// WHATWG Encoding Standard §4.2: get an encoding from a label.
	// Returns null on failure.
	public static function fromLabel(label:String):Null<Encoding> {
		var norm = normalizeLabel(label);
		if (norm == "utf-8" || norm == "utf8") return UTF_8;
		init();
		var map = labels;
		return map != null ? map.get(norm) : null;
	}
}
