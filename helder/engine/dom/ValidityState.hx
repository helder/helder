package helder.engine.dom;

using StringTools;

// HTML's ValidityState (4.10.21.3) and constraint validation / microsyntax
// algorithms for form controls (number, range, date, month, week, time,
// datetime-local, email, url, color, pattern, min/max/step, required).
// Pure helder.engine.dom: no helder.js imports; JS RegExp (`v` flag) and
// WHATWG URL parser hooks are installed by helder.js.dom.Forms.setup().
@:allow(helder.engine.dom)
class ValidityState {
	// Optional JS-side hooks installed by helder.js.dom.Forms:
	// - patternMatcher(pattern, value): true = match, false = mismatch, null = invalid regex (ignored)
	// - urlValidator(value): true = valid absolute URL
	@:noCompletion public static var patternMatcher:Null<(pattern:String, value:String) -> Null<Bool>> = null;
	@:noCompletion public static var urlValidator:Null<String->Bool> = null;

	// (a script's object for this one: helder.js's bindings)
	@:noCompletion public var script:Null<Any> = null;

	public final element:Element;

	public var valueMissing(get, never):Bool;
	public var typeMismatch(get, never):Bool;
	public var patternMismatch(get, never):Bool;
	public var tooLong(get, never):Bool;
	public var tooShort(get, never):Bool;
	public var rangeUnderflow(get, never):Bool;
	public var rangeOverflow(get, never):Bool;
	public var stepMismatch(get, never):Bool;
	public var badInput(get, never):Bool;
	public var customError(get, never):Bool;
	public var valid(get, never):Bool;

	public function new(element:Element)
		this.element = element;

	function get_valueMissing():Bool
		return isValueMissing(element);

	function get_typeMismatch():Bool
		return isTypeMismatch(element);

	function get_patternMismatch():Bool
		return isPatternMismatch(element);

	function get_tooLong():Bool
		return isTooLong(element);

	function get_tooShort():Bool
		return isTooShort(element);

	function get_rangeUnderflow():Bool
		return isRangeUnderflow(element);

	function get_rangeOverflow():Bool
		return isRangeOverflow(element);

	function get_stepMismatch():Bool
		return isStepMismatch(element);

	function get_badInput():Bool
		return isBadInput(element);

	function get_customError():Bool
		return element.customValidity != "";

	function get_valid():Bool
		return !valueMissing && !typeMismatch && !patternMismatch && !tooLong && !tooShort && !rangeUnderflow && !rangeOverflow && !stepMismatch && !badInput
			&& !customError;

	// ---- Constraint validation status helpers ----

	// HTML 4.10.21.1: candidate for constraint validation
	public static function willValidate(el:Element):Bool {
		if (el.ns != Element.HTML) return false;
		if (el.disabledControl()) return false;
		if (hasDatalistAncestor(el)) return false;
		return switch el.localName {
			case "input":
				var inp:HTMLInputElement = cast el;
				switch inp.type {
					case "hidden" | "reset" | "button": false;
					case _: !el.hasAttribute("readonly");
				}
			case "textarea": !el.hasAttribute("readonly");
			case "select": true;
			case "button": Forms.type(el) == "submit";
			case _: false; // fieldset, output, object, etc. are always barred
		}
	}

	static function hasDatalistAncestor(el:Element):Bool {
		var p = el.parentElement;
		while (p != null) {
			if (p.ns == Element.HTML && p.localName == "datalist") return true;
			p = p.parentElement;
		}
		return false;
	}

	public static function validationMessage(el:Element):String {
		if (!willValidate(el)) return "";
		var v = el.validity;
		if (v.valid) return "";
		if (v.customError) return el.customValidity;
		if (v.valueMissing) return "Please fill out this field.";
		if (v.typeMismatch) return "Please enter a valid value.";
		if (v.patternMismatch) return "Please match the requested format.";
		if (v.tooLong) return "Please shorten this text.";
		if (v.tooShort) return "Please lengthen this text.";
		if (v.rangeUnderflow) return "Value is below the minimum.";
		if (v.rangeOverflow) return "Value exceeds the maximum.";
		if (v.stepMismatch) return "Please enter a valid value.";
		if (v.badInput) return "Please enter a valid value.";
		return "";
	}

	public static function checkValidity(el:Element):Bool {
		if (!willValidate(el) || el.validity.valid) return true;
		var ev = new Event("invalid", {bubbles: false, cancelable: true});
		ev.isTrusted = true;
		el.dispatch(ev);
		return false;
	}

	public static function reportValidity(el:Element):Bool
		return checkValidity(el);

	// ---- Individual validity checks ----

	static function isValueMissing(el:Element):Bool {
		if (el.ns != Element.HTML) return false;
		if (Std.isOfType(el, HTMLInputElement)) {
			var inp:HTMLInputElement = cast el;
			var t = inp.type;
			switch t {
				case "text" | "search" | "url" | "tel" | "email" | "password" | "date" | "month" | "week" | "time" | "datetime-local" | "number":
					if (!el.hasAttribute("required") || el.disabledControl() || el.hasAttribute("readonly")) return false;
					return inp.value == "";
				case "checkbox":
					return el.hasAttribute("required") && !inp.checked;
				case "radio":
					return isRadioValueMissing(inp);
				case "file":
					return el.hasAttribute("required");
				case _:
					return false;
			}
		}
		if (Std.isOfType(el, HTMLTextAreaElement)) {
			var ta:HTMLTextAreaElement = cast el;
			if (!el.hasAttribute("required") || el.disabledControl() || el.hasAttribute("readonly")) return false;
			return ta.value == "";
		}
		if (Std.isOfType(el, HTMLSelectElement)) {
			var sel:HTMLSelectElement = cast el;
			if (!el.hasAttribute("required")) return false;
			// HTML 4.10.7: placeholder label option is the first option if !multiple && displaySize == 1 && parent == select && value == ""
			var opts = sel.listOptions();
			var placeholder:Null<HTMLOptionElement> = null;
			if (!sel.multiple() && sel.displaySize() == 1 && opts.length > 0 && opts[0].parentNode == sel && opts[0].value == "")
				placeholder = opts[0];
			for (o in opts)
				if (o.selected && o != placeholder) return false;
			return true;
		}
		return false;
	}

	static function isRadioValueMissing(inp:HTMLInputElement):Bool {
		var name = inp.getAttribute("name");
		if (name == null || name == "") return false;
		var group = Forms.radioGroup(inp);
		var anyRequired = false;
		for (r in group) {
			if (r.hasAttribute("required")) anyRequired = true;
			if (r.checked) return false;
		}
		return anyRequired;
	}

	static function isTypeMismatch(el:Element):Bool {
		if (!Std.isOfType(el, HTMLInputElement)) return false;
		var inp:HTMLInputElement = cast el;
		var v = inp.value;
		if (v == "") return false;
		return switch inp.type {
			case "email":
				if (inp.hasAttribute("multiple")) {
					for (part in v.split(","))
						if (!isValidEmail(part)) return true;
					false;
				} else !isValidEmail(v);
			case "url":
				!isValidUrl(v);
			case _: false;
		}
	}

	static function isPatternMismatch(el:Element):Bool {
		if (!Std.isOfType(el, HTMLInputElement)) return false;
		var inp:HTMLInputElement = cast el;
		switch inp.type {
			case "text" | "search" | "tel" | "url" | "email" | "password":
			case _: return false;
		}
		var pat = el.getAttribute("pattern");
		if (pat == null) return false;
		var v = inp.value;
		if (v == "") return false;
		if (inp.type == "email" && el.hasAttribute("multiple")) {
			for (part in v.split(",")) {
				var m = matchPattern(pat, part);
				if (m == null) return false;
				if (!m) return true;
			}
			return false;
		}
		var m = matchPattern(pat, v);
		return m != null && !m;
	}

	static function isTooLong(el:Element):Bool {
		if (Std.isOfType(el, HTMLInputElement)) {
			var inp:HTMLInputElement = cast el;
			switch inp.type {
				case "text" | "search" | "tel" | "url" | "email" | "password":
				case _: return false;
			}
			if (!inp.dirtyValue || !inp.userEdited) return false;
			var maxLen = Element.parseNonNegativeInteger(el.getAttribute("maxlength"));
			if (maxLen == null) return false;
			return utf16Length(inp.value) > maxLen;
		}
		if (Std.isOfType(el, HTMLTextAreaElement)) {
			var ta:HTMLTextAreaElement = cast el;
			if (!ta.dirtyValue || !ta.userEdited) return false;
			var maxLen = Element.parseNonNegativeInteger(el.getAttribute("maxlength"));
			if (maxLen == null) return false;
			return utf16Length(ta.value) > maxLen;
		}
		return false;
	}

	static function isTooShort(el:Element):Bool {
		if (Std.isOfType(el, HTMLInputElement)) {
			var inp:HTMLInputElement = cast el;
			switch inp.type {
				case "text" | "search" | "tel" | "url" | "email" | "password":
				case _: return false;
			}
			if (!inp.dirtyValue || !inp.userEdited) return false;
			var v = inp.value;
			if (v == "") return false;
			var minLen = Element.parseNonNegativeInteger(el.getAttribute("minlength"));
			if (minLen == null) return false;
			return utf16Length(v) < minLen;
		}
		if (Std.isOfType(el, HTMLTextAreaElement)) {
			var ta:HTMLTextAreaElement = cast el;
			if (!ta.dirtyValue || !ta.userEdited) return false;
			var v = ta.value;
			if (v == "") return false;
			var minLen = Element.parseNonNegativeInteger(el.getAttribute("minlength"));
			if (minLen == null) return false;
			return utf16Length(v) < minLen;
		}
		return false;
	}

	static function isRangeUnderflow(el:Element):Bool {
		if (!Std.isOfType(el, HTMLInputElement)) return false;
		var inp:HTMLInputElement = cast el;
		var t = inp.type;
		if (!supportsRange(t)) return false;
		var val = parseInputNumber(t, inp.value);
		if (Math.isNaN(val)) return false;
		var minVal = minimum(inp);
		if (minVal == null) return false;
		// HTML 4.10.5.1.12 (time): reversed range min > max allows [min, 24h) U [0, max]
		if (t == "time") {
			var maxVal = maximum(inp);
			if (maxVal != null && minVal > maxVal) return val < minVal && val > maxVal;
		}
		return val < minVal;
	}

	static function isRangeOverflow(el:Element):Bool {
		if (!Std.isOfType(el, HTMLInputElement)) return false;
		var inp:HTMLInputElement = cast el;
		var t = inp.type;
		if (!supportsRange(t)) return false;
		var val = parseInputNumber(t, inp.value);
		if (Math.isNaN(val)) return false;
		var maxVal = maximum(inp);
		if (maxVal == null) return false;
		if (t == "time") {
			var minVal = minimum(inp);
			if (minVal != null && minVal > maxVal) return val < minVal && val > maxVal;
		}
		return val > maxVal;
	}

	static function isStepMismatch(el:Element):Bool {
		if (!Std.isOfType(el, HTMLInputElement)) return false;
		var inp:HTMLInputElement = cast el;
		var t = inp.type;
		if (!supportsStep(t)) return false;
		if (inp.value == "") return false;
		var val = parseInputNumber(t, inp.value);
		if (Math.isNaN(val)) return false;
		var step = allowedStep(inp);
		if (step == null) return false;
		var base = stepBase(inp);
		if (t == "number" || t == "range") {
			var rawStep = rawStepString(inp);
			var rawBase = rawStepBaseString(inp);
			return !isDecimalMultiple(inp.value, rawBase, rawStep);
		}
		return !isFloatMultiple(val - base, step);
	}

	static function isBadInput(el:Element):Bool {
		if (!Std.isOfType(el, HTMLInputElement)) return false;
		return (cast el : HTMLInputElement).hasBadInput;
	}

	// ---- Email / URL / Pattern validators ----

	// HTML 4.10.5.1.5 valid e-mail address
	public static function isValidEmail(s:String):Bool {
		var at = s.indexOf("@");
		if (at <= 0 || at == s.length - 1 || s.indexOf("@", at + 1) >= 0) return false;
		for (i in 0...at) {
			var c = s.fastCodeAt(i);
			var ok = (c >= "a".code && c <= "z".code)
				|| (c >= "A".code && c <= "Z".code)
				|| (c >= "0".code && c <= "9".code)
				|| c == ".".code || c == "!".code || c == "#".code || c == "$".code || c == "%".code
				|| c == "&".code || c == "'".code || c == "*".code || c == "+".code || c == "/".code
				|| c == "=".code || c == "?".code || c == "^".code || c == "_".code || c == "`".code
				|| c == "{".code || c == "|".code || c == "}".code || c == "~".code || c == "-".code;
			if (!ok) return false;
		}
		var labels = s.substr(at + 1).split(".");
		for (lbl in labels) {
			var n = lbl.length;
			if (n == 0 || n > 63) return false;
			if (lbl.fastCodeAt(0) == "-".code || lbl.fastCodeAt(n - 1) == "-".code) return false;
			for (i in 0...n) {
				var c = lbl.fastCodeAt(i);
				var ok = (c >= "a".code && c <= "z".code)
					|| (c >= "A".code && c <= "Z".code)
					|| (c >= "0".code && c <= "9".code)
					|| c == "-".code;
				if (!ok) return false;
			}
		}
		return true;
	}

	public static function isValidUrl(s:String):Bool {
		if (urlValidator != null) return urlValidator(s);
		var colon = s.indexOf(":");
		if (colon <= 0) return false;
		var c0 = s.fastCodeAt(0);
		if (!((c0 >= "a".code && c0 <= "z".code) || (c0 >= "A".code && c0 <= "Z".code))) return false;
		for (i in 1...colon) {
			var c = s.fastCodeAt(i);
			if (!((c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == "+".code
				|| c == "-".code || c == ".".code)) return false;
		}
		return true;
	}

	static function matchPattern(pattern:String, value:String):Null<Bool> {
		if (patternMatcher != null) return patternMatcher(pattern, value);
		return try {
			new EReg(pattern, "");
			new EReg("^(?:" + pattern + ")$", "").match(value);
		} catch (_:Dynamic) null;
	}

	// UTF-16 code unit count (Haxe strings on UTF-8 targets need surrogate pair counting for supplementary code points)
	public static function utf16Length(s:String):Int {
		var count = 0;
		var i = 0;
		var n = s.length;
		while (i < n) {
			var c = StringTools.fastCodeAt(s, i++);
			if (c > 0xFFFF) count += 2 else count += 1;
		}
		return count;
	}

	// ---- Microsyntax: ASCII whitespace, floating-point numbers ----

	public static inline function isAsciiSpace(c:Int):Bool
		return c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D || c == 0x20;

	public static function stripLineBreaks(s:String):String
		return s.replace("\r", "").replace("\n", "");

	public static function stripAsciiWhitespace(s:String):String {
		var a = 0, b = s.length;
		while (a < b && isAsciiSpace(s.fastCodeAt(a))) a++;
		while (b > a && isAsciiSpace(s.fastCodeAt(b - 1))) b--;
		return a == 0 && b == s.length ? s : s.substring(a, b);
	}

	// HTML 2.3.4.3 valid floating-point number (strict, for <input type=number> value sanitization)
	public static function isValidFloatingPoint(s:String):Bool {
		var n = s.length;
		if (n == 0) return false;
		var i = 0;
		if (s.fastCodeAt(i) == "-".code) i++;
		var intStart = i;
		while (i < n && isDigit(s.fastCodeAt(i))) i++;
		var hasInt = i > intStart;
		var hasFrac = false;
		if (i < n && s.fastCodeAt(i) == ".".code) {
			i++;
			var fracStart = i;
			while (i < n && isDigit(s.fastCodeAt(i))) i++;
			hasFrac = i > fracStart;
			if (!hasFrac) return false;
		}
		if (!hasInt && !hasFrac) return false;
		if (i < n && (s.fastCodeAt(i) == "e".code || s.fastCodeAt(i) == "E".code)) {
			i++;
			if (i < n && (s.fastCodeAt(i) == "+".code || s.fastCodeAt(i) == "-".code)) i++;
			var expStart = i;
			while (i < n && isDigit(s.fastCodeAt(i))) i++;
			if (i == expStart) return false;
		}
		if (i != n) return false;
		var f = Std.parseFloat(s);
		return Math.isFinite(f);
	}

	// HTML 2.3.4.3 rules for parsing floating-point number values (allows leading ASCII whitespace & optional '+')
	public static function parseFloatingPoint(s:Null<String>):Null<Float> {
		if (s == null) return null;
		var n = s.length, i = 0;
		while (i < n && isAsciiSpace(s.fastCodeAt(i))) i++;
		if (i >= n) return null;
		var start = i;
		var sign = 1.0;
		if (s.fastCodeAt(i) == "-".code) {
			sign = -1.0;
			i++;
		} else if (s.fastCodeAt(i) == "+".code) {
			i++;
			start = i;
		}
		var intStart = i;
		while (i < n && isDigit(s.fastCodeAt(i))) i++;
		var hasInt = i > intStart;
		var hasFrac = false;
		if (i < n && s.fastCodeAt(i) == ".".code) {
			var dot = i++;
			var fracStart = i;
			while (i < n && isDigit(s.fastCodeAt(i))) i++;
			hasFrac = i > fracStart;
			if (!hasFrac) i = dot;
		}
		if (!hasInt && !hasFrac) return null;
		if (i < n && (s.fastCodeAt(i) == "e".code || s.fastCodeAt(i) == "E".code)) {
			var ePos = i++;
			if (i < n && (s.fastCodeAt(i) == "+".code || s.fastCodeAt(i) == "-".code)) i++;
			var expStart = i;
			while (i < n && isDigit(s.fastCodeAt(i))) i++;
			if (i == expStart) i = ePos;
		}
		var sub = s.substring(start, i);
		var f = Std.parseFloat(sub);
		if (!Math.isFinite(f)) return null;
		return sign < 0 && start != intStart - 1 ? -f : (f == 0 ? 0.0 : f);
	}

	// Extract the clean decimal string from a parsed floating-point attribute (for exact decimal step checks)
	static function extractFloatString(s:Null<String>):Null<String> {
		if (s == null) return null;
		var n = s.length, i = 0;
		while (i < n && isAsciiSpace(s.fastCodeAt(i))) i++;
		if (i >= n) return null;
		var neg = false;
		if (s.fastCodeAt(i) == "-".code) {
			neg = true;
			i++;
		} else if (s.fastCodeAt(i) == "+".code) i++;
		var numStart = i;
		while (i < n && isDigit(s.fastCodeAt(i))) i++;
		var hasInt = i > numStart;
		var hasFrac = false;
		if (i < n && s.fastCodeAt(i) == ".".code) {
			var dot = i++;
			var fracStart = i;
			while (i < n && isDigit(s.fastCodeAt(i))) i++;
			hasFrac = i > fracStart;
			if (!hasFrac) i = dot;
		}
		if (!hasInt && !hasFrac) return null;
		if (i < n && (s.fastCodeAt(i) == "e".code || s.fastCodeAt(i) == "E".code)) {
			var ePos = i++;
			if (i < n && (s.fastCodeAt(i) == "+".code || s.fastCodeAt(i) == "-".code)) i++;
			var expStart = i;
			while (i < n && isDigit(s.fastCodeAt(i))) i++;
			if (i == expStart) i = ePos;
		}
		var sub = (neg ? "-" : "") + s.substring(numStart, i);
		var f = Std.parseFloat(sub);
		return Math.isFinite(f) ? sub : null;
	}

	static inline function isDigit(c:Int):Bool
		return c >= "0".code && c <= "9".code;

	static function parseDigits(s:String, from:Int, len:Int):Int {
		if (from + len > s.length) return -1;
		var v = 0;
		for (i in from...from + len) {
			var c = s.fastCodeAt(i);
			if (!isDigit(c)) return -1;
			v = v * 10 + (c - "0".code);
		}
		return v;
	}

	static function pad(v:Int, digits:Int):String {
		var s = Std.string(v);
		while (s.length < digits) s = "0" + s;
		return s;
	}

	// ---- Calendar & Date/Time microsyntaxes (HTML 2.3.5) ----

	static inline var MS_PER_DAY = 86400000.0;
	static inline var MS_PER_WEEK = 604800000.0;
	static inline var WEEK_STEP_BASE = -259200000.0; // 1969-12-29T00:00:00Z = 1970-W01

	public static function isLeapYear(y:Int):Bool
		return (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0);

	public static function daysInMonth(y:Int, m:Int):Int
		return switch m {
			case 1 | 3 | 5 | 7 | 8 | 10 | 12: 31;
			case 4 | 6 | 9 | 11: 30;
			case 2: isLeapYear(y) ? 29 : 28;
			case _: 0;
		}

	static function dayFromYear(y:Int):Float {
		var yf:Float = y;
		return 365.0 * (yf - 1970.0) + Math.ffloor((yf - 1969.0) / 4.0) - Math.ffloor((yf - 1901.0) / 100.0) + Math.ffloor((yf - 1601.0) / 400.0);
	}

	static final MONTH_STARTS = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334];

	public static function dateToMs(y:Int, m:Int, d:Int):Float {
		var days = dayFromYear(y) + MONTH_STARTS[m - 1] + (m > 2 && isLeapYear(y) ? 1 : 0) + (d - 1);
		return days * MS_PER_DAY;
	}

	static function msToYmd(ms:Float):{y:Int, m:Int, d:Int} {
		var dayNum = Math.ffloor(ms / MS_PER_DAY);
		var y = Std.int(Math.ffloor(dayNum / 365.2425)) + 1970;
		while (dayFromYear(y) > dayNum) y--;
		while (dayFromYear(y + 1) <= dayNum) y++;
		var doy = Std.int(dayNum - dayFromYear(y));
		var leap = isLeapYear(y) ? 1 : 0;
		var m = 1;
		for (i in 0...12) {
			var next = i == 11 ? 365 + leap : MONTH_STARTS[i + 1] + (i >= 1 ? leap : 0);
			if (doy < next) {
				m = i + 1;
				break;
			}
		}
		var d = doy - MONTH_STARTS[m - 1] - (m > 2 ? leap : 0) + 1;
		return {y: y, m: m, d: d};
	}

	// ISO weekday: 1=Mon .. 7=Sun
	static function isoWeekday(y:Int, m:Int, d:Int):Int {
		var dayNum = dateToMs(y, m, d) / MS_PER_DAY;
		var r = Std.int((dayNum + 3) % 7);
		return (r < 0 ? r + 7 : r) + 1;
	}

	// ISO week count in year (52 or 53): 53 iff Jan 1 is Thursday, or leap year and Jan 1 is Wednesday
	public static function weeksInYear(y:Int):Int {
		var jan1 = isoWeekday(y, 1, 1);
		return (jan1 == 4 || (jan1 == 3 && isLeapYear(y))) ? 53 : 52;
	}

	static function weekToMs(y:Int, w:Int):Float {
		// Jan 4 is always in ISO week 1; Monday of week 1 is Jan 4 - (isoWeekday(Jan 4) - 1)
		var jan4Ms = dateToMs(y, 1, 4);
		var jan4Dow = isoWeekday(y, 1, 4);
		var w1Mon = jan4Ms - (jan4Dow - 1) * MS_PER_DAY;
		return w1Mon + (w - 1) * MS_PER_WEEK;
	}

	static function msToIsoWeek(ms:Float):{y:Int, w:Int} {
		var dayNum = Math.ffloor(ms / MS_PER_DAY);
		var ymd = msToYmd(dayNum * MS_PER_DAY);
		var dow = isoWeekday(ymd.y, ymd.m, ymd.d);
		// Thursday of this ISO week determines the ISO week-year
		var thu = msToYmd((dayNum + (4 - dow)) * MS_PER_DAY);
		var isoYear = thu.y;
		var w1Mon = weekToMs(isoYear, 1) / MS_PER_DAY;
		var week = Std.int(Math.ffloor((dayNum - w1Mon) / 7)) + 1;
		return {y: isoYear, w: week};
	}

	// Parse YYYY-MM (year >= 1, 4+ digits)
	public static function parseMonth(s:String):Null<{y:Int, m:Int}> {
		var dash = s.indexOf("-");
		if (dash < 4 || s.length != dash + 3) return null;
		var y = parseDigits(s, 0, dash);
		var m = parseDigits(s, dash + 1, 2);
		if (y <= 0 || m < 1 || m > 12) return null;
		return {y: y, m: m};
	}

	// Parse YYYY-MM-DD
	public static function parseDate(s:String):Null<{y:Int, m:Int, d:Int}> {
		var dash1 = s.indexOf("-");
		if (dash1 < 4 || s.length != dash1 + 6 || s.fastCodeAt(dash1 + 3) != "-".code) return null;
		var y = parseDigits(s, 0, dash1);
		var m = parseDigits(s, dash1 + 1, 2);
		var d = parseDigits(s, dash1 + 4, 2);
		if (y <= 0 || m < 1 || m > 12 || d < 1 || d > daysInMonth(y, m)) return null;
		return {y: y, m: m, d: d};
	}

	// Parse YYYY-Www
	public static function parseWeek(s:String):Null<{y:Int, w:Int}> {
		var dash = s.indexOf("-");
		if (dash < 4 || s.length != dash + 4 || s.fastCodeAt(dash + 1) != "W".code) return null;
		var y = parseDigits(s, 0, dash);
		var w = parseDigits(s, dash + 2, 2);
		if (y <= 0 || w < 1 || w > weeksInYear(y)) return null;
		return {y: y, w: w};
	}

	// Parse HH:MM[:SS[.f[f[f]]]]
	public static function parseTime(s:String):Null<{h:Int, m:Int, sec:Int, ms:Int}> {
		var n = s.length;
		if (n < 5 || s.fastCodeAt(2) != ":".code) return null;
		var h = parseDigits(s, 0, 2);
		var m = parseDigits(s, 3, 2);
		if (h < 0 || h > 23 || m < 0 || m > 59) return null;
		if (n == 5) return {h: h, m: m, sec: 0, ms: 0};
		if (n < 8 || s.fastCodeAt(5) != ":".code) return null;
		var sec = parseDigits(s, 6, 2);
		if (sec < 0 || sec > 59) return null;
		if (n == 8) return {h: h, m: m, sec: sec, ms: 0};
		if (s.fastCodeAt(8) != ".".code) return null;
		var fracLen = n - 9;
		if (fracLen < 1 || fracLen > 3) return null;
		var frac = parseDigits(s, 9, fracLen);
		if (frac < 0) return null;
		var ms = fracLen == 1 ? frac * 100 : fracLen == 2 ? frac * 10 : frac;
		return {h: h, m: m, sec: sec, ms: ms};
	}

	// Parse YYYY-MM-DD(T| )HH:MM[:SS[.f[f[f]]]]
	public static function parseDateTimeLocal(s:String):Null<{y:Int, m:Int, d:Int, h:Int, min:Int, sec:Int, ms:Int}> {
		var sep = s.indexOf("T");
		if (sep < 0) sep = s.indexOf(" ");
		if (sep < 10) return null;
		var datePart = parseDate(s.substring(0, sep));
		if (datePart == null) return null;
		var timePart = parseTime(s.substring(sep + 1));
		if (timePart == null) return null;
		return {y: datePart.y, m: datePart.m, d: datePart.d, h: timePart.h, min: timePart.m, sec: timePart.sec, ms: timePart.ms};
	}

	public static function formatTime(h:Int, m:Int, sec:Int, ms:Int):String {
		var base = pad(h, 2) + ":" + pad(m, 2);
		if (sec == 0 && ms == 0) return base;
		base += ":" + pad(sec, 2);
		if (ms == 0) return base;
		var frac = pad(ms, 3);
		while (frac.endsWith("0")) frac = frac.substr(0, frac.length - 1);
		return base + "." + frac;
	}

	public static function formatDate(y:Int, m:Int, d:Int):String
		return pad(y, 4) + "-" + pad(m, 2) + "-" + pad(d, 2);

	public static function formatMonth(y:Int, m:Int):String
		return pad(y, 4) + "-" + pad(m, 2);

	public static function formatWeek(y:Int, w:Int):String
		return pad(y, 4) + "-W" + pad(w, 2);

	public static function formatDateTimeLocal(y:Int, m:Int, d:Int, h:Int, min:Int, sec:Int, ms:Int):String
		return formatDate(y, m, d) + "T" + formatTime(h, min, sec, ms);

	// ---- Value-to-number and number-to-value conversions (HTML 4.10.5) ----

	public static function supportsValueAsNumber(type:String):Bool
		return switch type {
			case "date" | "month" | "week" | "time" | "datetime-local" | "number" | "range": true;
			case _: false;
		}

	public static function supportsValueAsDate(type:String):Bool
		return switch type {
			case "date" | "month" | "week" | "time": true;
			case _: false;
		}

	public static function supportsRange(type:String):Bool
		return supportsValueAsNumber(type);

	public static function supportsStep(type:String):Bool
		return supportsValueAsNumber(type);

	public static function parseInputNumber(type:String, value:String):Float {
		if (value == "") return Math.NaN;
		return switch type {
			case "number" | "range":
				var f = parseFloatingPoint(value);
				f == null ? Math.NaN : f;
			case "date":
				var d = parseDate(value);
				d == null ? Math.NaN : dateToMs(d.y, d.m, d.d);
			case "month":
				var m = parseMonth(value);
				m == null ? Math.NaN : (m.y - 1970) * 12.0 + (m.m - 1);
			case "week":
				var w = parseWeek(value);
				w == null ? Math.NaN : weekToMs(w.y, w.w);
			case "time":
				var t = parseTime(value);
				t == null ? Math.NaN : ((t.h * 60 + t.m) * 60 + t.sec) * 1000.0 + t.ms;
			case "datetime-local":
				var dt = parseDateTimeLocal(value);
				dt == null ? Math.NaN : dateToMs(dt.y, dt.m, dt.d) + ((dt.h * 60 + dt.min) * 60 + dt.sec) * 1000.0 + dt.ms;
			case _: Math.NaN;
		}
	}

	public static function parseInputDateMs(type:String, value:String):Null<Float> {
		if (value == "") return null;
		return switch type {
			case "date":
				var d = parseDate(value);
				d == null ? null : dateToMs(d.y, d.m, d.d);
			case "month":
				var m = parseMonth(value);
				m == null ? null : dateToMs(m.y, m.m, 1);
			case "week":
				var w = parseWeek(value);
				w == null ? null : weekToMs(w.y, w.w);
			case "time":
				var t = parseTime(value);
				t == null ? null : ((t.h * 60 + t.m) * 60 + t.sec) * 1000.0 + t.ms;
			case _: null;
		}
	}

	public static function formatInputNumber(type:String, v:Float):String {
		if (!Math.isFinite(v)) return "";
		return switch type {
			case "number" | "range":
				formatFloat(v);
			case "date":
				if (v < dateToMs(1, 1, 1) || v > 8.64e15) return "";
				var ymd = msToYmd(v);
				if (ymd.y <= 0 || ymd.y > 275760) return "";
				formatDate(ymd.y, ymd.m, ymd.d);
			case "month":
				var total = Math.ffloor(v);
				var y = 1970 + Std.int(Math.ffloor(total / 12.0));
				var m = Std.int(total - (y - 1970) * 12.0) + 1;
				if (m <= 0) {
					m += 12;
					y--;
				}
				if (y <= 0 || y > 275760) return "";
				formatMonth(y, m);
			case "week":
				if (v < weekToMs(1, 1) || v > 8.64e15) return "";
				var iw = msToIsoWeek(v);
				if (iw.y <= 0 || iw.y > 275760) return "";
				formatWeek(iw.y, iw.w);
			case "time":
				var ms = Math.ffloor(v) % MS_PER_DAY;
				if (ms < 0) ms += MS_PER_DAY;
				var totalMs = Std.int(ms);
				var milli = totalMs % 1000;
				var totalSec = Std.int(totalMs / 1000);
				var sec = totalSec % 60;
				var totalMin = Std.int(totalSec / 60);
				var min = totalMin % 60;
				var hr = Std.int(totalMin / 60) % 24;
				formatTime(hr, min, sec, milli);
			case "datetime-local":
				if (v < dateToMs(1, 1, 1) || v > 8.64e15) return "";
				var dayMs = Math.ffloor(v / MS_PER_DAY) * MS_PER_DAY;
				var ymd = msToYmd(dayMs);
				if (ymd.y <= 0 || ymd.y > 275760) return "";
				var rem = Std.int(Math.ffloor(v - dayMs));
				var milli = rem % 1000;
				var totalSec = Std.int(rem / 1000);
				var sec = totalSec % 60;
				var totalMin = Std.int(totalSec / 60);
				var min = totalMin % 60;
				var hr = Std.int(totalMin / 60) % 24;
				formatDateTimeLocal(ymd.y, ymd.m, ymd.d, hr, min, sec, milli);
			case _: "";
		}
	}

	public static function formatInputDateMs(type:String, ms:Float):String {
		if (!Math.isFinite(ms)) return "";
		return switch type {
			case "date": formatInputNumber("date", ms);
			case "month":
				if (ms < dateToMs(1, 1, 1) || ms > 8.64e15) return "";
				var ymd = msToYmd(ms);
				if (ymd.y <= 0) return "";
				formatMonth(ymd.y, ymd.m);
			case "week": formatInputNumber("week", ms);
			case "time": formatInputNumber("time", ms);
			case _: "";
		}
	}

	// Best representation of a floating-point number (clean JS-style string without trailing .0)
	public static function formatFloat(v:Float):String {
		if (v == 0) return "0";
		var s = Std.string(v);
		if (s.endsWith(".0")) s = s.substr(0, s.length - 2);
		return s;
	}

	// ---- Range / Min / Max / Step calculations (HTML 4.10.5.3) ----

	public static function defaultStep(type:String):Float
		return switch type {
			case "time" | "datetime-local": 60.0;
			case _: 1.0;
		}

	public static function stepScaleFactor(type:String):Float
		return switch type {
			case "date": MS_PER_DAY;
			case "week": MS_PER_WEEK;
			case "time" | "datetime-local": 1000.0;
			case _: 1.0;
		}

	public static function minimum(inp:HTMLInputElement):Null<Float> {
		var t = inp.type;
		var attr = inp.getAttribute("min");
		if (attr != null) {
			var v = parseInputNumber(t, attr);
			if (!Math.isNaN(v)) return v;
		}
		return t == "range" ? 0.0 : null;
	}

	public static function maximum(inp:HTMLInputElement):Null<Float> {
		var t = inp.type;
		var attr = inp.getAttribute("max");
		if (attr != null) {
			var v = parseInputNumber(t, attr);
			if (!Math.isNaN(v)) {
				if (t == "range") {
					var mn = minimum(inp);
					if (mn != null && v < mn) return mn;
				}
				return v;
			}
		}
		if (t == "range") {
			var mn = minimum(inp);
			return mn != null && 100.0 < mn ? mn : 100.0;
		}
		return null;
	}

	public static function allowedStep(inp:HTMLInputElement):Null<Float> {
		var t = inp.type;
		var scale = stepScaleFactor(t);
		var attr = inp.getAttribute("step");
		if (attr == null) return defaultStep(t) * scale;
		if (Names.lower(attr) == "any") return null;
		var v = parseFloatingPoint(attr);
		if (v == null || v <= 0) return defaultStep(t) * scale;
		return v * scale;
	}

	public static function stepBase(inp:HTMLInputElement):Float {
		var t = inp.type;
		var minAttr = inp.getAttribute("min");
		if (minAttr != null) {
			var v = parseInputNumber(t, minAttr);
			if (!Math.isNaN(v)) return v;
		}
		var valAttr = inp.getAttribute("value");
		if (valAttr != null) {
			var v = parseInputNumber(t, valAttr);
			if (!Math.isNaN(v)) return v;
		}
		return switch t {
			case "week": WEEK_STEP_BASE;
			case "range": 0.0;
			case _: 0.0;
		}
	}

	static function rawStepString(inp:HTMLInputElement):String {
		var attr = inp.getAttribute("step");
		if (attr == null) return "1";
		var s = extractFloatString(attr);
		if (s == null) return "1";
		var f = Std.parseFloat(s);
		return f > 0 ? s : "1";
	}

	static function rawStepBaseString(inp:HTMLInputElement):String {
		var minAttr = inp.getAttribute("min");
		if (minAttr != null) {
			var s = extractFloatString(minAttr);
			if (s != null) return s;
		}
		var valAttr = inp.getAttribute("value");
		if (valAttr != null) {
			var s = extractFloatString(valAttr);
			if (s != null) return s;
		}
		return "0";
	}

	// Exact decimal multiple check: is (val - base) an integral multiple of step?
	static function isDecimalMultiple(valStr:String, baseStr:String, stepStr:String):Bool {
		var dv = parseDec(valStr);
		var db = parseDec(baseStr);
		var ds = parseDec(stepStr);
		if (dv == null || db == null || ds == null) return isFloatMultiple(Std.parseFloat(valStr) - Std.parseFloat(baseStr), Std.parseFloat(stepStr));
		// Align exponents to minExp
		var minExp = dv.exp < db.exp ? dv.exp : db.exp;
		if (ds.exp < minExp) minExp = ds.exp;
		var diffExpV = dv.exp - minExp;
		var diffExpB = db.exp - minExp;
		var diffExpS = ds.exp - minExp;
		// If exponent spread is huge, check via scaled BigDecimal-style integer digits
		if (diffExpV > 300 || diffExpB > 300 || diffExpS > 300)
			return isFloatMultiple(Std.parseFloat(valStr) - Std.parseFloat(baseStr), Std.parseFloat(stepStr));
		var vDigits = appendZeros(dv.digits, diffExpV);
		var bDigits = appendZeros(db.digits, diffExpB);
		var sDigits = appendZeros(ds.digits, diffExpS);
		var diff = decSubSigned(dv.neg, vDigits, db.neg, bDigits);
		if (diff == "0") return true;
		return decModIsZero(diff, sDigits);
	}

	static function parseDec(s:String):Null<{neg:Bool, digits:String, exp:Int}> {
		var i = 0, n = s.length;
		if (n == 0) return null;
		var neg = false;
		if (s.fastCodeAt(i) == "-".code) {
			neg = true;
			i++;
		} else if (s.fastCodeAt(i) == "+".code) i++;
		var buf = new StringBuf();
		var fracCount = 0;
		var inFrac = false;
		while (i < n) {
			var c = s.fastCodeAt(i);
			if (isDigit(c)) {
				buf.addChar(c);
				if (inFrac) fracCount++;
				i++;
			} else if (c == ".".code && !inFrac) {
				inFrac = true;
				i++;
			} else break;
		}
		var exp = -fracCount;
		if (i < n && (s.fastCodeAt(i) == "e".code || s.fastCodeAt(i) == "E".code)) {
			i++;
			var eNeg = false;
			if (i < n && s.fastCodeAt(i) == "-".code) {
				eNeg = true;
				i++;
			} else if (i < n && s.fastCodeAt(i) == "+".code) i++;
			var ev = 0;
			while (i < n && isDigit(s.fastCodeAt(i))) {
				ev = ev * 10 + (s.fastCodeAt(i++) - "0".code);
				if (ev > 10000) return null;
			}
			exp += eNeg ? -ev : ev;
		}
		var d = stripLeadingZeros(buf.toString());
		if (d == "0") return {neg: false, digits: "0", exp: 0};
		return {neg: neg, digits: d, exp: exp};
	}

	static function stripLeadingZeros(s:String):String {
		var i = 0;
		while (i < s.length - 1 && s.fastCodeAt(i) == "0".code) i++;
		return i == 0 ? s : s.substr(i);
	}

	static function appendZeros(s:String, count:Int):String {
		if (s == "0" || count <= 0) return s;
		var b = new StringBuf();
		b.add(s);
		for (_ in 0...count) b.addChar("0".code);
		return b.toString();
	}

	static function decCmp(a:String, b:String):Int {
		if (a.length != b.length) return a.length - b.length;
		for (i in 0...a.length) {
			var d = a.fastCodeAt(i) - b.fastCodeAt(i);
			if (d != 0) return d;
		}
		return 0;
	}

	static function decAdd(a:String, b:String):String {
		var i = a.length - 1, j = b.length - 1, carry = 0;
		var out:Array<Int> = [];
		while (i >= 0 || j >= 0 || carry > 0) {
			var sum = carry + (i >= 0 ? a.fastCodeAt(i--) - "0".code : 0) + (j >= 0 ? b.fastCodeAt(j--) - "0".code : 0);
			out.push(sum % 10);
			carry = Std.int(sum / 10);
		}
		var sb = new StringBuf();
		var k = out.length;
		while (--k >= 0) sb.addChar("0".code + out[k]);
		return stripLeadingZeros(sb.toString());
	}

	// Assumes a >= b
	static function decSubAbs(a:String, b:String):String {
		var i = a.length - 1, j = b.length - 1, borrow = 0;
		var out:Array<Int> = [];
		while (i >= 0) {
			var d = (a.fastCodeAt(i--) - "0".code) - borrow - (j >= 0 ? b.fastCodeAt(j--) - "0".code : 0);
			if (d < 0) {
				d += 10;
				borrow = 1;
			} else borrow = 0;
			out.push(d);
		}
		var sb = new StringBuf();
		var k = out.length;
		while (--k >= 0) sb.addChar("0".code + out[k]);
		return stripLeadingZeros(sb.toString());
	}

	// Returns |a - b| as non-negative digit string
	static function decSubSigned(aNeg:Bool, a:String, bNeg:Bool, b:String):String {
		if (aNeg != bNeg) return decAdd(a, b);
		var c = decCmp(a, b);
		return c == 0 ? "0" : c > 0 ? decSubAbs(a, b) : decSubAbs(b, a);
	}

	// Returns true iff big decimal integer a is divisible by b (b > 0)
	static function decModIsZero(a:String, b:String):Bool {
		if (b == "0") return false;
		if (a == "0") return true;
		if (decCmp(a, b) < 0) return false;
		// Long division in decimal
		var rem = "";
		for (i in 0...a.length) {
			rem = stripLeadingZeros(rem + a.charAt(i));
			while (decCmp(rem, b) >= 0) rem = decSubAbs(rem, b);
		}
		return rem == "0";
	}

	static function isFloatMultiple(diff:Float, step:Float):Bool {
		if (step <= 0 || !Math.isFinite(diff) || !Math.isFinite(step)) return false;
		var rem = Math.abs(diff) % step;
		var eps = step * 1e-9;
		return rem <= eps || Math.abs(rem - step) <= eps;
	}

	// ---- Value Sanitization Algorithm per HTML 4.10.5 ----

	public static function sanitizeInputValue(inp:HTMLInputElement, raw:String):String {
		return switch inp.type {
			case "text" | "search" | "tel" | "password":
				stripLineBreaks(raw);
			case "url":
				stripAsciiWhitespace(stripLineBreaks(raw));
			case "email":
				var s = stripLineBreaks(raw);
				if (inp.hasAttribute("multiple")) {
					[for (part in s.split(",")) stripAsciiWhitespace(part)].join(",");
				} else stripAsciiWhitespace(s);
			case "number":
				isValidFloatingPoint(raw) ? raw : "";
			case "range":
				sanitizeRange(inp, raw);
			case "color":
				sanitizeColorForInput(inp, raw);
			case "date":
				parseDate(raw) != null ? raw : "";
			case "month":
				parseMonth(raw) != null ? raw : "";
			case "week":
				parseWeek(raw) != null ? raw : "";
			case "time":
				parseTime(raw) != null ? raw : "";
			case "datetime-local":
				var dt = parseDateTimeLocal(raw);
				dt == null ? "" : formatDateTimeLocal(dt.y, dt.m, dt.d, dt.h, dt.min, dt.sec, dt.ms);
			case _: raw;
		}
	}

	// HTML 4.10.5.1.14 Range state value sanitization:
	// default value, clamp to [min, max], and snap to nearest allowed step (rounding up on tie)
	public static function sanitizeRange(inp:HTMLInputElement, raw:String):String {
		var mn = minimum(inp);
		if (mn == null) mn = 0.0;
		var mx = maximum(inp);
		if (mx == null) mx = 100.0;
		var v:Float;
		if (isValidFloatingPoint(raw)) {
			v = Std.parseFloat(raw);
		} else {
			v = mx < mn ? mn : mn + (mx - mn) / 2.0;
		}
		if (v < mn) v = mn;
		if (v > mx) v = mx;
		var step = allowedStep(inp);
		if (step != null && step > 0) {
			var base = stepBase(inp);
			var steps = (v - base) / step;
			var low = base + Math.ffloor(steps) * step;
			var high = base + Math.fceil(steps) * step;
			// Clean floating-point noise on snapped candidates
			low = cleanFloat(low);
			high = cleanFloat(high);
			if (high <= mx && (low < mn || (high - v) <= (v - low) + step * 1e-12)) v = high;
			else if (low >= mn) v = low;
		}
		return formatFloat(cleanFloat(v));
	}

	static function cleanFloat(v:Float):Float {
		if (!Math.isFinite(v) || v == 0) return 0.0;
		var av = Math.abs(v);
		if (av < 1e3) {
			// Snap tiny float drift (e.g. 5.3 + 1.0 = 6.300000000000001 -> 6.3)
			var rounded = Math.fround(v * 1e12) / 1e12;
			return Math.abs(v - rounded) < 1e-11 * Math.max(1.0, av) ? rounded : v;
		}
		var nearest = Math.fround(v);
		return Math.abs(v - nearest) < 1e-9 * av ? nearest : v;
	}

	// HTML 4.10.5.1.15 Color state value sanitization (supports alpha & colorspace: limited-srgb / display-p3)
	public static function sanitizeColor(raw:String):String
		return sanitizeColorEx(raw, false, false);

	public static function sanitizeColorForInput(inp:HTMLInputElement, raw:String):String {
		var allowAlpha = inp.hasAttribute("alpha");
		var isP3 = Names.lower(inp.getAttribute("colorspace") ?? "") == "display-p3";
		return sanitizeColorEx(raw, isP3, allowAlpha);
	}

	static function sanitizeColorEx(raw:String, targetP3:Bool, allowAlpha:Bool):String {
		var parsed = parseCssColor(raw);
		var isP3 = parsed.isP3;
		var r = parsed.r, g = parsed.g, b = parsed.b;
		var a = allowAlpha ? Math.max(0.0, Math.min(1.0, parsed.a)) : 1.0;

		if (isP3 != targetP3) {
			var lr = toLinearSrgb(r), lg = toLinearSrgb(g), lb = toLinearSrgb(b);
			if (targetP3) {
				// linear sRGB -> linear Display-P3
				r = fromLinearSrgb(0.8224619687143625 * lr + 0.17753803128563772 * lg);
				g = fromLinearSrgb(0.033194198850961525 * lr + 0.9668058011490378 * lg);
				b = fromLinearSrgb(0.017082630721120026 * lr + 0.0723974406639634 * lg + 0.9105199286149165 * lb);
			} else {
				// linear Display-P3 -> linear sRGB
				r = fromLinearSrgb(1.2249401762805594 * lr - 0.22494017628055993 * lg);
				g = fromLinearSrgb(-0.042056954709688045 * lr + 1.0420569547096885 * lg);
				b = fromLinearSrgb(-0.019637554590334425 * lr - 0.07863604555063185 * lg + 1.098273600140966 * lb);
			}
		}

		if (!targetP3) {
			r = Math.max(0.0, Math.min(1.0, r));
			g = Math.max(0.0, Math.min(1.0, g));
			b = Math.max(0.0, Math.min(1.0, b));
			if (!allowAlpha) {
				return hexRgb(Math.round(r * 255.0), Math.round(g * 255.0), Math.round(b * 255.0));
			}
		}
		var space = targetP3 ? "display-p3" : "srgb";
		var fr = formatColorChannel(r), fg = formatColorChannel(g), fb = formatColorChannel(b);
		if (!allowAlpha || a >= 1.0 - 1e-7) {
			return "color(" + space + " " + fr + " " + fg + " " + fb + ")";
		}
		return "color(" + space + " " + fr + " " + fg + " " + fb + " / " + formatColorChannel(a) + ")";
	}

	static function toLinearSrgb(c:Float):Float {
		var sign = c < 0 ? -1.0 : 1.0;
		var abs = Math.abs(c);
		return abs <= 0.04045 ? c / 12.92 : sign * Math.pow((abs + 0.055) / 1.055, 2.4);
	}

	static function fromLinearSrgb(c:Float):Float {
		var sign = c < 0 ? -1.0 : 1.0;
		var abs = Math.abs(c);
		return abs <= 0.0031308 ? 12.92 * c : sign * (1.055 * Math.pow(abs, 1.0 / 2.4) - 0.055);
	}

	static function formatColorChannel(v:Float):String {
		if (!Math.isFinite(v) || Math.abs(v) < 1e-7) return "0";
		var r6 = Math.fround(v * 1e6) / 1e6;
		if (Math.abs(r6) < 1e-7) return "0";
		if (Math.abs(r6 - Math.fround(r6)) < 1e-7) return Std.string(Std.int(Math.fround(r6)));
		var s = Std.string(r6);
		if (s.indexOf(".") >= 0 && s.indexOf("e") < 0 && s.indexOf("E") < 0) {
			while (s.endsWith("0")) s = s.substr(0, s.length - 1);
			if (s.endsWith(".")) s = s.substr(0, s.length - 1);
		}
		return s;
	}

	static function parseCssColor(raw:String):{isP3:Bool, r:Float, g:Float, b:Float, a:Float} {
		var fallback = {isP3: false, r: 0.0, g: 0.0, b: 0.0, a: 1.0};
		var s = Names.lower(stripAsciiWhitespace(raw));
		if (s.length == 0) return fallback;
		// Hex formats: #rrggbb, #rgb, #rrggbbaa, #rgba
		if (s.fastCodeAt(0) == "#".code) {
			if (s.length == 7 || s.length == 9) {
				for (i in 1...s.length) if (!isHex(s.fastCodeAt(i))) return fallback;
				var r = hexByte(s, 1) / 255.0;
				var g = hexByte(s, 3) / 255.0;
				var b = hexByte(s, 5) / 255.0;
				var a = s.length == 9 ? hexByte(s, 7) / 255.0 : 1.0;
				return {isP3: false, r: r, g: g, b: b, a: a};
			}
			if (s.length == 4 || s.length == 5) {
				for (i in 1...s.length) if (!isHex(s.fastCodeAt(i))) return fallback;
				var r = (hexVal(s.fastCodeAt(1)) * 17) / 255.0;
				var g = (hexVal(s.fastCodeAt(2)) * 17) / 255.0;
				var b = (hexVal(s.fastCodeAt(3)) * 17) / 255.0;
				var a = s.length == 5 ? (hexVal(s.fastCodeAt(4)) * 17) / 255.0 : 1.0;
				return {isP3: false, r: r, g: g, b: b, a: a};
			}
			return fallback;
		}
		if (s == "transparent") return {isP3: false, r: 0.0, g: 0.0, b: 0.0, a: 0.0};
		// Named CSS colors
		var named = NAMED_COLORS.get(s);
		if (named != null) {
			return {isP3: false, r: hexByte(named, 1) / 255.0, g: hexByte(named, 3) / 255.0, b: hexByte(named, 5) / 255.0, a: 1.0};
		}
		// color(srgb|display-p3 r g b [/ a])
		if (s.startsWith("color(") && s.endsWith(")")) {
			var inner = s.substring(6, s.length - 1).replace("/", " / ");
			var parts = [for (p in inner.split(" ")) if (p != "") p];
			if (parts.length >= 4 && (parts[0] == "srgb" || parts[0] == "display-p3")) {
				var c1 = parseColorComp(parts[1]), c2 = parseColorComp(parts[2]), c3 = parseColorComp(parts[3]);
				if (c1 != null && c2 != null && c3 != null) {
					var a = 1.0;
					if (parts.length == 4) {
						return {isP3: parts[0] == "display-p3", r: c1, g: c2, b: c3, a: a};
					} else if (parts.length == 6 && parts[4] == "/") {
						var pa = parseAlphaComp(parts[5]);
						if (pa != null) return {isP3: parts[0] == "display-p3", r: c1, g: c2, b: c3, a: pa};
					}
				}
			}
			return fallback;
		}
		// rgb(...) / rgba(...)
		if ((s.startsWith("rgb(") || s.startsWith("rgba(")) && s.endsWith(")")) {
			var inner = s.substring(s.indexOf("(") + 1, s.length - 1).replace("/", " ").replace(",", " ");
			var parts = [for (p in inner.split(" ")) if (p != "") p];
			if (parts.length == 3 || parts.length == 4) {
				var r = parseRgbFloat(parts[0]), g = parseRgbFloat(parts[1]), b = parseRgbFloat(parts[2]);
				var a = parts.length == 4 ? parseAlphaComp(parts[3]) : 1.0;
				if (r != null && g != null && b != null && a != null) return {isP3: false, r: r, g: g, b: b, a: a};
			}
			return fallback;
		}
		// hsl(...) / hsla(...)
		if ((s.startsWith("hsl(") || s.startsWith("hsla(")) && s.endsWith(")")) {
			var inner = s.substring(s.indexOf("(") + 1, s.length - 1).replace("/", " ").replace(",", " ");
			var parts = [for (p in inner.split(" ")) if (p != "") p];
			if (parts.length == 3 || parts.length == 4) {
				var h = parseHue(parts[0]), sat = parsePercentOrNum(parts[1]), l = parsePercentOrNum(parts[2]);
				var a = parts.length == 4 ? parseAlphaComp(parts[3]) : 1.0;
				if (h != null && sat != null && l != null && a != null) {
					var rgb = hslToRgbFloat(h, sat, l);
					return {isP3: false, r: rgb.r, g: rgb.g, b: rgb.b, a: a};
				}
			}
			return fallback;
		}
		return fallback;
	}

	static inline function isHex(c:Int):Bool
		return (c >= "0".code && c <= "9".code) || (c >= "a".code && c <= "f".code) || (c >= "A".code && c <= "F".code);

	static inline function hexVal(c:Int):Int
		return c >= "0".code && c <= "9".code ? c - "0".code : c >= "a".code && c <= "f".code ? c - "a".code + 10 : c - "A".code + 10;

	static inline function hexByte(s:String, i:Int):Int
		return hexVal(s.fastCodeAt(i)) * 16 + hexVal(s.fastCodeAt(i + 1));

	static function parseStrictCssFloat(s:String):Null<Float> {
		if (s.length == 0) return null;
		var i = 0, n = s.length;
		if (s.fastCodeAt(i) == "+".code || s.fastCodeAt(i) == "-".code) i++;
		var d1 = i;
		while (i < n && isDigit(s.fastCodeAt(i))) i++;
		var hasInt = i > d1;
		var hasFrac = false;
		if (i < n && s.fastCodeAt(i) == ".".code) {
			i++;
			var d2 = i;
			while (i < n && isDigit(s.fastCodeAt(i))) i++;
			hasFrac = i > d2;
		}
		if (!hasInt && !hasFrac) return null;
		if (i < n && (s.fastCodeAt(i) == "e".code || s.fastCodeAt(i) == "E".code)) {
			i++;
			if (i < n && (s.fastCodeAt(i) == "+".code || s.fastCodeAt(i) == "-".code)) i++;
			var d3 = i;
			while (i < n && isDigit(s.fastCodeAt(i))) i++;
			if (i == d3) return null;
		}
		if (i != n) return null;
		var f = Std.parseFloat(s);
		return Math.isFinite(f) ? f : null;
	}

	static function parseColorComp(s:String):Null<Float> {
		if (s == "none") return 0.0;
		var pct = s.endsWith("%");
		var f = parseStrictCssFloat(pct ? s.substr(0, s.length - 1) : s);
		if (f == null) return null;
		return pct ? f / 100.0 : f;
	}

	static function parseAlphaComp(s:String):Null<Float> {
		var f = parseColorComp(s);
		return f == null ? null : Math.max(0.0, Math.min(1.0, f));
	}

	static function parseRgbFloat(s:String):Null<Float> {
		if (s == "none") return 0.0;
		var pct = s.endsWith("%");
		var f = parseStrictCssFloat(pct ? s.substr(0, s.length - 1) : s);
		if (f == null) return null;
		var v = pct ? f / 100.0 : f / 255.0;
		return Math.max(0.0, Math.min(1.0, v));
	}

	static function parseHue(s:String):Null<Float> {
		if (s == "none") return 0.0;
		var scale = 1.0;
		if (s.endsWith("deg")) s = s.substr(0, s.length - 3)
		else if (s.endsWith("grad")) { s = s.substr(0, s.length - 4); scale = 0.9; }
		else if (s.endsWith("rad")) { s = s.substr(0, s.length - 3); scale = 180.0 / Math.PI; }
		else if (s.endsWith("turn")) { s = s.substr(0, s.length - 4); scale = 360.0; }
		var f = parseStrictCssFloat(s);
		if (f == null) return null;
		var deg = (f * scale) % 360.0;
		return deg < 0 ? deg + 360.0 : deg;
	}

	static function parsePercentOrNum(s:String):Null<Float> {
		if (s == "none") return 0.0;
		if (s.endsWith("%")) s = s.substr(0, s.length - 1);
		var f = parseStrictCssFloat(s);
		if (f == null) return null;
		return Math.max(0.0, Math.min(100.0, f)) / 100.0;
	}

	static function hslToRgbFloat(h:Float, s:Float, l:Float):{r:Float, g:Float, b:Float} {
		var c = (1.0 - Math.abs(2.0 * l - 1.0)) * s;
		var x = c * (1.0 - Math.abs(((h / 60.0) % 2.0) - 1.0));
		var m = l - c / 2.0;
		var r = 0.0, g = 0.0, b = 0.0;
		if (h < 60) { r = c; g = x; }
		else if (h < 120) { r = x; g = c; }
		else if (h < 180) { g = c; b = x; }
		else if (h < 240) { g = x; b = c; }
		else if (h < 300) { r = x; b = c; }
		else { r = c; b = x; }
		return {r: Math.max(0.0, Math.min(1.0, r + m)), g: Math.max(0.0, Math.min(1.0, g + m)), b: Math.max(0.0, Math.min(1.0, b + m))};
	}

	static function hexRgb(r:Int, g:Int, b:Int):String {
		inline function h2(v:Int):String {
			var clamped = v < 0 ? 0 : v > 255 ? 255 : v;
			return StringTools.hex(clamped, 2).toLowerCase();
		}
		return "#" + h2(r) + h2(g) + h2(b);
	}

	static final NAMED_COLORS:Map<String, String> = [
		"aliceblue" => "#f0f8ff", "antiquewhite" => "#faebd7", "aqua" => "#00ffff", "aquamarine" => "#7fffd4",
		"azure" => "#f0ffff", "beige" => "#f5f5dc", "bisque" => "#ffe4c4", "black" => "#000000",
		"blanchedalmond" => "#ffebcd", "blue" => "#0000ff", "blueviolet" => "#8a2be2", "brown" => "#a52a2a",
		"burlywood" => "#deb887", "cadetblue" => "#5f9ea0", "chartreuse" => "#7fff00", "chocolate" => "#d2691e",
		"coral" => "#ff7f50", "cornflowerblue" => "#6495ed", "cornsilk" => "#fff8dc", "crimson" => "#dc143c",
		"cyan" => "#00ffff", "darkblue" => "#00008b", "darkcyan" => "#008b8b", "darkgoldenrod" => "#b8860b",
		"darkgray" => "#a9a9a9", "darkgreen" => "#006400", "darkgrey" => "#a9a9a9", "darkkhaki" => "#bdb76b",
		"darkmagenta" => "#8b008b", "darkolivegreen" => "#556b2f", "darkorange" => "#ff8c00", "darkorchid" => "#9932cc",
		"darkred" => "#8b0000", "darksalmon" => "#e9967a", "darkseagreen" => "#8fbc8f", "darkslateblue" => "#483d8b",
		"darkslategray" => "#2f4f4f", "darkslategrey" => "#2f4f4f", "darkturquoise" => "#00ced1", "darkviolet" => "#9400d3",
		"deeppink" => "#ff1493", "deepskyblue" => "#00bfff", "dimgray" => "#696969", "dimgrey" => "#696969",
		"dodgerblue" => "#1e90ff", "firebrick" => "#b22222", "floralwhite" => "#fffaf0", "forestgreen" => "#228b22",
		"fuchsia" => "#ff00ff", "gainsboro" => "#dcdcdc", "ghostwhite" => "#f8f8ff", "gold" => "#ffd700",
		"goldenrod" => "#daa520", "gray" => "#808080", "green" => "#008000", "greenyellow" => "#adff2f",
		"grey" => "#808080", "honeydew" => "#f0fff0", "hotpink" => "#ff69b4", "indianred" => "#cd5c5c",
		"indigo" => "#4b0082", "ivory" => "#fffff0", "khaki" => "#f0e68c", "lavender" => "#e6e6fa",
		"lavenderblush" => "#fff0f5", "lawngreen" => "#7cfc00", "lemonchiffon" => "#fffacd", "lightblue" => "#add8e6",
		"lightcoral" => "#f08080", "lightcyan" => "#e0ffff", "lightgoldenrodyellow" => "#fafad2", "lightgray" => "#d3d3d3",
		"lightgreen" => "#90ee90", "lightgrey" => "#d3d3d3", "lightpink" => "#ffb6c1", "lightsalmon" => "#ffa07a",
		"lightseagreen" => "#20b2aa", "lightskyblue" => "#87cefa", "lightslategray" => "#778899", "lightslategrey" => "#778899",
		"lightsteelblue" => "#b0c4de", "lightyellow" => "#ffffe0", "lime" => "#00ff00", "limegreen" => "#32cd32",
		"linen" => "#faf0e6", "magenta" => "#ff00ff", "maroon" => "#800000", "mediumaquamarine" => "#66cdaa",
		"mediumblue" => "#0000cd", "mediumorchid" => "#ba55d3", "mediumpurple" => "#9370db", "mediumseagreen" => "#3cb371",
		"mediumslateblue" => "#7b68ee", "mediumspringgreen" => "#00fa9a", "mediumturquoise" => "#48d1cc", "mediumvioletred" => "#c71585",
		"midnightblue" => "#191970", "mintcream" => "#f5fffa", "mistyrose" => "#ffe4e1", "moccasin" => "#ffe4b5",
		"navajowhite" => "#ffdead", "navy" => "#000080", "oldlace" => "#fdf5e6", "olive" => "#808000",
		"olivedrab" => "#6b8e23", "orange" => "#ffa500", "orangered" => "#ff4500", "orchid" => "#da70d6",
		"palegoldenrod" => "#eee8aa", "palegreen" => "#98fb98", "paleturquoise" => "#afeeee", "palevioletred" => "#db7093",
		"papayawhip" => "#ffefd5", "peachpuff" => "#ffdab9", "peru" => "#cd853f", "pink" => "#ffc0cb",
		"plum" => "#dda0dd", "powderblue" => "#b0e0e6", "purple" => "#800080", "rebeccapurple" => "#663399",
		"red" => "#ff0000", "rosybrown" => "#bc8f8f", "royalblue" => "#4169e1", "saddlebrown" => "#8b4513",
		"salmon" => "#fa8072", "sandybrown" => "#f4a460", "seagreen" => "#2e8b57", "seashell" => "#fff5ee",
		"sienna" => "#a0522d", "silver" => "#c0c0c0", "skyblue" => "#87ceeb", "slateblue" => "#6a5acd",
		"slategray" => "#708090", "slategrey" => "#708090", "snow" => "#fffafa", "springgreen" => "#00ff7f",
		"steelblue" => "#4682b4", "tan" => "#d2b48c", "teal" => "#008080", "thistle" => "#d8bfd8",
		"tomato" => "#ff6347", "turquoise" => "#40e0d0", "violet" => "#ee82ee", "wheat" => "#f5deb3",
		"white" => "#ffffff", "whitesmoke" => "#f5f5f5", "yellow" => "#ffff00", "yellowgreen" => "#9acd32",
		// CSS Color 4 system colors (and deprecated system colors)
		"accentcolor" => "#007aff", "accentcolortext" => "#ffffff", "activetext" => "#ff0000",
		"buttonborder" => "#767676", "buttonface" => "#efefef", "buttontext" => "#000000",
		"canvas" => "#ffffff", "canvastext" => "#000000", "field" => "#ffffff", "fieldtext" => "#000000",
		"graytext" => "#6d6d6d", "highlight" => "#3390ff", "highlighttext" => "#ffffff",
		"linktext" => "#0000ee", "mark" => "#ffff00", "marktext" => "#000000",
		"selecteditem" => "#3390ff", "selecteditemtext" => "#ffffff", "visitedtext" => "#551a8b",
		"activeborder" => "#b4b4b4", "activecaption" => "#99b4d1", "appworkspace" => "#ababab",
		"background" => "#000000", "buttonhighlight" => "#ffffff", "buttonshadow" => "#a0a0a0",
		"captiontext" => "#000000", "inactiveborder" => "#f4f7fc", "inactivecaption" => "#bfcddb",
		"inactivecaptiontext" => "#000000", "infobackground" => "#ffffe1", "infotext" => "#000000",
		"menu" => "#f0f0f0", "menutext" => "#000000", "scrollbar" => "#c8c8c8",
		"threeddarkshadow" => "#696969", "threedface" => "#f0f0f0", "threedhighlight" => "#ffffff",
		"threedlightshadow" => "#e3e3e3", "threedshadow" => "#a0a0a0",
		"window" => "#ffffff", "windowframe" => "#646464", "windowtext" => "#000000"
	];

	// ---- Stepping algorithm (HTML 4.10.5.4 stepUp / stepDown) ----

	public static function stepControl(inp:HTMLInputElement, n:Int) {
		var t = inp.type;
		if (!supportsStep(t))
			throw new DOMException("This form element does not support stepping.", "InvalidStateError");
		var step = allowedStep(inp);
		if (step == null)
			throw new DOMException("This form element does not have an allowed value step.", "InvalidStateError");
		var mn = minimum(inp);
		var mx = maximum(inp);
		var base = stepBase(inp);
		if (mn != null && mx != null && mn > mx) return;
		if (mn != null && mx != null) {
			var firstAllowed = base + Math.fceil((mn - base) / step - 1e-12) * step;
			if (firstAllowed > mx + step * 1e-12) return;
		}
		var hadValue = inp.value != "";
		var parsed = parseInputNumber(t, inp.value);
		var valueBeforeStepping = Math.isNaN(parsed) ? Math.NaN : parsed;
		var val = Math.isNaN(parsed) ? 0.0 : parsed;
		if (n == 0) {
			if (!hadValue || Math.isNaN(parsed)) {
				// Step 0 on empty input snaps 0 to allowed value (or min if 0 < min)
			} else {
				return;
			}
		}
		var delta = step * n;
		var mismatched = !isFloatMultiple(val - base, step);
		if (hadValue && !Math.isNaN(parsed) && mismatched) {
			// HTML 4.10.5.4 step 8: align mismatched value first
			if (n > 0) {
				val = base + Math.fceil((val - base) / step) * step;
				if (n > 1) val += step * (n - 1);
			} else if (n < 0) {
				val = base + Math.ffloor((val - base) / step) * step;
				if (n < -1) val += step * (n + 1);
			}
		} else {
			if (!hadValue || Math.isNaN(parsed)) {
				// Empty input: start from 0 (or stepBase for week/date where 0 may not align)
				var start = (t == "week" && !hadValue) ? base : 0.0;
				val = start + delta;
				if (!isFloatMultiple(val - base, step)) {
					val = n >= 0 ? base + Math.fceil((val - base) / step) * step : base + Math.ffloor((val - base) / step) * step;
				}
			} else {
				val += delta;
			}
		}
		// Step 11: clamp to [min, max] at allowed step boundaries
		if (mn != null && val < mn) {
			val = base + Math.fceil((mn - base) / step - 1e-12) * step;
		}
		if (mx != null && val > mx) {
			val = base + Math.ffloor((mx - base) / step + 1e-12) * step;
		}
		// For time without explicit min/max, wrap within 24h (0 .. 86400000)
		if (t == "time" && mn == null && mx == null) {
			val = val % MS_PER_DAY;
			if (val < 0) val += MS_PER_DAY;
		}
		val = cleanFloat(val);
		// Step 12: never move in opposite direction of requested step
		if (!Math.isNaN(valueBeforeStepping)) {
			if (n < 0 && valueBeforeStepping < val) return;
			if (n > 0 && valueBeforeStepping > val) return;
		}
		var formatted = formatInputNumber(t, val);
		if (formatted != "") inp.value = formatted;
	}
}
