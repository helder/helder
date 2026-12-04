package helder.js;

import helder.js.Values;
import helder.js.Dates.JsDate;
import helder.js.Lib.*;

private class JsNumberFormat extends JsObject {
	public var locale:String;
	public var style:String;
	public var currency:Null<String>;
	public var currencyDisplay:String;
	public var unit:Null<String>;
	public var unitDisplay:String;
	public var minimumIntegerDigits:Int;
	public var minimumFractionDigits:Int;
	public var maximumFractionDigits:Int;
	public var useGrouping:Dynamic;
	public var notation:String;
	public var compactDisplay:String;
	public var signDisplay:String;
	public var boundFormat:Null<JsFunction> = null;

	public function new(proto:JsObject) super(proto);
}

private class JsDateTimeFormat extends JsObject {
	public var locale:String;
	public var timeZone:String;
	public var timeZoneOffset:Null<Int>; // minutes east of UTC, null = local system/screen zone
	public var dateStyle:Null<String>;
	public var timeStyle:Null<String>;
	public var weekday:Null<String>;
	public var era:Null<String>;
	public var year:Null<String>;
	public var month:Null<String>;
	public var day:Null<String>;
	public var hour:Null<String>;
	public var minute:Null<String>;
	public var second:Null<String>;
	public var fractionalSecondDigits:Null<Int>;
	public var timeZoneName:Null<String>;
	public var hour12:Null<Bool>;
	public var hourCycle:Null<String>;
	public var boundFormat:Null<JsFunction> = null;

	public function new(proto:JsObject) super(proto);
}

private class JsRelativeTimeFormat extends JsObject {
	public var locale:String;
	public var numeric:String;
	public var style:String;

	public function new(proto:JsObject) super(proto);
}

private class JsCollator extends JsObject {
	public var locale:String;
	public var usage:String;
	public var sensitivity:String;
	public var ignorePunctuation:Bool;
	public var numeric:Bool;
	public var caseFirst:String;
	public var boundCompare:Null<JsFunction> = null;

	public function new(proto:JsObject) super(proto);
}

private class JsPluralRules extends JsObject {
	public var locale:String;
	public var type:String;
	public var minimumIntegerDigits:Int;
	public var minimumFractionDigits:Int;
	public var maximumFractionDigits:Int;

	public function new(proto:JsObject) super(proto);
}

private class JsListFormat extends JsObject {
	public var locale:String;
	public var type:String;
	public var style:String;

	public function new(proto:JsObject) super(proto);
}

private class JsSegmenter extends JsObject {
	public var locale:String;
	public var granularity:String;

	public function new(proto:JsObject) super(proto);
}

private typedef SegmentItem = {
	final segment:String;
	final index:Int;
	final isWordLike:Null<Bool>;
}

private class JsSegments extends JsObject {
	public var input:String;
	public var granularity:String;
	public var items:Array<SegmentItem>;

	public function new(proto:JsObject, input:String, granularity:String, items:Array<SegmentItem>) {
		super(proto);
		this.input = input;
		this.granularity = granularity;
		this.items = items;
	}
}

private class JsSegmentIterator extends JsObject {
	public var segments:JsSegments;
	public var pos:Int = 0;

	public function new(proto:JsObject, segments:JsSegments) {
		super(proto);
		this.segments = segments;
	}
}

private class JsLocale extends JsObject {
	public var language:String;
	public var script:Null<String>;
	public var region:Null<String>;
	public var variants:Array<String>;
	public var calendar:Null<String>;
	public var caseFirst:Null<String>;
	public var collation:Null<String>;
	public var hourCycle:Null<String>;
	public var numberingSystem:Null<String>;
	public var numeric:Bool;
	public var otherExtensions:String;

	public function new(proto:JsObject) super(proto);

	public function baseName():String {
		var parts = [language];
		if (script != null) parts.push(script);
		if (region != null) parts.push(region);
		for (v in variants) parts.push(v);
		return parts.join("-");
	}

	public function toTag():String {
		var s = baseName();
		var uParts:Array<String> = [];
		if (calendar != null) { uParts.push("ca"); uParts.push(calendar); }
		if (collation != null) { uParts.push("co"); uParts.push(collation); }
		if (hourCycle != null) { uParts.push("hc"); uParts.push(hourCycle); }
		if (caseFirst != null) { uParts.push("kf"); uParts.push(caseFirst); }
		if (numeric) { uParts.push("kn"); }
		if (numberingSystem != null) { uParts.push("nu"); uParts.push(numberingSystem); }
		if (uParts.length > 0) s += "-u-" + uParts.join("-");
		if (otherExtensions != "") s += otherExtensions;
		return s;
	}
}

// ECMA-402 Internationalization API (Intl).
@:access(helder.js.Builtins)
@:access(helder.js.Dates)
class Intl {
	static var numberFormatProto:JsObject;
	static var dateTimeFormatProto:JsObject;
	static var relativeTimeFormatProto:JsObject;
	static var collatorProto:JsObject;
	static var pluralRulesProto:JsObject;
	static var listFormatProto:JsObject;
	static var segmenterProto:JsObject;
	static var segmentsProto:JsObject;
	static var segmentIteratorProto:JsObject;
	static var localeProto:JsObject;

	public static function setup():Void {
		var intl = new JsObject(Builtins.ObjectProto);
		intl.setOwn(Symbols.toStringTag, "Intl", Attr.HIDDEN | Attr.READONLY);

		Builtins.method(intl, "getCanonicalLocales", 1, (_, a, _) -> array(canonicalizeLocaleList(arg(a, 0))));
		Builtins.method(intl, "supportedValuesOf", 1, (_, a, _) -> supportedValuesOf(Seed.text(arg(a, 0))));

		setupNumberFormat(intl);
		setupDateTimeFormat(intl);
		setupRelativeTimeFormat(intl);
		setupCollator(intl);
		setupPluralRules(intl);
		setupListFormat(intl);
		setupSegmenter(intl);
		setupLocale(intl);

		Builtins.globals.set("Intl", intl);
	}

	static function subConstructor(intl:JsObject, name:String, arity:Int, proto:JsObject, fn:(Dynamic, Array<Dynamic>, Dynamic) -> Dynamic):JsFunction {
		var c = Builtins.native(name, arity, fn, true);
		c.setOwn("prototype", proto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		proto.setOwn("constructor", c, Attr.HIDDEN);
		proto.setOwn(Symbols.toStringTag, "Intl." + name, Attr.HIDDEN | Attr.READONLY);
		intl.setOwn(name, c, Attr.HIDDEN);
		return c;
	}

	static function addSupportedLocalesOf(ctor:JsFunction):Void {
		Builtins.method(ctor, "supportedLocalesOf", 1, (_, a, _) -> {
			var locales = canonicalizeLocaleList(arg(a, 0));
			var opts = optObject(arg(a, 1));
			if (opts != null) optString(opts, "localeMatcher", ["lookup", "best fit"], "best fit");
			return array(locales);
		});
	}

	// =========================================================================
	// Locale & option helpers
	// =========================================================================

	static function optObject(v:Dynamic):Null<JsObject> {
		if (same(v, undef())) return null;
		if (v == null) return error("TypeError", "Cannot convert undefined or null to object");
		if (!isObject(v)) return error("TypeError", "Options must be an object");
		return v;
	}

	static function optString(opts:Null<JsObject>, key:String, allowed:Null<Array<String>>, fallback:Null<String>):Null<String> {
		if (opts == null) return fallback;
		var v = get(opts, key);
		if (same(v, undef())) return fallback;
		var s = Seed.text(v);
		if (allowed != null && !allowed.contains(s))
			return error("RangeError", 'Value $s out of range for option $key');
		return s;
	}

	static function optBool(opts:Null<JsObject>, key:String, fallback:Null<Bool>):Null<Bool> {
		if (opts == null) return fallback;
		var v = get(opts, key);
		if (same(v, undef())) return fallback;
		return Seed.truth(v);
	}

	static function optIntRange(opts:Null<JsObject>, key:String, min:Int, max:Int, fallback:Null<Int>):Null<Int> {
		if (opts == null) return fallback;
		var v = get(opts, key);
		if (same(v, undef())) return fallback;
		var n = Seed.numeric(v);
		if (Math.isNaN(n) || n < min || n > max)
			return error("RangeError", 'Value $n out of range for option $key ($min..$max)');
		return Math.floor(n);
	}

	static function isAsciiAlpha(c:Int):Bool return (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
	static function isAsciiDigit(c:Int):Bool return c >= 48 && c <= 57;
	static function isAsciiAlnum(c:Int):Bool return isAsciiAlpha(c) || isAsciiDigit(c);

	static function allAlpha(s:String):Bool {
		if (s.length == 0) return false;
		for (i in 0...s.length) if (!isAsciiAlpha(StringTools.fastCodeAt(s, i))) return false;
		return true;
	}

	static function allDigit(s:String):Bool {
		if (s.length == 0) return false;
		for (i in 0...s.length) if (!isAsciiDigit(StringTools.fastCodeAt(s, i))) return false;
		return true;
	}

	static function allAlnum(s:String):Bool {
		if (s.length == 0) return false;
		for (i in 0...s.length) if (!isAsciiAlnum(StringTools.fastCodeAt(s, i))) return false;
		return true;
	}

	static function titleCase(s:String):String {
		if (s.length == 0) return s;
		return s.charAt(0).toUpperCase() + s.substr(1).toLowerCase();
	}

	static final deprecatedLanguages:Map<String, String> = [
		"iw" => "he", "in" => "id", "ji" => "yi", "jw" => "jv", "mo" => "ro"
	];

	static function canonicalizeTag(tag:String):String {
		if (tag.length == 0) return error("RangeError", "Invalid language tag: " + tag);
		var parts = tag.split("-");
		if (parts.length == 0) return error("RangeError", "Invalid language tag: " + tag);
		for (p in parts) if (p.length == 0 || !allAlnum(p)) return error("RangeError", "Invalid language tag: " + tag);

		var lang = parts[0].toLowerCase();
		if (!allAlpha(lang) || (lang.length != 2 && lang.length != 3 && (lang.length < 5 || lang.length > 8)))
			return error("RangeError", "Invalid language tag: " + tag);
		if (deprecatedLanguages.exists(lang)) lang = deprecatedLanguages.get(lang);

		var out = [lang];
		var idx = 1;
		// Optional script (4 alpha)
		if (idx < parts.length && parts[idx].length == 4 && allAlpha(parts[idx])) {
			out.push(titleCase(parts[idx]));
			idx++;
		}
		// Optional region (2 alpha or 3 digit)
		if (idx < parts.length && ((parts[idx].length == 2 && allAlpha(parts[idx])) || (parts[idx].length == 3 && allDigit(parts[idx])))) {
			out.push(parts[idx].toUpperCase());
			idx++;
		}
		// Variants (5-8 alnum, or 4 alnum starting with digit)
		var seenVariants:Array<String> = [];
		while (idx < parts.length) {
			var p = parts[idx].toLowerCase();
			if (p.length >= 5 && p.length <= 8 || (p.length == 4 && isAsciiDigit(StringTools.fastCodeAt(p, 0)))) {
				if (seenVariants.contains(p)) return error("RangeError", "Duplicate variant subtag: " + p);
				seenVariants.push(p);
				out.push(p);
				idx++;
			} else break;
		}
		// Extensions & private use
		var seenSingletons:Array<String> = [];
		while (idx < parts.length) {
			var s = parts[idx].toLowerCase();
			if (s.length != 1) return error("RangeError", "Invalid language tag: " + tag);
			if (s == "x") {
				out.push("x");
				idx++;
				if (idx >= parts.length) return error("RangeError", "Invalid language tag: " + tag);
				while (idx < parts.length) {
					out.push(parts[idx].toLowerCase());
					idx++;
				}
				break;
			}
			if (seenSingletons.contains(s)) return error("RangeError", "Duplicate extension singleton: " + s);
			seenSingletons.push(s);
			out.push(s);
			idx++;
			var extCount = 0;
			while (idx < parts.length && parts[idx].length > 1) {
				if (parts[idx].length > 8) return error("RangeError", "Invalid language tag: " + tag);
				out.push(parts[idx].toLowerCase());
				idx++;
				extCount++;
			}
			if (extCount == 0) return error("RangeError", "Invalid language tag: " + tag);
		}
		return out.join("-");
	}

	static function canonicalizeLocaleList(locales:Dynamic):Array<String> {
		if (same(locales, undef())) return [];
		if (Std.isOfType(locales, String)) return [canonicalizeTag(locales)];
		if (Std.isOfType(locales, JsLocale)) return [(locales : JsLocale).toTag()];
		if (locales == null) return error("TypeError", "Cannot convert undefined or null to object");
		if (!isObject(locales)) return [];
		var len = Std.int(Arrays.lengthOf(locales));
		var seen:Array<String> = [];
		for (i in 0...len) {
			if (!has(locales, i)) continue;
			var kVal:Dynamic = get(locales, i);
			var tag = if (Std.isOfType(kVal, JsLocale)) {
				(cast kVal : JsLocale).toTag();
			} else if (Std.isOfType(kVal, String)) {
				canonicalizeTag(cast kVal);
			} else {
				return error("TypeError", "Language ID should be string or object");
			};
			if (!seen.contains(tag)) seen.push(tag);
		}
		return seen;
	}

	static function resolveLocale(locales:Dynamic):String {
		var list = canonicalizeLocaleList(locales);
		if (list.length == 0) return "en-US";
		// Strip extensions for resolved locale name unless simple
		var first = list[0];
		var uIdx = first.indexOf("-u-");
		return uIdx > 0 ? first.substr(0, uIdx) : first;
	}

	static function primaryLanguage(locale:String):String {
		var i = locale.indexOf("-");
		return i > 0 ? locale.substr(0, i).toLowerCase() : locale.toLowerCase();
	}

	// =========================================================================
	// Intl.supportedValuesOf
	// =========================================================================

	static function supportedValuesOf(key:String):JsArray {
		return switch key {
			case "calendar": array(["gregory", "iso8601"]);
			case "collation": array(["default", "emoji", "eor", "search", "standard"]);
			case "currency": array(["AUD", "BRL", "CAD", "CHF", "CNY", "DKK", "EUR", "GBP", "HKD", "INR", "JPY", "KRW", "MXN", "NOK", "NZD", "PLN", "RUB", "SEK", "SGD", "TRY", "USD", "ZAR"]);
			case "numberingSystem": array(["latn"]);
			case "timeZone": array(supportedTimeZoneNames());
			case "unit": array([
				"acre", "bit", "byte", "celsius", "centimeter", "day", "degree", "fahrenheit",
				"fluid-ounce", "foot", "gallon", "gigabit", "gigabyte", "gram", "hectare", "hour",
				"inch", "kilobit", "kilobyte", "kilogram", "kilometer", "liter", "megabit", "megabyte",
				"meter", "microsecond", "mile", "mile-scandinavian", "milliliter", "millimeter",
				"millisecond", "minute", "month", "nanosecond", "ounce", "percent", "petabyte",
				"pound", "second", "stone", "terabit", "terabyte", "week", "yard", "year"
			]);
			case _: error("RangeError", 'Invalid key : $key');
		};
	}

	// =========================================================================
	// Intl.NumberFormat
	// =========================================================================

	static final currencySymbols:Map<String, String> = [
		"USD" => "$", "EUR" => "€", "GBP" => "£", "JPY" => "¥", "CNY" => "CN¥",
		"KRW" => "₩", "INR" => "₹", "CAD" => "CA$", "AUD" => "A$", "NZD" => "NZ$",
		"HKD" => "HK$", "SGD" => "S$", "BRL" => "R$", "MXN" => "MX$", "CHF" => "CHF",
		"SEK" => "SEK", "NOK" => "NOK", "DKK" => "DKK", "PLN" => "PLN", "RUB" => "RUB",
		"TRY" => "TRY", "ZAR" => "ZAR"
	];

	static final narrowCurrencySymbols:Map<String, String> = [
		"USD" => "$", "EUR" => "€", "GBP" => "£", "JPY" => "¥", "CNY" => "¥",
		"KRW" => "₩", "INR" => "₹", "CAD" => "$", "AUD" => "$", "NZD" => "$",
		"HKD" => "$", "SGD" => "$", "BRL" => "R$", "MXN" => "$"
	];

	static final zeroDecimalCurrencies = ["JPY", "KRW", "VND", "CLP", "ISK", "TWD", "HUF"];
	static final threeDecimalCurrencies = ["BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND"];

	static final unitShort:Map<String, String> = [
		"byte" => "byte", "kilobyte" => "kB", "megabyte" => "MB", "gigabyte" => "GB", "terabyte" => "TB", "petabyte" => "PB",
		"bit" => "bit", "kilobit" => "kb", "megabit" => "Mb", "gigabit" => "Gb", "terabit" => "Tb",
		"nanosecond" => "ns", "microsecond" => "μs", "millisecond" => "ms", "second" => "sec",
		"minute" => "min", "hour" => "hr", "day" => "day", "week" => "wk", "month" => "mth", "year" => "yr",
		"millimeter" => "mm", "centimeter" => "cm", "meter" => "m", "kilometer" => "km",
		"inch" => "in", "foot" => "ft", "yard" => "yd", "mile" => "mi",
		"gram" => "g", "kilogram" => "kg", "ounce" => "oz", "pound" => "lb", "stone" => "st",
		"celsius" => "°C", "fahrenheit" => "°F", "degree" => "°",
		"milliliter" => "mL", "liter" => "L", "gallon" => "gal", "fluid-ounce" => "fl oz",
		"acre" => "ac", "hectare" => "ha", "percent" => "%"
	];

	static final unitNarrow:Map<String, String> = [
		"byte" => "B", "kilobyte" => "kB", "megabyte" => "MB", "gigabyte" => "GB", "terabyte" => "TB", "petabyte" => "PB",
		"bit" => "bit", "kilobit" => "kb", "megabit" => "Mb", "gigabit" => "Gb", "terabit" => "Tb",
		"nanosecond" => "ns", "microsecond" => "μs", "millisecond" => "ms", "second" => "s",
		"minute" => "m", "hour" => "h", "day" => "d", "week" => "w", "month" => "m", "year" => "y",
		"millimeter" => "mm", "centimeter" => "cm", "meter" => "m", "kilometer" => "km",
		"inch" => "″", "foot" => "′", "yard" => "yd", "mile" => "mi",
		"gram" => "g", "kilogram" => "kg", "ounce" => "oz", "pound" => "lb", "stone" => "st",
		"celsius" => "°C", "fahrenheit" => "°F", "degree" => "°",
		"milliliter" => "mL", "liter" => "L", "gallon" => "gal", "fluid-ounce" => "fl oz",
		"acre" => "ac", "hectare" => "ha", "percent" => "%"
	];

	static function setupNumberFormat(intl:JsObject):Void {
		var p = numberFormatProto = new JsObject(Builtins.ObjectProto);
		var ctor = subConstructor(intl, "NumberFormat", 0, p, (_, a, nt) -> {
			var proto = same(nt, undef()) ? p : protoFrom(nt, p);
			return createNumberFormat(proto, arg(a, 0), arg(a, 1));
		});
		addSupportedLocalesOf(ctor);

		inline function nf(t:Dynamic):JsNumberFormat {
			if (!Std.isOfType(t, JsNumberFormat)) error("TypeError", "Method Intl.NumberFormat called on incompatible receiver");
			return t;
		}

		Builtins.getter(p, "format", t -> {
			var f = nf(t);
			if (f.boundFormat == null)
				f.boundFormat = Builtins.native("", 1, (_, a, _) -> formatNumber(f, Seed.numeric(arg(a, 0))));
			return f.boundFormat;
		});
		Builtins.method(p, "formatToParts", 1, (t, a, _) -> formatNumberToParts(nf(t), Seed.numeric(arg(a, 0))));
		Builtins.method(p, "resolvedOptions", 0, (t, _, _) -> {
			var f = nf(t);
			var ks = ["locale", "numberingSystem", "style"];
			var vs:Array<Dynamic> = [f.locale, "latn", f.style];
			if (f.currency != null) {
				ks.push("currency"); vs.push(f.currency);
				ks.push("currencyDisplay"); vs.push(f.currencyDisplay);
				ks.push("currencySign"); vs.push("standard");
			}
			if (f.unit != null) {
				ks.push("unit"); vs.push(f.unit);
				ks.push("unitDisplay"); vs.push(f.unitDisplay);
			}
			ks.push("minimumIntegerDigits"); vs.push((f.minimumIntegerDigits : Float));
			ks.push("minimumFractionDigits"); vs.push((f.minimumFractionDigits : Float));
			ks.push("maximumFractionDigits"); vs.push((f.maximumFractionDigits : Float));
			ks.push("useGrouping"); vs.push(f.useGrouping);
			ks.push("notation"); vs.push(f.notation);
			if (f.notation == "compact") {
				ks.push("compactDisplay"); vs.push(f.compactDisplay);
			}
			ks.push("signDisplay"); vs.push(f.signDisplay);
			return object(ks, vs);
		});
	}

	static function createNumberFormat(proto:JsObject, locales:Dynamic, options:Dynamic):JsNumberFormat {
		var f = new JsNumberFormat(proto);
		f.locale = resolveLocale(locales);
		var opts = optObject(options);
		if (opts != null) optString(opts, "localeMatcher", ["lookup", "best fit"], "best fit");
		f.style = optString(opts, "style", ["decimal", "percent", "currency", "unit"], "decimal");
		f.notation = optString(opts, "notation", ["standard", "scientific", "engineering", "compact"], "standard");
		f.compactDisplay = optString(opts, "compactDisplay", ["short", "long"], "short");
		f.signDisplay = optString(opts, "signDisplay", ["auto", "never", "always", "exceptZero", "negative"], "auto");

		// currency
		var cur = optString(opts, "currency", null, null);
		if (cur != null) {
			if (cur.length != 3 || !allAlpha(cur)) return error("RangeError", 'Invalid currency code : $cur');
			cur = cur.toUpperCase();
		}
		if (f.style == "currency") {
			if (cur == null) return error("TypeError", "Currency code is required with currency style.");
			f.currency = cur;
		}
		f.currencyDisplay = optString(opts, "currencyDisplay", ["code", "symbol", "narrowSymbol", "name"], "symbol");

		// unit
		var unitOpt = optString(opts, "unit", null, null);
		if (f.style == "unit") {
			if (unitOpt == null) return error("TypeError", "Unit is required with unit style.");
			if (!isValidUnit(unitOpt)) return error("RangeError", 'Invalid unit argument for Intl.NumberFormat() \'$unitOpt\'');
			f.unit = unitOpt;
		}
		f.unitDisplay = optString(opts, "unitDisplay", ["short", "narrow", "long"], "short");

		// digits
		f.minimumIntegerDigits = optIntRange(opts, "minimumIntegerDigits", 1, 21, 1);
		var defaultMinFrac = 0;
		var defaultMaxFrac = 3;
		if (f.style == "currency") {
			var cd = zeroDecimalCurrencies.contains(f.currency) ? 0 : threeDecimalCurrencies.contains(f.currency) ? 3 : 2;
			defaultMinFrac = cd;
			defaultMaxFrac = cd;
		} else if (f.style == "percent") {
			defaultMinFrac = 0;
			defaultMaxFrac = 0;
		} else if (f.notation == "compact") {
			defaultMinFrac = 0;
			defaultMaxFrac = 1;
		}
		var minF = optIntRange(opts, "minimumFractionDigits", 0, 100, null);
		var maxF = optIntRange(opts, "maximumFractionDigits", 0, 100, null);
		if (minF == null && maxF == null) {
			f.minimumFractionDigits = defaultMinFrac;
			f.maximumFractionDigits = defaultMaxFrac;
		} else if (minF != null && maxF == null) {
			f.minimumFractionDigits = minF;
			f.maximumFractionDigits = minF > defaultMaxFrac ? minF : defaultMaxFrac;
		} else if (minF == null && maxF != null) {
			f.minimumFractionDigits = defaultMinFrac < maxF ? defaultMinFrac : maxF;
			f.maximumFractionDigits = maxF;
		} else {
			if (minF > maxF) return error("RangeError", "minimumFractionDigits value is out of range.");
			f.minimumFractionDigits = minF;
			f.maximumFractionDigits = maxF;
		}

		// useGrouping
		var ug:Dynamic = opts != null ? get(opts, "useGrouping") : undef();
		if (same(ug, undef())) {
			f.useGrouping = f.notation == "compact" ? "min2" : "auto";
		} else if (Std.isOfType(ug, Bool)) {
			f.useGrouping = (ug : Bool) ? "always" : false;
		} else {
			var s = Seed.text(ug);
			if (s == "false") f.useGrouping = false;
			else if (s == "true") f.useGrouping = "always";
			else if (s == "auto" || s == "always" || s == "min2") f.useGrouping = s;
			else return error("RangeError", 'Value $s out of range for useGrouping');
		}
		return f;
	}

	static function isValidUnit(u:String):Bool {
		if (unitShort.exists(u)) return true;
		var per = u.indexOf("-per-");
		if (per > 0) {
			var a = u.substr(0, per), b = u.substr(per + 5);
			return unitShort.exists(a) && unitShort.exists(b);
		}
		return false;
	}

	static function numberSeparators(locale:String):{group:String, decimal:String} {
		var lang = primaryLanguage(locale);
		return switch lang {
			case "de" | "nl" | "es" | "it" | "pt" | "da" | "el" | "tr" | "vi" | "id" | "ro":
				{group: ".", decimal: ","};
			case "fr" | "fi" | "sv" | "no" | "nb" | "nn" | "ru" | "uk" | "pl" | "cs" | "sk":
				{group: "\u00A0", decimal: ","};
			case _:
				{group: ",", decimal: "."};
		};
	}

	static function partObj(type:String, value:String, ?extraKey:String, ?extraVal:String):JsObject {
		return extraKey != null ? object(["type", "value", extraKey], [type, value, extraVal]) : object(["type", "value"], [type, value]);
	}

	static function formatNumberPartsList(f:JsNumberFormat, raw:Float):Array<JsObject> {
		var parts:Array<JsObject> = [];
		if (Math.isNaN(raw)) {
			parts.push(partObj("nan", "NaN"));
			return parts;
		}
		var isNeg = raw < 0 || (raw == 0 && 1.0 / raw < 0);
		var absVal = Math.abs(raw);
		var isZero = absVal == 0;

		var showSign:Null<String> = switch f.signDisplay {
			case "never": null;
			case "always": isNeg ? "-" : "+";
			case "exceptZero": isZero ? null : (isNeg ? "-" : "+");
			case "negative": (isNeg && !isZero) ? "-" : null;
			case _: isNeg ? "-" : null;
		};

		if (showSign != null) parts.push(partObj(showSign == "-" ? "minusSign" : "plusSign", showSign));

		// Prefix currency (en-like locales)
		var currencyAfter = f.style == "currency" && (primaryLanguage(f.locale) == "de" || primaryLanguage(f.locale) == "fr" || primaryLanguage(f.locale) == "es" || primaryLanguage(f.locale) == "sv" || primaryLanguage(f.locale) == "fi" || primaryLanguage(f.locale) == "ru");
		if (f.style == "currency" && !currencyAfter) {
			var sym = currencyText(f.currency, f.currencyDisplay);
			parts.push(partObj("currency", sym));
			if (f.currencyDisplay == "code" || f.currencyDisplay == "name") parts.push(partObj("literal", "\u00A0"));
		}

		if (!Math.isFinite(raw)) {
			parts.push(partObj("infinity", "∞"));
		} else {
			var scaled = f.style == "percent" ? absVal * 100.0 : absVal;
			var compactSuffix:Null<String> = null;
			var expVal:Null<Int> = null;

			if (f.notation == "compact" && scaled >= 1000.0) {
				if (scaled >= 1e12) {
					scaled /= 1e12;
					compactSuffix = f.compactDisplay == "long" ? " trillion" : "T";
				} else if (scaled >= 1e9) {
					scaled /= 1e9;
					compactSuffix = f.compactDisplay == "long" ? " billion" : "B";
				} else if (scaled >= 1e6) {
					scaled /= 1e6;
					compactSuffix = f.compactDisplay == "long" ? " million" : "M";
				} else {
					scaled /= 1e3;
					compactSuffix = f.compactDisplay == "long" ? " thousand" : "K";
				}
			} else if ((f.notation == "scientific" || f.notation == "engineering") && scaled != 0) {
				var e = Math.floor(Math.log(scaled) / Math.log(10));
				if (f.notation == "engineering") e = Math.floor(e / 3) * 3;
				scaled /= Math.pow(10, e);
				expVal = e;
			}

			var rounded = formatDecimalDigits(scaled, f.minimumIntegerDigits, f.minimumFractionDigits, f.maximumFractionDigits);
			var seps = numberSeparators(f.locale);
			var intStr = rounded.intPart;
			var fracStr = rounded.fracPart;

			var doGroup = switch (f.useGrouping : Dynamic) {
				case false: false;
				case "min2": intStr.length >= 5;
				case _: intStr.length >= 4;
			};

			if (doGroup) {
				var rem = intStr.length % 3;
				var pos = 0;
				if (rem > 0) {
					parts.push(partObj("integer", intStr.substr(0, rem)));
					pos = rem;
				}
				while (pos < intStr.length) {
					if (pos > 0) parts.push(partObj("group", seps.group));
					parts.push(partObj("integer", intStr.substr(pos, 3)));
					pos += 3;
				}
			} else {
				parts.push(partObj("integer", intStr));
			}

			if (fracStr.length > 0) {
				parts.push(partObj("decimal", seps.decimal));
				parts.push(partObj("fraction", fracStr));
			}

			if (compactSuffix != null) {
				if (StringTools.startsWith(compactSuffix, " ")) {
					parts.push(partObj("literal", " "));
					parts.push(partObj("compact", compactSuffix.substr(1)));
				} else {
					parts.push(partObj("compact", compactSuffix));
				}
			}

			if (expVal != null) {
				parts.push(partObj("exponentSeparator", "E"));
				if (expVal < 0) {
					parts.push(partObj("exponentMinusSign", "-"));
					parts.push(partObj("exponentInteger", Std.string(-expVal)));
				} else {
					parts.push(partObj("exponentInteger", Std.string(expVal)));
				}
			}
		}

		if (f.style == "percent") {
			parts.push(partObj("percentSign", "%"));
		} else if (f.style == "currency" && currencyAfter) {
			parts.push(partObj("literal", "\u00A0"));
			parts.push(partObj("currency", currencyText(f.currency, f.currencyDisplay)));
		} else if (f.style == "unit" && f.unit != null) {
			var uText = formatUnitLabel(f.unit, f.unitDisplay, absVal == 1.0);
			if (f.unitDisplay != "narrow" && uText != "%" && uText != "°")
				parts.push(partObj("literal", " "));
			parts.push(partObj("unit", uText));
		}

		return parts;
	}

	static function currencyText(code:String, display:String):String {
		return switch display {
			case "code" | "name": code;
			case "narrowSymbol": narrowCurrencySymbols.exists(code) ? narrowCurrencySymbols.get(code) : (currencySymbols.exists(code) ? currencySymbols.get(code) : code);
			case _: currencySymbols.exists(code) ? currencySymbols.get(code) : code;
		};
	}

	static function formatUnitLabel(unit:String, display:String, singular:Bool):String {
		var per = unit.indexOf("-per-");
		if (per > 0) {
			var a = unit.substr(0, per), b = unit.substr(per + 5);
			var la = formatUnitLabel(a, display, singular);
			var lb = formatUnitLabel(b, display, true);
			return display == "long" ? la + " per " + lb : la + "/" + lb;
		}
		if (display == "long") return singular ? unit : unit + "s";
		if (display == "narrow" && unitNarrow.exists(unit)) return unitNarrow.get(unit);
		if (unitShort.exists(unit)) {
			var s = unitShort.get(unit);
			if (!singular && (s == "byte" || s == "day" || s == "bit")) return s + "s";
			return s;
		}
		return unit;
	}

	static function formatDecimalDigits(v:Float, minInt:Int, minFrac:Int, maxFrac:Int):{intPart:String, fracPart:String} {
		var s:String;
		if (maxFrac == 0) {
			var r = Math.ffloor(v + 0.5);
			s = Seed.numberText(r);
			var intPart = expandScientific(s).intPart;
			while (intPart.length < minInt) intPart = "0" + intPart;
			return {intPart: intPart, fracPart: ""};
		}
		// Scale and round for moderate maxFrac
		var p = Math.pow(10, maxFrac);
		var intPart:String;
		var fracPart:String;
		if (v < 1e12 && maxFrac <= 12 && Math.isFinite(v * p)) {
			var scaled = Math.ffloor(v * p + 0.5);
			var full = expandScientific(Seed.numberText(scaled)).intPart;
			while (full.length <= maxFrac) full = "0" + full;
			intPart = full.substr(0, full.length - maxFrac);
			fracPart = full.substr(full.length - maxFrac);
		} else {
			var ex = expandScientific(Seed.numberText(v));
			intPart = ex.intPart;
			fracPart = ex.fracPart;
			if (fracPart.length > maxFrac) fracPart = fracPart.substr(0, maxFrac);
		}
		// Strip trailing zeros down to minFrac
		while (fracPart.length > minFrac && fracPart.charCodeAt(fracPart.length - 1) == 48)
			fracPart = fracPart.substr(0, fracPart.length - 1);
		while (fracPart.length < minFrac) fracPart += "0";
		while (intPart.length < minInt) intPart = "0" + intPart;
		return {intPart: intPart, fracPart: fracPart};
	}

	static function expandScientific(s:String):{intPart:String, fracPart:String} {
		if (StringTools.startsWith(s, "-")) s = s.substr(1);
		var eIdx = s.indexOf("e");
		if (eIdx < 0) eIdx = s.indexOf("E");
		if (eIdx < 0) {
			var dot = s.indexOf(".");
			return dot < 0 ? {intPart: s, fracPart: ""} : {intPart: s.substr(0, dot), fracPart: s.substr(dot + 1)};
		}
		var mantissa = s.substr(0, eIdx);
		var exp = Std.parseInt(s.substr(eIdx + 1));
		if (exp == null) exp = 0;
		var dot = mantissa.indexOf(".");
		var digits = dot < 0 ? mantissa : mantissa.substr(0, dot) + mantissa.substr(dot + 1);
		var intLen = (dot < 0 ? mantissa.length : dot) + exp;
		if (intLen <= 0) {
			var zeros = "";
			for (_ in 0...(-intLen)) zeros += "0";
			return {intPart: "0", fracPart: zeros + digits};
		} else if (intLen >= digits.length) {
			var zeros = "";
			for (_ in 0...(intLen - digits.length)) zeros += "0";
			return {intPart: digits + zeros, fracPart: ""};
		} else {
			return {intPart: digits.substr(0, intLen), fracPart: digits.substr(intLen)};
		}
	}

	static function joinParts(parts:Array<JsObject>):String {
		var buf = new StringBuf();
		for (p in parts) buf.add(Std.string(get(p, "value")));
		return buf.toString();
	}

	static function formatNumber(f:JsNumberFormat, n:Float):String return joinParts(formatNumberPartsList(f, n));

	static function formatNumberToParts(f:JsNumberFormat, n:Float):JsArray return array(cast formatNumberPartsList(f, n));

	// =========================================================================
	// Intl.DateTimeFormat
	// =========================================================================

	static final weekdayLong = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
	static final weekdayShort = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
	static final weekdayNarrow = ["S", "M", "T", "W", "T", "F", "S"];

	static final monthLong = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
	static final monthShort = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
	static final monthNarrow = ["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"];

	static final knownTimeZones:Array<{name:String, offset:Int}> = [
		{name: "UTC", offset: 0},
		{name: "Africa/Cairo", offset: 120},
		{name: "Africa/Johannesburg", offset: 120},
		{name: "Africa/Lagos", offset: 60},
		{name: "America/Anchorage", offset: -540},
		{name: "America/Chicago", offset: -360},
		{name: "America/Denver", offset: -420},
		{name: "America/Los_Angeles", offset: -480},
		{name: "America/Mexico_City", offset: -360},
		{name: "America/New_York", offset: -300},
		{name: "America/Phoenix", offset: -420},
		{name: "America/Sao_Paulo", offset: -180},
		{name: "America/Toronto", offset: -300},
		{name: "America/Vancouver", offset: -480},
		{name: "Asia/Bangkok", offset: 420},
		{name: "Asia/Dubai", offset: 240},
		{name: "Asia/Hong_Kong", offset: 480},
		{name: "Asia/Kolkata", offset: 330},
		{name: "Asia/Seoul", offset: 540},
		{name: "Asia/Shanghai", offset: 480},
		{name: "Asia/Singapore", offset: 480},
		{name: "Asia/Taipei", offset: 480},
		{name: "Asia/Tokyo", offset: 540},
		{name: "Australia/Melbourne", offset: 600},
		{name: "Australia/Perth", offset: 480},
		{name: "Australia/Sydney", offset: 600},
		{name: "Europe/Amsterdam", offset: 60},
		{name: "Europe/Athens", offset: 120},
		{name: "Europe/Berlin", offset: 60},
		{name: "Europe/Brussels", offset: 60},
		{name: "Europe/Dublin", offset: 0},
		{name: "Europe/Helsinki", offset: 120},
		{name: "Europe/Istanbul", offset: 180},
		{name: "Europe/Lisbon", offset: 0},
		{name: "Europe/London", offset: 0},
		{name: "Europe/Madrid", offset: 60},
		{name: "Europe/Moscow", offset: 180},
		{name: "Europe/Paris", offset: 60},
		{name: "Europe/Rome", offset: 60},
		{name: "Europe/Stockholm", offset: 60},
		{name: "Europe/Warsaw", offset: 60},
		{name: "Europe/Zurich", offset: 60},
		{name: "Pacific/Auckland", offset: 720},
		{name: "Pacific/Honolulu", offset: -600}
	];

	static function supportedTimeZoneNames():Array<String> return [for (z in knownTimeZones) z.name];

	static function parseTimeZone(tz:String):Null<{name:String, offset:Int}> {
		var low = tz.toLowerCase();
		if (low == "utc" || low == "etc/utc" || low == "etc/gmt" || low == "gmt" || low == "z")
			return {name: "UTC", offset: 0};
		for (z in knownTimeZones)
			if (z.name.toLowerCase() == low) return z;
		// Fixed offsets: +HH:MM, -HH:MM, +HHMM, -HHMM, +HH, -HH, UTC+H, GMT+H, Etc/GMT+H
		var off = helder.core.Now.parseZone(tz);
		if (off != null) return {name: formatOffsetZone(off), offset: off};
		var re = ~/^(?:UTC|GMT)?([+-])(\d{1,2})(?::?(\d{2}))?$/i;
		if (re.match(tz)) {
			var h = Std.parseInt(re.matched(2));
			var m = re.matched(3) != null && re.matched(3) != "" ? Std.parseInt(re.matched(3)) : 0;
			var total = h * 60 + m;
			if (total <= 14 * 60) {
				var signed = re.matched(1) == "-" ? -total : total;
				return {name: formatOffsetZone(signed), offset: signed};
			}
		}
		var etcRe = ~/^Etc\/GMT([+-])(\d{1,2})$/i;
		if (etcRe.match(tz)) {
			var h = Std.parseInt(etcRe.matched(2));
			if (h <= 14) {
				// POSIX sign is inverted for Etc/GMT±H
				var signed = (etcRe.matched(1) == "+" ? -h : h) * 60;
				return {name: tz, offset: signed};
			}
		}
		return null;
	}

	static function formatOffsetZone(minutes:Int):String {
		if (minutes == 0) return "UTC";
		var sign = minutes < 0 ? "-" : "+";
		var a = minutes < 0 ? -minutes : minutes;
		return sign + pad2(Std.int(a / 60)) + ":" + pad2(a % 60);
	}

	static function pad2(n:Int):String return n < 10 ? "0" + n : Std.string(n);
	static function padN(n:Int, width:Int):String {
		var s = Std.string(n < 0 ? -n : n);
		while (s.length < width) s = "0" + s;
		return s;
	}

	static function setupDateTimeFormat(intl:JsObject):Void {
		var p = dateTimeFormatProto = new JsObject(Builtins.ObjectProto);
		var ctor = subConstructor(intl, "DateTimeFormat", 0, p, (_, a, nt) -> {
			var proto = same(nt, undef()) ? p : protoFrom(nt, p);
			return createDateTimeFormat(proto, arg(a, 0), arg(a, 1));
		});
		addSupportedLocalesOf(ctor);

		inline function dtf(t:Dynamic):JsDateTimeFormat {
			if (!Std.isOfType(t, JsDateTimeFormat)) error("TypeError", "Method Intl.DateTimeFormat called on incompatible receiver");
			return t;
		}

		Builtins.getter(p, "format", t -> {
			var f = dtf(t);
			if (f.boundFormat == null)
				f.boundFormat = Builtins.native("", 1, (_, a, _) -> formatDateTime(f, toDateTimeValue(arg(a, 0))));
			return f.boundFormat;
		});
		Builtins.method(p, "formatToParts", 1, (t, a, _) -> array(cast formatDateTimeParts(dtf(t), toDateTimeValue(arg(a, 0)))));
		Builtins.method(p, "formatRange", 2, (t, a, _) -> {
			var f = dtf(t);
			var s = arg(a, 0), e = arg(a, 1);
			if (same(s, undef()) || same(e, undef())) return error("TypeError", "Invalid date");
			var ts = toDateTimeValue(s), te = toDateTimeValue(e);
			var fs = formatDateTime(f, ts), fe = formatDateTime(f, te);
			return fs == fe ? fs : fs + " \u2013 " + fe;
		});
		Builtins.method(p, "formatRangeToParts", 2, (t, a, _) -> {
			var f = dtf(t);
			var s = arg(a, 0), e = arg(a, 1);
			if (same(s, undef()) || same(e, undef())) return error("TypeError", "Invalid date");
			var ts = toDateTimeValue(s), te = toDateTimeValue(e);
			var ps = formatDateTimeParts(f, ts), pe = formatDateTimeParts(f, te);
			var fs = joinParts(ps), fe = joinParts(pe);
			var out:Array<JsObject> = [];
			if (fs == fe) {
				for (part in ps) out.push(partObj(get(part, "type"), get(part, "value"), "source", "shared"));
			} else {
				for (part in ps) out.push(partObj(get(part, "type"), get(part, "value"), "source", "startRange"));
				out.push(partObj("literal", " \u2013 ", "source", "shared"));
				for (part in pe) out.push(partObj(get(part, "type"), get(part, "value"), "source", "endRange"));
			}
			return array(cast out);
		});
		Builtins.method(p, "resolvedOptions", 0, (t, _, _) -> {
			var f = dtf(t);
			var ks = ["locale", "calendar", "numberingSystem", "timeZone"];
			var vs:Array<Dynamic> = [f.locale, "gregory", "latn", f.timeZone];
			if (f.hourCycle != null) { ks.push("hourCycle"); vs.push(f.hourCycle); }
			if (f.hour12 != null) { ks.push("hour12"); vs.push(f.hour12); }
			if (f.dateStyle != null) { ks.push("dateStyle"); vs.push(f.dateStyle); }
			if (f.timeStyle != null) { ks.push("timeStyle"); vs.push(f.timeStyle); }
			if (f.weekday != null) { ks.push("weekday"); vs.push(f.weekday); }
			if (f.era != null) { ks.push("era"); vs.push(f.era); }
			if (f.year != null) { ks.push("year"); vs.push(f.year); }
			if (f.month != null) { ks.push("month"); vs.push(f.month); }
			if (f.day != null) { ks.push("day"); vs.push(f.day); }
			if (f.hour != null) { ks.push("hour"); vs.push(f.hour); }
			if (f.minute != null) { ks.push("minute"); vs.push(f.minute); }
			if (f.second != null) { ks.push("second"); vs.push(f.second); }
			if (f.fractionalSecondDigits != null) { ks.push("fractionalSecondDigits"); vs.push((f.fractionalSecondDigits : Float)); }
			if (f.timeZoneName != null) { ks.push("timeZoneName"); vs.push(f.timeZoneName); }
			return object(ks, vs);
		});
	}

	static function createDateTimeFormat(proto:JsObject, locales:Dynamic, options:Dynamic):JsDateTimeFormat {
		var f = new JsDateTimeFormat(proto);
		f.locale = resolveLocale(locales);
		var opts = optObject(options);
		if (opts != null) optString(opts, "localeMatcher", ["lookup", "best fit"], "best fit");

		var tzOpt = optString(opts, "timeZone", null, null);
		if (tzOpt != null) {
			var parsed = parseTimeZone(tzOpt);
			if (parsed == null) return error("RangeError", 'Invalid time zone specified: $tzOpt');
			f.timeZone = parsed.name;
			f.timeZoneOffset = parsed.offset;
		} else {
			var offMs = Dates.offsetAt(Dates.now());
			f.timeZone = offMs == 0 ? "UTC" : formatOffsetZone(Std.int(offMs / 60000));
			f.timeZoneOffset = null;
		}

		f.dateStyle = optString(opts, "dateStyle", ["full", "long", "medium", "short"], null);
		f.timeStyle = optString(opts, "timeStyle", ["full", "long", "medium", "short"], null);
		f.weekday = optString(opts, "weekday", ["narrow", "short", "long"], null);
		f.era = optString(opts, "era", ["narrow", "short", "long"], null);
		f.year = optString(opts, "year", ["2-digit", "numeric"], null);
		f.month = optString(opts, "month", ["2-digit", "numeric", "narrow", "short", "long"], null);
		f.day = optString(opts, "day", ["2-digit", "numeric"], null);
		f.hour = optString(opts, "hour", ["2-digit", "numeric"], null);
		f.minute = optString(opts, "minute", ["2-digit", "numeric"], null);
		f.second = optString(opts, "second", ["2-digit", "numeric"], null);
		f.fractionalSecondDigits = optIntRange(opts, "fractionalSecondDigits", 1, 3, null);
		f.timeZoneName = optString(opts, "timeZoneName", ["short", "long", "shortOffset", "longOffset", "shortGeneric", "longGeneric"], null);
		f.hour12 = optBool(opts, "hour12", null);
		f.hourCycle = optString(opts, "hourCycle", ["h11", "h12", "h23", "h24"], null);

		var hasComponent = f.weekday != null || f.era != null || f.year != null || f.month != null || f.day != null ||
			f.hour != null || f.minute != null || f.second != null || f.fractionalSecondDigits != null || f.timeZoneName != null;

		if ((f.dateStyle != null || f.timeStyle != null) && hasComponent)
			return error("TypeError", "Invalid option : option");

		if (f.dateStyle == null && f.timeStyle == null && !hasComponent) {
			f.year = "numeric";
			f.month = "numeric";
			f.day = "numeric";
		}

		// Resolve hour12 / hourCycle when time is displayed
		var hasTime = f.timeStyle != null || f.hour != null;
		if (hasTime) {
			if (f.hour12 != null) {
				f.hourCycle = f.hour12 ? "h12" : "h23";
			} else if (f.hourCycle != null) {
				f.hour12 = f.hourCycle == "h11" || f.hourCycle == "h12";
			} else {
				var default12 = primaryLanguage(f.locale) == "en" && (f.locale == "en" || f.locale == "en-US" || f.locale == "en-CA" || f.locale == "en-AU");
				f.hour12 = default12;
				f.hourCycle = default12 ? "h12" : "h23";
			}
		}

		return f;
	}

	static function toDateTimeValue(v:Dynamic):Float {
		var t = if (same(v, undef())) Dates.now()
			else if (Std.isOfType(v, JsDate)) (v : JsDate).time
			else Seed.numeric(v);
		if (!Math.isFinite(t) || Math.abs(t) > 8.64e15) return error("RangeError", "Invalid time value");
		return t;
	}

	static function formatDateTimeParts(f:JsDateTimeFormat, utcMs:Float):Array<JsObject> {
		var offMs = f.timeZoneOffset != null ? f.timeZoneOffset * 60000.0 : Dates.offsetAt(utcMs);
		var local = utcMs + offMs;
		var y = Std.int(Dates.yearFromTime(local));
		var m = Dates.monthFromTime(local); // 0..11
		var d = Std.int(Dates.dateFromTime(local));
		var wd = Dates.weekDay(local); // 0..6
		var hr = Dates.hourFromTime(local);
		var min = Dates.minFromTime(local);
		var sec = Dates.secFromTime(local);
		var ms = Dates.msFromTime(local);

		var effWeekday = f.weekday;
		var effYear = f.year;
		var effMonth = f.month;
		var effDay = f.day;
		var effHour = f.hour;
		var effMinute = f.minute;
		var effSecond = f.second;
		var effTzName = f.timeZoneName;

		if (f.dateStyle != null) {
			switch f.dateStyle {
				case "full": effWeekday = "long"; effMonth = "long"; effDay = "numeric"; effYear = "numeric";
				case "long": effMonth = "long"; effDay = "numeric"; effYear = "numeric";
				case "medium": effMonth = "short"; effDay = "numeric"; effYear = "numeric";
				case "short": effMonth = "numeric"; effDay = "numeric"; effYear = "2-digit";
				case _:
			}
		}
		if (f.timeStyle != null) {
			switch f.timeStyle {
				case "full": effHour = "numeric"; effMinute = "2-digit"; effSecond = "2-digit"; effTzName = "long";
				case "long": effHour = "numeric"; effMinute = "2-digit"; effSecond = "2-digit"; effTzName = "short";
				case "medium": effHour = "numeric"; effMinute = "2-digit"; effSecond = "2-digit";
				case "short": effHour = "numeric"; effMinute = "2-digit";
				case _:
			}
		}

		var parts:Array<JsObject> = [];
		var hasDate = effWeekday != null || effYear != null || effMonth != null || effDay != null || f.era != null;
		var hasTime = effHour != null || effMinute != null || effSecond != null || f.fractionalSecondDigits != null;

		if (hasDate) {
			if (effWeekday != null) {
				var wdStr = switch effWeekday {
					case "long": weekdayLong[wd];
					case "short": weekdayShort[wd];
					case _: weekdayNarrow[wd];
				};
				parts.push(partObj("weekday", wdStr));
				if (effMonth != null || effDay != null || effYear != null)
					parts.push(partObj("literal", ", "));
			}

			var wordMonth = effMonth == "long" || effMonth == "short" || effMonth == "narrow";
			if (wordMonth) {
				var mStr = switch effMonth {
					case "long": monthLong[m];
					case "short": monthShort[m];
					case _: monthNarrow[m];
				};
				parts.push(partObj("month", mStr));
				if (effDay != null) {
					parts.push(partObj("literal", " "));
					parts.push(partObj("day", effDay == "2-digit" ? pad2(d) : Std.string(d)));
				}
				if (effYear != null) {
					parts.push(partObj("literal", effDay != null ? ", " : " "));
					parts.push(partObj("year", formatYear(y, effYear)));
				}
			} else {
				var dateItems:Array<JsObject> = [];
				if (effMonth != null) dateItems.push(partObj("month", effMonth == "2-digit" ? pad2(m + 1) : Std.string(m + 1)));
				if (effDay != null) dateItems.push(partObj("day", effDay == "2-digit" ? pad2(d) : Std.string(d)));
				if (effYear != null) dateItems.push(partObj("year", formatYear(y, effYear)));
				for (i in 0...dateItems.length) {
					if (i > 0) parts.push(partObj("literal", "/"));
					parts.push(dateItems[i]);
				}
			}

			if (f.era != null) {
				if (parts.length > 0) parts.push(partObj("literal", " "));
				var isAD = y >= 1;
				var eraStr = switch f.era {
					case "long": isAD ? "Anno Domini" : "Before Christ";
					case "narrow": isAD ? "A" : "B";
					case _: isAD ? "AD" : "BC";
				};
				parts.push(partObj("era", eraStr));
			}
		}

		if (hasDate && hasTime) {
			parts.push(partObj("literal", f.dateStyle == "full" || f.dateStyle == "long" ? " at " : ", "));
		}

		if (hasTime) {
			var use12 = f.hour12 == true;
			var timeStarted = false;
			if (effHour != null) {
				var dispHr = switch f.hourCycle {
					case "h11": hr % 12;
					case "h12": (hr % 12 == 0) ? 12 : (hr % 12);
					case "h24": hr == 0 ? 24 : hr;
					case _: hr;
				};
				parts.push(partObj("hour", effHour == "2-digit" ? pad2(dispHr) : Std.string(dispHr)));
				timeStarted = true;
			}
			if (effMinute != null) {
				if (timeStarted) parts.push(partObj("literal", ":"));
				parts.push(partObj("minute", effMinute == "2-digit" || effHour != null ? pad2(min) : Std.string(min)));
				timeStarted = true;
			}
			if (effSecond != null) {
				if (timeStarted) parts.push(partObj("literal", ":"));
				parts.push(partObj("second", effSecond == "2-digit" || effMinute != null ? pad2(sec) : Std.string(sec)));
				timeStarted = true;
			}
			if (f.fractionalSecondDigits != null) {
				if (timeStarted) parts.push(partObj("literal", "."));
				var msStr = padN(ms, 3).substr(0, f.fractionalSecondDigits);
				parts.push(partObj("fractionalSecond", msStr));
			}
			if (use12 && effHour != null) {
				parts.push(partObj("literal", " "));
				parts.push(partObj("dayPeriod", hr < 12 ? "AM" : "PM"));
			}
		}

		if (effTzName != null) {
			if (parts.length > 0) parts.push(partObj("literal", " "));
			var offMin = Std.int(offMs / 60000);
			var tzLabel = if (offMin == 0 && (f.timeZone == "UTC" || f.timeZone == "GMT")) {
				effTzName == "long" ? "Coordinated Universal Time" : "UTC";
			} else {
				var sign = offMin < 0 ? "-" : "+";
				var a = offMin < 0 ? -offMin : offMin;
				var hh = Std.int(a / 60), mm = a % 60;
				switch effTzName {
					case "shortOffset": mm == 0 ? "GMT" + sign + hh : "GMT" + sign + hh + ":" + pad2(mm);
					case "longOffset" | "long": "GMT" + sign + pad2(hh) + ":" + pad2(mm);
					case _: "GMT" + sign + pad2(hh) + (mm == 0 ? "" : ":" + pad2(mm));
				}
			};
			parts.push(partObj("timeZoneName", tzLabel));
		}

		return parts;
	}

	static function formatYear(y:Int, style:String):String {
		var absY = y < 0 ? -y : y;
		if (style == "2-digit") return pad2(absY % 100);
		return Std.string(absY);
	}

	static function formatDateTime(f:JsDateTimeFormat, utcMs:Float):String return joinParts(formatDateTimeParts(f, utcMs));

	// =========================================================================
	// Intl.RelativeTimeFormat
	// =========================================================================

	static function setupRelativeTimeFormat(intl:JsObject):Void {
		var p = relativeTimeFormatProto = new JsObject(Builtins.ObjectProto);
		var ctor = subConstructor(intl, "RelativeTimeFormat", 0, p, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Constructor Intl.RelativeTimeFormat requires 'new'");
			var f = new JsRelativeTimeFormat(protoFrom(nt, p));
			f.locale = resolveLocale(arg(a, 0));
			var opts = optObject(arg(a, 1));
			if (opts != null) optString(opts, "localeMatcher", ["lookup", "best fit"], "best fit");
			f.numeric = optString(opts, "numeric", ["always", "auto"], "always");
			f.style = optString(opts, "style", ["long", "short", "narrow"], "long");
			return f;
		});
		addSupportedLocalesOf(ctor);

		inline function rtf(t:Dynamic):JsRelativeTimeFormat {
			if (!Std.isOfType(t, JsRelativeTimeFormat)) error("TypeError", "Method Intl.RelativeTimeFormat called on incompatible receiver");
			return t;
		}

		Builtins.method(p, "format", 2, (t, a, _) -> joinParts(formatRelativeParts(rtf(t), Seed.numeric(arg(a, 0)), Seed.text(arg(a, 1)))));
		Builtins.method(p, "formatToParts", 2, (t, a, _) -> array(cast formatRelativeParts(rtf(t), Seed.numeric(arg(a, 0)), Seed.text(arg(a, 1)))));
		Builtins.method(p, "resolvedOptions", 0, (t, _, _) -> {
			var f = rtf(t);
			return object(["locale", "style", "numeric", "numberingSystem"], [f.locale, f.style, f.numeric, "latn"]);
		});
	}

	static function normalizeRelativeUnit(u:String):String {
		return switch u {
			case "second" | "seconds": "second";
			case "minute" | "minutes": "minute";
			case "hour" | "hours": "hour";
			case "day" | "days": "day";
			case "week" | "weeks": "week";
			case "month" | "months": "month";
			case "quarter" | "quarters": "quarter";
			case "year" | "years": "year";
			case _: error("RangeError", 'Invalid unit argument for format() \'$u\'');
		};
	}

	static function formatRelativeParts(f:JsRelativeTimeFormat, value:Float, rawUnit:String):Array<JsObject> {
		if (!Math.isFinite(value)) return error("RangeError", "Value need to be finite number for Intl.RelativeTimeFormat.prototype.format()");
		var unit = normalizeRelativeUnit(rawUnit);

		if (f.numeric == "auto") {
			if (value == 0) {
				var auto0 = switch unit {
					case "second": "now";
					case "minute": "this minute";
					case "hour": "this hour";
					case "day": "today";
					case "week": f.style == "long" ? "this week" : "this wk.";
					case "month": f.style == "long" ? "this month" : "this mo.";
					case "quarter": f.style == "long" ? "this quarter" : "this qtr.";
					case "year": f.style == "long" ? "this year" : "this yr.";
					case _: null;
				};
				if (auto0 != null) return [partObj("literal", auto0)];
			} else if (value == -1) {
				var autoM1 = switch unit {
					case "day": "yesterday";
					case "week": f.style == "long" ? "last week" : "last wk.";
					case "month": f.style == "long" ? "last month" : "last mo.";
					case "quarter": f.style == "long" ? "last quarter" : "last qtr.";
					case "year": f.style == "long" ? "last year" : "last yr.";
					case _: null;
				};
				if (autoM1 != null) return [partObj("literal", autoM1)];
			} else if (value == 1) {
				var autoP1 = switch unit {
					case "day": "tomorrow";
					case "week": f.style == "long" ? "next week" : "next wk.";
					case "month": f.style == "long" ? "next month" : "next mo.";
					case "quarter": f.style == "long" ? "next quarter" : "next qtr.";
					case "year": f.style == "long" ? "next year" : "next yr.";
					case _: null;
				};
				if (autoP1 != null) return [partObj("literal", autoP1)];
			}
		}

		var isPast = value < 0 || (value == 0 && 1.0 / value < 0);
		var absVal = Math.abs(value);
		var singular = absVal == 1.0;

		var unitLabel = switch f.style {
			case "short": switch unit {
				case "second": "sec.";
				case "minute": "min.";
				case "hour": "hr.";
				case "day": singular ? "day" : "days";
				case "week": "wk.";
				case "month": "mo.";
				case "quarter": "qtr.";
				case "year": "yr.";
				case _: unit;
			};
			case "narrow": switch unit {
				case "second": "s";
				case "minute": "m";
				case "hour": "h";
				case "day": "d";
				case "week": "w";
				case "month": "mo.";
				case "quarter": "q";
				case "year": "y";
				case _: unit;
			};
			case _: singular ? unit : unit + "s";
		};

		var numNf = createNumberFormat(numberFormatProto, f.locale, undef());
		var numParts = formatNumberPartsList(numNf, absVal);
		var taggedNumParts:Array<JsObject> = [for (p in numParts) partObj(get(p, "type"), get(p, "value"), "unit", unit)];

		var narrowNoSpace = f.style == "narrow" && unit != "month";
		var out:Array<JsObject> = [];
		if (isPast) {
			for (p in taggedNumParts) out.push(p);
			out.push(partObj("literal", (narrowNoSpace ? "" : " ") + unitLabel + " ago"));
		} else {
			out.push(partObj("literal", "in "));
			for (p in taggedNumParts) out.push(p);
			out.push(partObj("literal", (narrowNoSpace ? "" : " ") + unitLabel));
		}
		return out;
	}

	// =========================================================================
	// Intl.Collator
	// =========================================================================

	static function setupCollator(intl:JsObject):Void {
		var p = collatorProto = new JsObject(Builtins.ObjectProto);
		var ctor = subConstructor(intl, "Collator", 0, p, (_, a, nt) -> {
			var proto = same(nt, undef()) ? p : protoFrom(nt, p);
			var c = new JsCollator(proto);
			c.locale = resolveLocale(arg(a, 0));
			var opts = optObject(arg(a, 1));
			if (opts != null) optString(opts, "localeMatcher", ["lookup", "best fit"], "best fit");
			c.usage = optString(opts, "usage", ["sort", "search"], "sort");
			c.sensitivity = optString(opts, "sensitivity", ["base", "accent", "case", "variant"], "variant");
			c.ignorePunctuation = optBool(opts, "ignorePunctuation", false);
			c.numeric = optBool(opts, "numeric", false);
			c.caseFirst = optString(opts, "caseFirst", ["upper", "lower", "false"], "false");
			return c;
		});
		addSupportedLocalesOf(ctor);

		inline function col(t:Dynamic):JsCollator {
			if (!Std.isOfType(t, JsCollator)) error("TypeError", "Method Intl.Collator called on incompatible receiver");
			return t;
		}

		Builtins.getter(p, "compare", t -> {
			var c = col(t);
			if (c.boundCompare == null)
				c.boundCompare = Builtins.native("", 2, (_, a, _) -> (compareStrings(c, Seed.text(arg(a, 0)), Seed.text(arg(a, 1))) : Float));
			return c.boundCompare;
		});
		Builtins.method(p, "resolvedOptions", 0, (t, _, _) -> {
			var c = col(t);
			return object(
				["locale", "usage", "sensitivity", "ignorePunctuation", "collation", "numeric", "caseFirst"],
				[c.locale, c.usage, c.sensitivity, c.ignorePunctuation, "default", c.numeric, c.caseFirst]
			);
		});
	}

	static function stripLatinDiacritic(c:Int):Int {
		// Common Latin-1 Supplement accented letters -> ASCII base
		if (c >= 0xC0 && c <= 0xC5) return "A".code;
		if (c == 0xC7) return "C".code;
		if (c >= 0xC8 && c <= 0xCB) return "E".code;
		if (c >= 0xCC && c <= 0xCF) return "I".code;
		if (c == 0xD1) return "N".code;
		if ((c >= 0xD2 && c <= 0xD6) || c == 0xD8) return "O".code;
		if (c >= 0xD9 && c <= 0xDC) return "U".code;
		if (c == 0xDD) return "Y".code;
		if (c >= 0xE0 && c <= 0xE5) return "a".code;
		if (c == 0xE7) return "c".code;
		if (c >= 0xE8 && c <= 0xEB) return "e".code;
		if (c >= 0xEC && c <= 0xEF) return "i".code;
		if (c == 0xF1) return "n".code;
		if ((c >= 0xF2 && c <= 0xF6) || c == 0xF8) return "o".code;
		if (c >= 0xF9 && c <= 0xFC) return "u".code;
		if (c == 0xFD || c == 0xFF) return "y".code;
		return c;
	}

	static function isPunctOrSpace(c:Int):Bool {
		if (c <= 32) return true;
		if ((c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126)) return true;
		return false;
	}

	static function normalizeForCollation(s:String, stripAccents:Bool, foldCase:Bool, ignorePunct:Bool):String {
		var buf = new StringBuf();
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			// Skip combining diacritical marks when accent-insensitive
			if (stripAccents && c >= 0x0300 && c <= 0x036F) continue;
			if (ignorePunct && isPunctOrSpace(c)) continue;
			if (stripAccents) c = stripLatinDiacritic(c);
			var ch = String.fromCharCode(c);
			buf.add(foldCase ? ch.toLowerCase() : ch);
		}
		return buf.toString();
	}

	static function compareRaw(a:String, b:String, numeric:Bool):Int {
		if (!numeric) return a < b ? -1 : (a > b ? 1 : 0);
		var ia = 0, ib = 0, la = a.length, lb = b.length;
		while (ia < la && ib < lb) {
			var ca = StringTools.fastCodeAt(a, ia);
			var cb = StringTools.fastCodeAt(b, ib);
			if (isAsciiDigit(ca) && isAsciiDigit(cb)) {
				var sa = ia, sb = ib;
				while (ia < la && isAsciiDigit(StringTools.fastCodeAt(a, ia))) ia++;
				while (ib < lb && isAsciiDigit(StringTools.fastCodeAt(b, ib))) ib++;
				// Compare numeric values by stripping leading zeros
				var za = sa, zb = sb;
				while (za < ia && StringTools.fastCodeAt(a, za) == 48) za++;
				while (zb < ib && StringTools.fastCodeAt(b, zb) == 48) zb++;
				var na = ia - za, nb = ib - zb;
				if (na != nb) return na < nb ? -1 : 1;
				for (k in 0...na) {
					var da = StringTools.fastCodeAt(a, za + k);
					var db = StringTools.fastCodeAt(b, zb + k);
					if (da != db) return da < db ? -1 : 1;
				}
			} else {
				if (ca != cb) return ca < cb ? -1 : 1;
				ia++;
				ib++;
			}
		}
		return ia < la ? 1 : (ib < lb ? -1 : 0);
	}

	static function compareStrings(c:JsCollator, a:String, b:String):Int {
		var ignorePunct = c.ignorePunctuation;
		// Primary comparison: base letters (accent-insensitive, case-insensitive)
		var pa = normalizeForCollation(a, true, true, ignorePunct);
		var pb = normalizeForCollation(b, true, true, ignorePunct);
		var r = compareRaw(pa, pb, c.numeric);
		if (r != 0 || c.sensitivity == "base") return r;

		// Secondary comparison: accents (if accent or variant)
		if (c.sensitivity == "accent" || c.sensitivity == "variant") {
			var aa = normalizeForCollation(a, false, true, ignorePunct);
			var ab = normalizeForCollation(b, false, true, ignorePunct);
			r = compareRaw(aa, ab, c.numeric);
			if (r != 0 || c.sensitivity == "accent") return r;
		}

		// Tertiary comparison: case (if case or variant)
		var ca = normalizeForCollation(a, c.sensitivity == "case", false, ignorePunct);
		var cb = normalizeForCollation(b, c.sensitivity == "case", false, ignorePunct);
		if (ca == cb) return 0;
		var cmp = compareRaw(ca, cb, c.numeric);
		// In ASCII, uppercase ('A'=65) < lowercase ('a'=97). Default (lower first) inverts case tie-break.
		return c.caseFirst == "upper" ? cmp : -cmp;
	}

	// =========================================================================
	// Intl.PluralRules
	// =========================================================================

	static function setupPluralRules(intl:JsObject):Void {
		var p = pluralRulesProto = new JsObject(Builtins.ObjectProto);
		var ctor = subConstructor(intl, "PluralRules", 0, p, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Constructor Intl.PluralRules requires 'new'");
			var f = new JsPluralRules(protoFrom(nt, p));
			f.locale = resolveLocale(arg(a, 0));
			var opts = optObject(arg(a, 1));
			if (opts != null) optString(opts, "localeMatcher", ["lookup", "best fit"], "best fit");
			f.type = optString(opts, "type", ["cardinal", "ordinal"], "cardinal");
			f.minimumIntegerDigits = optIntRange(opts, "minimumIntegerDigits", 1, 21, 1);
			var minF = optIntRange(opts, "minimumFractionDigits", 0, 100, 0);
			var maxF = optIntRange(opts, "maximumFractionDigits", 0, 100, minF > 3 ? minF : 3);
			if (minF > maxF) return error("RangeError", "minimumFractionDigits value is out of range.");
			f.minimumFractionDigits = minF;
			f.maximumFractionDigits = maxF;
			return f;
		});
		addSupportedLocalesOf(ctor);

		inline function pr(t:Dynamic):JsPluralRules {
			if (!Std.isOfType(t, JsPluralRules)) error("TypeError", "Method Intl.PluralRules called on incompatible receiver");
			return t;
		}

		Builtins.method(p, "select", 1, (t, a, _) -> selectPlural(pr(t), Seed.numeric(arg(a, 0))));
		Builtins.method(p, "selectRange", 2, (t, a, _) -> {
			var r = pr(t);
			var s = arg(a, 0), e = arg(a, 1);
			if (same(s, undef()) || same(e, undef())) return error("TypeError", "Invalid range");
			return selectPlural(r, Seed.numeric(e));
		});
		Builtins.method(p, "resolvedOptions", 0, (t, _, _) -> {
			var f = pr(t);
			var cats = f.type == "ordinal" ? array(["few", "one", "other", "two"]) : array(["one", "other"]);
			return object(
				["locale", "type", "minimumIntegerDigits", "minimumFractionDigits", "maximumFractionDigits", "pluralCategories"],
				[f.locale, f.type, (f.minimumIntegerDigits : Float), (f.minimumFractionDigits : Float), (f.maximumFractionDigits : Float), cats]
			);
		});
	}

	static function selectPlural(f:JsPluralRules, n:Float):String {
		if (!Math.isFinite(n)) return "other";
		var absN = Math.abs(n);
		var formatted = formatDecimalDigits(absN, f.minimumIntegerDigits, f.minimumFractionDigits, f.maximumFractionDigits);
		var v = formatted.fracPart.length;
		if (f.type == "ordinal") {
			var intVal = Std.parseInt(formatted.intPart);
			if (intVal == null) return "other";
			var mod10 = intVal % 10;
			var mod100 = intVal % 100;
			if (mod10 == 1 && mod100 != 11) return "one";
			if (mod10 == 2 && mod100 != 12) return "two";
			if (mod10 == 3 && mod100 != 13) return "few";
			return "other";
		} else {
			// English cardinal: i = 1 and v = 0
			return v == 0 && formatted.intPart == "1" ? "one" : "other";
		}
	}

	// =========================================================================
	// Intl.ListFormat
	// =========================================================================

	static function setupListFormat(intl:JsObject):Void {
		var p = listFormatProto = new JsObject(Builtins.ObjectProto);
		var ctor = subConstructor(intl, "ListFormat", 0, p, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Constructor Intl.ListFormat requires 'new'");
			var f = new JsListFormat(protoFrom(nt, p));
			f.locale = resolveLocale(arg(a, 0));
			var opts = optObject(arg(a, 1));
			if (opts != null) optString(opts, "localeMatcher", ["lookup", "best fit"], "best fit");
			f.type = optString(opts, "type", ["conjunction", "disjunction", "unit"], "conjunction");
			f.style = optString(opts, "style", ["long", "short", "narrow"], "long");
			return f;
		});
		addSupportedLocalesOf(ctor);

		inline function lf(t:Dynamic):JsListFormat {
			if (!Std.isOfType(t, JsListFormat)) error("TypeError", "Method Intl.ListFormat called on incompatible receiver");
			return t;
		}

		Builtins.method(p, "format", 1, (t, a, _) -> joinParts(formatListParts(lf(t), arg(a, 0))));
		Builtins.method(p, "formatToParts", 1, (t, a, _) -> array(cast formatListParts(lf(t), arg(a, 0))));
		Builtins.method(p, "resolvedOptions", 0, (t, _, _) -> {
			var f = lf(t);
			return object(["locale", "type", "style"], [f.locale, f.type, f.style]);
		});
	}

	static function formatListParts(f:JsListFormat, listArg:Dynamic):Array<JsObject> {
		if (same(listArg, undef())) return [];
		var rawItems = toList(listArg);
		var items:Array<String> = [];
		for (v in rawItems) {
			if (!Std.isOfType(v, String)) return error("TypeError", "Iterable yielded non-string value");
			items.push(v);
		}
		var n = items.length;
		if (n == 0) return [];
		if (n == 1) return [partObj("element", items[0])];

		var pairSep = switch f.type {
			case "conjunction": f.style == "long" ? " and " : " & ";
			case "disjunction": " or ";
			case _: f.style == "narrow" ? " " : ", ";
		};
		if (n == 2) return [partObj("element", items[0]), partObj("literal", pairSep), partObj("element", items[1])];

		var midSep = f.type == "unit" && f.style == "narrow" ? " " : ", ";
		var endSep = switch f.type {
			case "conjunction": f.style == "long" ? ", and " : ", & ";
			case "disjunction": ", or ";
			case _: f.style == "narrow" ? " " : ", ";
		};
		var parts:Array<JsObject> = [];
		for (i in 0...n) {
			if (i > 0) parts.push(partObj("literal", i == n - 1 ? endSep : midSep));
			parts.push(partObj("element", items[i]));
		}
		return parts;
	}

	// =========================================================================
	// Intl.Segmenter
	// =========================================================================

	static function setupSegmenter(intl:JsObject):Void {
		var p = segmenterProto = new JsObject(Builtins.ObjectProto);
		segmentsProto = new JsObject(Builtins.ObjectProto);
		segmentIteratorProto = new JsObject(Builtins.IteratorProto);
		segmentIteratorProto.setOwn(Symbols.toStringTag, "Segmenter String Iterator", Attr.HIDDEN | Attr.READONLY);

		Builtins.method(segmentIteratorProto, "next", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsSegmentIterator)) error("TypeError", "next method called on incompatible receiver");
			var it:JsSegmentIterator = t;
			if (it.pos >= it.segments.items.length) return iterResult(undef(), true);
			var item = it.segments.items[it.pos++];
			return iterResult(makeSegmentData(item, it.segments.input, it.segments.granularity), false);
		});

		Builtins.method(segmentsProto, Symbols.iterator, 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsSegments)) error("TypeError", "Illegal invocation");
			return new JsSegmentIterator(segmentIteratorProto, t);
		});
		Builtins.method(segmentsProto, "containing", 1, (t, a, _) -> {
			if (!Std.isOfType(t, JsSegments)) error("TypeError", "Illegal invocation");
			var segs:JsSegments = t;
			var idx = same(arg(a, 0), undef()) ? 0 : Std.int(Math.ffloor(Seed.numeric(arg(a, 0))));
			if (idx < 0 || idx >= segs.input.length) return undef();
			for (item in segs.items) {
				if (idx >= item.index && idx < item.index + item.segment.length)
					return makeSegmentData(item, segs.input, segs.granularity);
			}
			return undef();
		});

		var ctor = subConstructor(intl, "Segmenter", 0, p, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Constructor Intl.Segmenter requires 'new'");
			var s = new JsSegmenter(protoFrom(nt, p));
			s.locale = resolveLocale(arg(a, 0));
			var opts = optObject(arg(a, 1));
			if (opts != null) optString(opts, "localeMatcher", ["lookup", "best fit"], "best fit");
			s.granularity = optString(opts, "granularity", ["grapheme", "word", "sentence"], "grapheme");
			return s;
		});
		addSupportedLocalesOf(ctor);

		inline function seg(t:Dynamic):JsSegmenter {
			if (!Std.isOfType(t, JsSegmenter)) error("TypeError", "Method Intl.Segmenter called on incompatible receiver");
			return t;
		}

		Builtins.method(p, "segment", 1, (t, a, _) -> {
			var s = seg(t);
			var input = Seed.text(arg(a, 0));
			return new JsSegments(segmentsProto, input, s.granularity, computeSegments(input, s.granularity));
		});
		Builtins.method(p, "resolvedOptions", 0, (t, _, _) -> {
			var s = seg(t);
			return object(["locale", "granularity"], [s.locale, s.granularity]);
		});
	}

	static function makeSegmentData(item:SegmentItem, input:String, granularity:String):JsObject {
		return granularity == "word"
			? object(["segment", "index", "input", "isWordLike"], [item.segment, (item.index : Float), input, item.isWordLike == true])
			: object(["segment", "index", "input"], [item.segment, (item.index : Float), input]);
	}

	static function isCombiningMark(c:Int):Bool {
		return (c >= 0x0300 && c <= 0x036F) || (c >= 0x1AB0 && c <= 0x1AFF) ||
			(c >= 0x1DC0 && c <= 0x1DFF) || (c >= 0x20D0 && c <= 0x20FF) ||
			(c >= 0xFE00 && c <= 0xFE0F) || (c >= 0xFE20 && c <= 0xFE2F);
	}

	static function isWordChar(c:Int):Bool {
		return isAsciiAlnum(c) || c == "_".code || (c >= 0xC0 && c <= 0x024F) || (c >= 0x0370 && c <= 0x1FFF) || (c >= 0x3040 && c <= 0x9FFF);
	}

	static function isSpaceChar(c:Int):Bool {
		return c == 32 || c == 9 || c == 10 || c == 13 || c == 0xA0;
	}

	static function computeSegments(input:String, granularity:String):Array<SegmentItem> {
		var out:Array<SegmentItem> = [];
		var len = input.length;
		if (len == 0) return out;

		switch granularity {
			case "word":
				var i = 0;
				while (i < len) {
					var start = i;
					var c = StringTools.fastCodeAt(input, i);
					if (isWordChar(c)) {
						i++;
						while (i < len) {
							var nc = StringTools.fastCodeAt(input, i);
							if (isWordChar(nc)) i++;
							else if ((nc == "'".code || nc == 0x2019) && i + 1 < len && isWordChar(StringTools.fastCodeAt(input, i + 1))) i++;
							else break;
						}
						out.push({segment: input.substr(start, i - start), index: start, isWordLike: true});
					} else if (isSpaceChar(c)) {
						i++;
						while (i < len && isSpaceChar(StringTools.fastCodeAt(input, i))) i++;
						out.push({segment: input.substr(start, i - start), index: start, isWordLike: false});
					} else {
						// Single punctuation/symbol (keep surrogate pair together)
						i++;
						if (c >= 0xD800 && c <= 0xDBFF && i < len) {
							var lo = StringTools.fastCodeAt(input, i);
							if (lo >= 0xDC00 && lo <= 0xDFFF) i++;
						}
						out.push({segment: input.substr(start, i - start), index: start, isWordLike: false});
					}
				}
			case "sentence":
				var start = 0;
				var i = 0;
				while (i < len) {
					var c = StringTools.fastCodeAt(input, i);
					i++;
					if (c == ".".code || c == "!".code || c == "?".code) {
						while (i < len) {
							var nc = StringTools.fastCodeAt(input, i);
							if (nc == "\"".code || nc == "'".code || nc == ")".code || nc == "]".code) i++;
							else break;
						}
						while (i < len && isSpaceChar(StringTools.fastCodeAt(input, i))) i++;
						out.push({segment: input.substr(start, i - start), index: start, isWordLike: null});
						start = i;
					}
				}
				if (start < len) out.push({segment: input.substr(start, len - start), index: start, isWordLike: null});
			case _: // grapheme
				var i = 0;
				while (i < len) {
					var start = i;
					var c = StringTools.fastCodeAt(input, i);
					i++;
					if (c == 13 && i < len && StringTools.fastCodeAt(input, i) == 10) {
						i++;
					} else {
						if (c >= 0xD800 && c <= 0xDBFF && i < len) {
							var lo = StringTools.fastCodeAt(input, i);
							if (lo >= 0xDC00 && lo <= 0xDFFF) i++;
						}
						while (i < len) {
							var nc = StringTools.fastCodeAt(input, i);
							if (isCombiningMark(nc)) {
								i++;
							} else if (nc == 0x200D && i + 1 < len) {
								// ZWJ joins next code point
								i++;
								var jc = StringTools.fastCodeAt(input, i);
								i++;
								if (jc >= 0xD800 && jc <= 0xDBFF && i < len) {
									var lo = StringTools.fastCodeAt(input, i);
									if (lo >= 0xDC00 && lo <= 0xDFFF) i++;
								}
							} else break;
						}
					}
					out.push({segment: input.substr(start, i - start), index: start, isWordLike: null});
				}
		}
		return out;
	}

	// =========================================================================
	// Intl.Locale
	// =========================================================================

	static final likelySubtags:Map<String, {script:String, region:String}> = [
		"en" => {script: "Latn", region: "US"},
		"fr" => {script: "Latn", region: "FR"},
		"de" => {script: "Latn", region: "DE"},
		"es" => {script: "Latn", region: "ES"},
		"it" => {script: "Latn", region: "IT"},
		"pt" => {script: "Latn", region: "BR"},
		"nl" => {script: "Latn", region: "NL"},
		"sv" => {script: "Latn", region: "SE"},
		"da" => {script: "Latn", region: "DK"},
		"nb" => {script: "Latn", region: "NO"},
		"fi" => {script: "Latn", region: "FI"},
		"pl" => {script: "Latn", region: "PL"},
		"cs" => {script: "Latn", region: "CZ"},
		"tr" => {script: "Latn", region: "TR"},
		"vi" => {script: "Latn", region: "VN"},
		"id" => {script: "Latn", region: "ID"},
		"ru" => {script: "Cyrl", region: "RU"},
		"uk" => {script: "Cyrl", region: "UA"},
		"el" => {script: "Grek", region: "GR"},
		"he" => {script: "Hebr", region: "IL"},
		"ar" => {script: "Arab", region: "EG"},
		"fa" => {script: "Arab", region: "IR"},
		"hi" => {script: "Deva", region: "IN"},
		"th" => {script: "Thai", region: "TH"},
		"ja" => {script: "Jpan", region: "JP"},
		"ko" => {script: "Kore", region: "KR"},
		"zh" => {script: "Hans", region: "CN"}
	];

	static function setupLocale(intl:JsObject):Void {
		var p = localeProto = new JsObject(Builtins.ObjectProto);
		subConstructor(intl, "Locale", 1, p, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Constructor Intl.Locale requires 'new'");
			var tagArg:Dynamic = arg(a, 0);
			var rawTag:String = if (Std.isOfType(tagArg, JsLocale)) (cast tagArg : JsLocale).toTag()
				else if (Std.isOfType(tagArg, String)) (cast tagArg : String)
				else if (isObject(tagArg)) Seed.text(tagArg)
				else return error("TypeError", "First argument to Intl.Locale constructor can't be empty or missing");
			return createLocale(protoFrom(nt, p), rawTag, arg(a, 1));
		});

		inline function loc(t:Dynamic):JsLocale {
			if (!Std.isOfType(t, JsLocale)) error("TypeError", "Method Intl.Locale called on incompatible receiver");
			return t;
		}

		Builtins.getter(p, "baseName", t -> loc(t).baseName());
		Builtins.getter(p, "language", t -> loc(t).language);
		Builtins.getter(p, "script", t -> { var s = loc(t).script; return s != null ? s : undef(); });
		Builtins.getter(p, "region", t -> { var r = loc(t).region; return r != null ? r : undef(); });
		Builtins.getter(p, "calendar", t -> { var v = loc(t).calendar; return v != null ? v : undef(); });
		Builtins.getter(p, "caseFirst", t -> { var v = loc(t).caseFirst; return v != null ? v : undef(); });
		Builtins.getter(p, "collation", t -> { var v = loc(t).collation; return v != null ? v : undef(); });
		Builtins.getter(p, "hourCycle", t -> { var v = loc(t).hourCycle; return v != null ? v : undef(); });
		Builtins.getter(p, "numberingSystem", t -> { var v = loc(t).numberingSystem; return v != null ? v : undef(); });
		Builtins.getter(p, "numeric", t -> loc(t).numeric);

		Builtins.method(p, "toString", 0, (t, _, _) -> loc(t).toTag());
		Builtins.method(p, "maximize", 0, (t, _, _) -> {
			var src = loc(t);
			var copy = cloneLocale(src);
			var likely = likelySubtags.get(copy.language);
			if (likely != null) {
				if (copy.script == null) copy.script = likely.script;
				if (copy.region == null) copy.region = likely.region;
			}
			return copy;
		});
		Builtins.method(p, "minimize", 0, (t, _, _) -> {
			var src = loc(t);
			var copy = cloneLocale(src);
			var likely = likelySubtags.get(copy.language);
			if (likely != null) {
				if (copy.script == likely.script && copy.region == likely.region) {
					copy.script = null;
					copy.region = null;
				} else if (copy.script == likely.script) {
					copy.script = null;
				}
			}
			return copy;
		});
	}

	static function cloneLocale(src:JsLocale):JsLocale {
		var c = new JsLocale(localeProto);
		c.language = src.language;
		c.script = src.script;
		c.region = src.region;
		c.variants = src.variants.copy();
		c.calendar = src.calendar;
		c.caseFirst = src.caseFirst;
		c.collation = src.collation;
		c.hourCycle = src.hourCycle;
		c.numberingSystem = src.numberingSystem;
		c.numeric = src.numeric;
		c.otherExtensions = src.otherExtensions;
		return c;
	}

	static function createLocale(proto:JsObject, rawTag:String, options:Dynamic):JsLocale {
		var canon = canonicalizeTag(rawTag);
		var loc = new JsLocale(proto);
		loc.variants = [];
		loc.numeric = false;
		loc.otherExtensions = "";

		var parts = canon.split("-");
		loc.language = parts[0];
		var idx = 1;
		if (idx < parts.length && parts[idx].length == 4 && allAlpha(parts[idx])) {
			loc.script = parts[idx++];
		}
		if (idx < parts.length && ((parts[idx].length == 2 && allAlpha(parts[idx])) || (parts[idx].length == 3 && allDigit(parts[idx])))) {
			loc.region = parts[idx++];
		}
		while (idx < parts.length && (parts[idx].length >= 5 || (parts[idx].length == 4 && isAsciiDigit(StringTools.fastCodeAt(parts[idx], 0))))) {
			loc.variants.push(parts[idx++]);
		}
		// Parse -u- Unicode extensions
		var other:Array<String> = [];
		while (idx < parts.length) {
			var s = parts[idx];
			if (s == "u") {
				idx++;
				while (idx < parts.length && parts[idx].length > 1) {
					var k = parts[idx++];
					if (k.length == 2) {
						var valParts:Array<String> = [];
						while (idx < parts.length && parts[idx].length >= 3) valParts.push(parts[idx++]);
						var val = valParts.join("-");
						switch k {
							case "ca": if (val != "") loc.calendar = val;
							case "co": if (val != "") loc.collation = val;
							case "hc": if (val != "") loc.hourCycle = val;
							case "kf": if (val != "") loc.caseFirst = val;
							case "kn": loc.numeric = val == "" || val == "true";
							case "nu": if (val != "") loc.numberingSystem = val;
							case _:
						}
					}
				}
			} else {
				other.push("-" + s);
				idx++;
				while (idx < parts.length && (s == "x" || parts[idx].length > 1)) {
					other.push("-" + parts[idx++]);
				}
			}
		}
		loc.otherExtensions = other.join("");

		// Apply options overrides
		var opts = optObject(options);
		if (opts != null) {
			var l = optString(opts, "language", null, null);
			if (l != null) {
				if (!allAlpha(l) || (l.length != 2 && l.length != 3 && (l.length < 5 || l.length > 8)))
					return error("RangeError", 'Invalid language option: $l');
				loc.language = l.toLowerCase();
			}
			var sc = optString(opts, "script", null, null);
			if (sc != null) {
				if (sc.length != 4 || !allAlpha(sc)) return error("RangeError", 'Invalid script option: $sc');
				loc.script = titleCase(sc);
			}
			var rg = optString(opts, "region", null, null);
			if (rg != null) {
				if (!((rg.length == 2 && allAlpha(rg)) || (rg.length == 3 && allDigit(rg))))
					return error("RangeError", 'Invalid region option: $rg');
				loc.region = rg.toUpperCase();
			}
			var ca = optString(opts, "calendar", null, null);
			if (ca != null) loc.calendar = ca.toLowerCase();
			var co = optString(opts, "collation", null, null);
			if (co != null) loc.collation = co.toLowerCase();
			var hc = optString(opts, "hourCycle", ["h11", "h12", "h23", "h24"], null);
			if (hc != null) loc.hourCycle = hc;
			var kf = optString(opts, "caseFirst", ["upper", "lower", "false"], null);
			if (kf != null) loc.caseFirst = kf;
			var nu = optString(opts, "numberingSystem", null, null);
			if (nu != null) loc.numberingSystem = nu.toLowerCase();
			var kn = optBool(opts, "numeric", null);
			if (kn != null) loc.numeric = kn;
		}
		return loc;
	}
}
