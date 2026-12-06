package helder.engine.css;

import helder.core.css.Css;

import haxe.ds.Vector;
import helder.engine.dom.Element;

using StringTools;

// An element's id and class as matching reads them, kept for the last few
// elements while their document stays as it was (Document.version: any
// change to a child list or an attribute): a selector's every id and class
// test, each of the rule indexes' candidates and the Bloom filter read them,
// and a parsed element's attribute is a copy of its source at each read.
class CssReads {
	static final main = new CssReadsCache();
	#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
	static var parallel = false;
	static final tls = new sys.thread.Tls<CssReadsCache>();

	@:allow(helder.engine.css) static inline function enterParallel()
		parallel = true;

	@:allow(helder.engine.css) static inline function leaveParallel()
		parallel = false;
	#end

	static inline function cache():CssReadsCache {
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (parallel) {
			var c = tls.value;
			if (c == null) tls.value = c = new CssReadsCache();
			return c;
		}
		#end
		return main;
	}

	public static function id(el:Element):Null<String> {
		var c = cache();
		return c.ids[c.slot(el)];
	}

	public static function className(el:Element):Null<String> {
		var c = cache();
		return c.classes[c.slot(el)];
	}

	// (its class lowercased: quirks mode's matching)
	public static function classLower(el:Element):Null<String> {
		var c = cache(), k = c.slot(el), cls = c.classes[k];
		return cls == null ? null : c.lowers[k] ??= Css.lower(cls);
	}

	// its classes, each once, lowercased (the rule index's buckets)
	public static function tokens(el:Element):Array<String> {
		var c = cache(), k = c.slot(el);
		var t = c.tokenLists[k];
		if (t != null) return t;
		t = [];
		var cls = c.classes[k];
		if (cls != null) {
			var n = cls.length, i = 0;
			while (i < n) {
				while (i < n && space(cls.fastCodeAt(i)))
					i++;
				var start = i;
				while (i < n && !space(cls.fastCodeAt(i)))
					i++;
				if (i == start) continue;
				var key = Css.lower(cls.substring(start, i));
				if (!t.contains(key)) t.push(key);
			}
		}
		return c.tokenLists[k] = t;
	}

	static inline function space(c:Int):Bool
		return c == " ".code || c == "\t".code || c == "\n".code || c == "\r".code || c == 0x0C;
}

private class CssReadsCache {
	static inline var N = 8;
	public final els = new Vector<Null<Element>>(N);
	public final versions = new Vector<Int>(N);
	public final ids = new Vector<Null<String>>(N);
	public final classes = new Vector<Null<String>>(N);
	public final lowers = new Vector<Null<String>>(N);
	public final tokenLists = new Vector<Null<Array<String>>>(N);
	public var next = 0;

	public function new() {}

	public function slot(el:Element):Int {
		var d = el.ownerDocument, v = d == null ? -1 : @:privateAccess d.version;
		for (k in 0...N)
			if (els[k] == el && versions[k] == v) return k;
		var k = next;
		next = (next + 1) % N;
		els[k] = el;
		versions[k] = v;
		ids[k] = el.getAttributeNS(null, "id");
		classes[k] = el.getAttributeNS(null, "class");
		lowers[k] = null;
		tokenLists[k] = null;
		return k;
	}
}
