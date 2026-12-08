package helder.engine.css;

import helder.core.css.Css;
import helder.engine.dom.Element;

using StringTools;

// An element's id, class, and tokenized class list as CSS selector matching
// reads them. Cached directly on Element (maintained on the main thread when
// attributes are mutated or synced before parallel matching), so matching and
// CssParallel worker threads perform pure read-only field loads with zero
// slot-table scans, zero Document.version invalidations, and zero data races.
class CssReads {
	static final EMPTY:Array<String> = [];

	#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
	static var parallel = false;

	@:allow(helder.engine.css) static inline function enterParallel()
		parallel = true;

	@:allow(helder.engine.css) static inline function leaveParallel()
		parallel = false;
	#end

	public static inline function id(el:Element):Null<String>
		return (el._icState & Element.IC_DIRTY) == 0 ? el._cachedId : syncId(el);

	public static inline function className(el:Element):Null<String>
		return (el._icState & Element.IC_DIRTY) == 0 ? el._cachedClass : syncClass(el);

	// An element's tag and classes as bits, two a name (bits), kept above _icState's flags while its tokens are
	// ready: a compound that needs one it lacks (CssSelector.needs) cannot match it. All of them where a worker
	// met an element not read before.
	public static inline function mask(el:Element):Int {
		var st = el._icState;
		return (st & (Element.IC_DIRTY | Element.IC_TOKENS_READY)) == Element.IC_TOKENS_READY ? st : readMask(el);
	}

	static function readMask(el:Element):Int {
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (parallel) return -1;
		#end
		prepareTokens(el);
		return el._icState;
	}

	static inline var MASK_FROM = 6;
	static inline var MASK_BITS = 25;
	static inline var FLAGS = (1 << MASK_FROM) - 1;

	public static inline function bits(hash:Int):Int
		return 1 << MASK_FROM + (hash & 0x7FFF) % MASK_BITS | 1 << MASK_FROM + (hash >>> 15 & 0x7FFF) % MASK_BITS;

	static function ready(el:Element) {
		var tag = @:privateAccess el.tag;
		var m = bits(tag > 0 ? CssBloom.TAG_HASHES[tag] : CssHash.of(el.localName));
		for (t in el._cachedClassTokens) m |= bits(CssHash.of(t));
		el._icState = el._icState & FLAGS | Element.IC_TOKENS_READY | m;
	}

	static function syncId(el:Element):Null<String> {
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (parallel) return el.getAttributeNS(null, "id");
		#end
		el.syncIdClass();
		return el._cachedId;
	}

	static function syncClass(el:Element):Null<String> {
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (parallel) return el.getAttributeNS(null, "class");
		#end
		el.syncIdClass();
		return el._cachedClass;
	}

	// (its class lowercased: quirks mode's matching)
	public static function classLower(el:Element):Null<String> {
		var cls = className(el);
		if (cls == null) return null;
		return (el._icState & (Element.IC_DIRTY | Element.IC_CLASS_LOWER)) == Element.IC_CLASS_LOWER ? cls : Css.lower(cls);
	}

	// Fast case-sensitive class membership check (standards mode).
	public static inline function hasClass(el:Element, cls:String, name:String):Bool {
		var st = el._icState;
		return if ((st & (Element.IC_DIRTY | Element.IC_SINGLE_CLASS)) == Element.IC_SINGLE_CLASS) cls == name
			else hasClassMulti(el, cls, name);
	}

	static function hasClassMulti(el:Element, cls:String, name:String):Bool {
		if ((el._icState & (Element.IC_DIRTY | Element.IC_TOKENS_READY)) == Element.IC_TOKENS_READY) {
			var toks = el._cachedClassTokens;
			if (toks == null) return false;
			var i = 0, n = toks.length;
			while (i < n) {
				if (toks[i] == name) return true;
				i++;
			}
			return false;
		}
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (parallel) return includesExact(cls, name);
		#end
		prepareTokens(el);
		var toks = el._cachedClassTokens;
		if (toks == null) return false;
		var i = 0, n = toks.length;
		while (i < n) {
			if (toks[i] == name) return true;
			i++;
		}
		return false;
	}

	// Fast ASCII case-insensitive class membership check (quirks mode).
	public static function hasClassCI(el:Element, cls:String, name:String):Bool {
		var st = el._icState;
		if ((st & (Element.IC_DIRTY | Element.IC_SINGLE_CLASS)) == Element.IC_SINGLE_CLASS) {
			return eqAsciiCI(cls, name);
		}
		var lowerName = Css.lower(name);
		var toks = tokens(el);
		var i = 0, n = toks.length;
		while (i < n) {
			if (toks[i] == lowerName) return true;
			i++;
		}
		return false;
	}

	// its classes, each once, lowercased (the rule index's buckets)
	public static function tokens(el:Element):Array<String> {
		var cls = className(el);
		if (cls == null || cls.length == 0) return EMPTY;
		var st = el._icState;
		if ((st & (Element.IC_DIRTY | Element.IC_TOKENS_READY)) == Element.IC_TOKENS_READY) {
			return el._cachedClassLowerTokens ?? EMPTY;
		}
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (parallel) return splitLower(cls);
		#end
		prepareTokens(el);
		return el._cachedClassLowerTokens ?? EMPTY;
	}

	// Pre-populate exact and lowercased token lists on the main thread (never called from worker threads).
	@:allow(helder.engine.css) static function prepareTokens(el:Element) {
		if ((el._icState & Element.IC_DIRTY) != 0) el.syncIdClass();
		var cls = el._cachedClass;
		if (cls == null || cls.length == 0) {
			el._cachedClassTokens = EMPTY;
			el._cachedClassLowerTokens = EMPTY;
			ready(el);
			return;
		}
		var isLower = (el._icState & Element.IC_CLASS_LOWER) != 0;
		if ((el._icState & Element.IC_SINGLE_CLASS) != 0) {
			var exact = [cls];
			el._cachedClassTokens = exact;
			el._cachedClassLowerTokens = isLower ? exact : [Css.lower(cls)];
			ready(el);
			return;
		}
		var exact:Array<String> = [];
		var lower:Array<String> = isLower ? exact : [];
		var n = cls.length, i = 0;
		while (i < n) {
			while (i < n && space(cls.fastCodeAt(i)))
				i++;
			var start = i;
			while (i < n && !space(cls.fastCodeAt(i)))
				i++;
			if (i == start) continue;
			var tok = cls.substring(start, i);
			if (!contains(exact, tok)) exact.push(tok);
			if (!isLower) {
				var lk = Css.lower(tok);
				if (!contains(lower, lk)) lower.push(lk);
			}
		}
		el._cachedClassTokens = exact.length == 0 ? EMPTY : exact;
		el._cachedClassLowerTokens = isLower ? el._cachedClassTokens : (lower.length == 0 ? EMPTY : lower);
		ready(el);
	}

	// Fill caller-owned scratch array with distinct lowercased class tokens without allocating an Array (for CssParallel workers).
	@:allow(helder.engine.css) static function fillLowerTokens(cls:String, isLower:Bool, out:Array<String>) {
		out.resize(0);
		var n = cls.length, i = 0;
		while (i < n) {
			while (i < n && space(cls.fastCodeAt(i)))
				i++;
			var start = i;
			while (i < n && !space(cls.fastCodeAt(i)))
				i++;
			if (i == start) continue;
			var tok = cls.substring(start, i);
			var key = isLower ? tok : Css.lower(tok);
			if (!contains(out, key)) out.push(key);
		}
	}

	static function splitLower(cls:String):Array<String> {
		var t:Array<String> = [];
		fillLowerTokens(cls, false, t);
		return t;
	}

	static function includesExact(list:String, token:String):Bool {
		var n = list.length, m = token.length;
		if (m == 0 || m > n) return false;
		if (n == m) return list == token;
		var k = 0;
		while (k < n) {
			while (k < n && space(list.fastCodeAt(k)))
				k++;
			var from = k;
			while (k < n && !space(list.fastCodeAt(k)))
				k++;
			if (k - from == m) {
				var i = 0;
				while (i < m && list.fastCodeAt(from + i) == token.fastCodeAt(i))
					i++;
				if (i == m) return true;
			}
		}
		return false;
	}

	static function contains(arr:Array<String>, v:String):Bool {
		var i = 0, n = arr.length;
		while (i < n) {
			if (arr[i] == v) return true;
			i++;
		}
		return false;
	}

	public static function eqAsciiCI(a:String, b:String):Bool {
		var n = a.length;
		if (n != b.length) return false;
		var i = 0;
		while (i < n) {
			var ca = a.fastCodeAt(i);
			var cb = b.fastCodeAt(i);
			if (ca != cb) {
				if (ca <= 90 && ca >= 65) ca += 32;
				if (cb <= 90 && cb >= 65) cb += 32;
				if (ca != cb) return false;
			}
			i++;
		}
		return true;
	}

	static inline function space(c:Int):Bool
		return c <= 32 && (c == 32 || c == 9 || c == 10 || c == 13 || c == 12);
}
