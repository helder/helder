package helder.js;

import helder.js.Lib.*;
import helder.js.Values;

private class JsEntry extends JsObject {
	public final name:String;
	public final type:String;
	public final start:Float;
	public final duration:Float;
	public final detail:Dynamic;

	public function new(proto:JsObject, name, type, start, duration, detail) {
		super(proto);
		this.name = name;
		this.type = type;
		this.start = start;
		this.duration = duration;
		this.detail = detail;
	}
}

private class JsObserver extends JsObject {
	public final callback:Dynamic;
	public var types:Array<String> = [];
	public var buffer:Array<JsEntry> = [];
	public var scheduled:Bool = false;

	public function new(proto:JsObject, callback:Dynamic) {
		super(proto);
		this.callback = callback;
	}
}

private class JsEntryList extends JsObject {
	public final items:Array<JsEntry>;

	public function new(proto:JsObject, items:Array<JsEntry>) {
		super(proto);
		this.items = items;
	}
}

// User Timing (W3C, level 3) on performance: mark and measure, their
// entries (PerformanceMark, PerformanceMeasure, PerformanceEntry) in the
// performance timeline's buffer, getEntries, getEntriesByName and
// getEntriesByType in start time order, clearMarks and clearMeasures,
// PerformanceObserver and Navigation Timing Level 1's performance.timing.
// A mark's detail is structured-cloned; a measure's ends a mark's name or
// a time, as its options or its arguments give them.
@:access(helder.js.Builtins)
@:access(helder.js.Globals)
class Timing {
	static final entries:Array<JsEntry> = [];
	static final observers:Array<JsObserver> = [];
	static var markProto:JsObject;
	static var measureProto:JsObject;
	static var entryListProto:JsObject;
	// (the navigation timing's names: no mark is called one)
	static final NONZERO_TIMING = ["navigationStart", "fetchStart", "domainLookupStart", "domainLookupEnd", "connectStart", "connectEnd", "requestStart",
		"responseStart", "responseEnd", "domLoading"];
	static final ZERO_TIMING = ["unloadEventStart", "unloadEventEnd", "redirectStart", "redirectEnd", "secureConnectionStart", "domInteractive",
		"domContentLoadedEventStart", "domContentLoadedEventEnd", "domComplete", "loadEventStart", "loadEventEnd"];
	static final RESERVED = ["navigationStart", "unloadEventStart", "unloadEventEnd", "redirectStart", "redirectEnd", "fetchStart", "domainLookupStart",
		"domainLookupEnd", "connectStart", "connectEnd", "secureConnectionStart", "requestStart", "responseStart", "responseEnd", "domLoading",
		"domInteractive", "domContentLoadedEventStart", "domContentLoadedEventEnd", "domComplete", "loadEventStart", "loadEventEnd"];
	static final SUPPORTED = ["mark", "measure"];

	public static function setup(performance:JsObject, now:Void->Float) {
		var origin = Math.floor(Date.now().getTime() - now());
		var entry = new JsObject(Builtins.ObjectProto);
		Builtins.constructor("PerformanceEntry", 0, entry, (_, _, _) -> error("TypeError", "Illegal constructor"));
		entry.setOwn(Symbols.toStringTag, "PerformanceEntry", Attr.HIDDEN | Attr.READONLY);
		inline function e(t:Dynamic):JsEntry {
			if (!Std.isOfType(t, JsEntry)) error("TypeError", "Illegal invocation");
			return t;
		}
		Builtins.getter(entry, "name", t -> e(t).name);
		Builtins.getter(entry, "entryType", t -> e(t).type);
		Builtins.getter(entry, "startTime", t -> e(t).start);
		Builtins.getter(entry, "duration", t -> e(t).duration);
		Builtins.method(entry, "toJSON", 0, (t, _, _) -> {
			var x = e(t);
			return object(["name", "entryType", "startTime", "duration"], [x.name, x.type, x.start, x.duration]);
		});
		markProto = new JsObject(entry);
		var markCtor = Builtins.constructor("PerformanceMark", 1, markProto, (_, a, nt) -> {
			if (nt == undef()) return error("TypeError", "Failed to construct 'PerformanceMark': Please use the 'new' operator.");
			if (a.length < 1) return error("TypeError", "Failed to construct 'PerformanceMark': 1 argument required, but only 0 present.");
			return mark(protoFrom(nt, markProto), Seed.text(a[0]), arg(a, 1), now);
		});
		markCtor.reproto(Builtins.globals.get("PerformanceEntry"));
		markProto.setOwn(Symbols.toStringTag, "PerformanceMark", Attr.HIDDEN | Attr.READONLY);
		Builtins.getter(markProto, "detail", t -> e(t).detail);
		measureProto = new JsObject(entry);
		var measureCtor = Builtins.constructor("PerformanceMeasure", 0, measureProto, (_, _, _) -> error("TypeError", "Illegal constructor"));
		measureCtor.reproto(Builtins.globals.get("PerformanceEntry"));
		measureProto.setOwn(Symbols.toStringTag, "PerformanceMeasure", Attr.HIDDEN | Attr.READONLY);
		Builtins.getter(measureProto, "detail", t -> e(t).detail);

		// PerformanceObserverEntryList
		entryListProto = new JsObject(Builtins.ObjectProto);
		Builtins.constructor("PerformanceObserverEntryList", 0, entryListProto, (_, _, _) -> error("TypeError", "Illegal constructor"));
		entryListProto.setOwn(Symbols.toStringTag, "PerformanceObserverEntryList", Attr.HIDDEN | Attr.READONLY);
		inline function el(t:Dynamic):JsEntryList {
			if (!Std.isOfType(t, JsEntryList)) error("TypeError", "Illegal invocation");
			return t;
		}
		Builtins.method(entryListProto, "getEntries", 0, (t, _, _) -> filterList(el(t).items, _ -> true));
		Builtins.method(entryListProto, "getEntriesByType", 1, (t, a, _) -> {
			var type = Seed.text(arg(a, 0));
			return filterList(el(t).items, x -> x.type == type);
		});
		Builtins.method(entryListProto, "getEntriesByName", 1, (t, a, _) -> {
			var name = Seed.text(arg(a, 0)), type = arg(a, 1) == undef() ? null : Seed.text(a[1]);
			return filterList(el(t).items, x -> x.name == name && (type == null || x.type == type));
		});

		// PerformanceObserver
		var obsProto = new JsObject(Builtins.ObjectProto);
		var obsCtor = Builtins.constructor("PerformanceObserver", 1, obsProto, (_, a, nt) -> {
			if (nt == undef()) return error("TypeError", "Failed to construct 'PerformanceObserver': Please use the 'new' operator.");
			if (a.length < 1 || !isCallable(a[0])) return error("TypeError", "Failed to construct 'PerformanceObserver': parameter 1 is not of type 'Function'.");
			return new JsObserver(protoFrom(nt, obsProto), a[0]);
		});
		obsProto.setOwn(Symbols.toStringTag, "PerformanceObserver", Attr.HIDDEN | Attr.READONLY);
		var supportedArr:JsObject = array([for (s in SUPPORTED) (s : Dynamic)]);
		supportedArr.extensible = false;
		Builtins.getter(obsCtor, "supportedEntryTypes", _ -> supportedArr);
		inline function obs(t:Dynamic):JsObserver {
			if (!Std.isOfType(t, JsObserver)) error("TypeError", "Illegal invocation");
			return t;
		}
		Builtins.method(obsProto, "observe", 1, (t, a, _) -> {
			var o = obs(t);
			var opts = arg(a, 0);
			if (opts == undef() || opts == null || !isObject(opts)) return error("TypeError", "Failed to execute 'observe' on 'PerformanceObserver': options must be an object.");
			var entryTypes = getNamed(opts, "entryTypes");
			var singleType = getNamed(opts, "type");
			if (entryTypes != undef() && singleType != undef())
				return error("TypeError", "Failed to execute 'observe' on 'PerformanceObserver': cannot specify both 'entryTypes' and 'type'.");
			if (entryTypes != undef()) {
				var buffered = getNamed(opts, "buffered");
				if (buffered != undef())
					return error("TypeError", "Failed to execute 'observe' on 'PerformanceObserver': cannot specify 'buffered' with 'entryTypes'.");
				var list:Array<String> = [];
				var len = Std.int(Seed.numeric(getNamed(entryTypes, "length")));
				for (i in 0...len) {
					var s = Seed.text(get(entryTypes, i));
					if (SUPPORTED.contains(s) && !list.contains(s)) list.push(s);
				}
				o.types = list;
				if (list.length > 0 && !observers.contains(o)) observers.push(o);
			} else if (singleType != undef()) {
				var s = Seed.text(singleType);
				if (SUPPORTED.contains(s)) {
					if (!o.types.contains(s)) o.types.push(s);
					if (!observers.contains(o)) observers.push(o);
					if (Seed.truth(getNamed(opts, "buffered"))) {
						for (x in entries) if (x.type == s) queueObserver(o, x);
					}
				}
			} else {
				return error("TypeError", "Failed to execute 'observe' on 'PerformanceObserver': must specify 'entryTypes' or 'type'.");
			}
			return undef();
		});
		Builtins.method(obsProto, "disconnect", 0, (t, _, _) -> {
			var o = obs(t);
			observers.remove(o);
			o.types = [];
			o.buffer = [];
			return undef();
		});
		Builtins.method(obsProto, "takeRecords", 0, (t, _, _) -> {
			var o = obs(t);
			var out = o.buffer.copy();
			o.buffer = [];
			return array(cast out);
		});

		// PerformanceTiming (Navigation Timing Level 1)
		var timingProto = new JsObject(Builtins.ObjectProto);
		Builtins.constructor("PerformanceTiming", 0, timingProto, (_, _, _) -> error("TypeError", "Illegal constructor"));
		timingProto.setOwn(Symbols.toStringTag, "PerformanceTiming", Attr.HIDDEN | Attr.READONLY);
		var timingObj = new JsObject(timingProto);
		for (k in NONZERO_TIMING) timingObj.setOwn(k, (origin : Float), Attr.READONLY);
		for (k in ZERO_TIMING) timingObj.setOwn(k, 0.0, Attr.READONLY);
		Builtins.getter(performance, "timing", _ -> timingObj);

		Builtins.method(performance, "mark", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'mark' on 'Performance': 1 argument required, but only 0 present.");
			var m = mark(markProto, Seed.text(a[0]), arg(a, 1), now);
			entries.push(m);
			notify(m);
			return m;
		});
		Builtins.method(performance, "measure", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'measure' on 'Performance': 1 argument required, but only 0 present.");
			var m = measure(Seed.text(a[0]), arg(a, 1), arg(a, 2), now);
			entries.push(m);
			notify(m);
			return m;
		});
		Builtins.method(performance, "getEntries", 0, (_, _, _) -> filterList(entries, _ -> true));
		Builtins.method(performance, "getEntriesByType", 1, (_, a, _) -> {
			var type = Seed.text(arg(a, 0));
			return filterList(entries, e -> e.type == type);
		});
		Builtins.method(performance, "getEntriesByName", 1, (_, a, _) -> {
			var name = Seed.text(arg(a, 0)), type = arg(a, 1) == undef() ? null : Seed.text(a[1]);
			return filterList(entries, e -> e.name == name && (type == null || e.type == type));
		});
		for (kind in ["mark", "measure"]) Builtins.method(performance, kind == "mark" ? "clearMarks" : "clearMeasures", 0, (_, a, _) -> {
			var name = arg(a, 0) == undef() ? null : Seed.text(a[0]);
			var kept = entries.filter(e -> e.type != kind || name != null && e.name != name);
			entries.resize(0);
			for (e in kept) entries.push(e);
			return undef();
		});
		Builtins.getter(performance, "timeOrigin", t -> Date.now().getTime() - now());
		Builtins.method(performance, "toJSON", 0, (_, _, _) -> object(["timeOrigin"], [Date.now().getTime() - now()]));
	}

	static function notify(entry:JsEntry) {
		for (o in observers.copy()) if (o.types.contains(entry.type)) queueObserver(o, entry);
	}

	static function queueObserver(o:JsObserver, entry:JsEntry) {
		o.buffer.push(entry);
		if (!o.scheduled) {
			o.scheduled = true;
			Promises.enqueue(() -> {
				o.scheduled = false;
				if (o.buffer.length == 0) return;
				var records = o.buffer.copy();
				o.buffer = [];
				var list = new JsEntryList(entryListProto, records);
				call2(o.callback, o, list, o);
			});
		}
	}

	// (the buffer's entries a filter keeps, by start time, stable)
	static function filterList(src:Array<JsEntry>, keep:JsEntry->Bool):Dynamic {
		var out = src.filter(keep);
		haxe.ds.ArraySort.sort(out, (a, b) -> a.start < b.start ? -1 : a.start > b.start ? 1 : 0);
		return array(cast out);
	}

	static function mark(proto:JsObject, name:String, options:Dynamic, now:Void->Float):JsEntry {
		if (RESERVED.contains(name)) return domError("SyntaxError", "'" + name + "' is part of the PerformanceTiming interface, and cannot be used as a mark name.");
		var start = now(), detail:Dynamic = null;
		if (options != undef() && options != null) {
			if (!isObject(options)) return error("TypeError", "Failed to execute 'mark' on 'Performance': The provided value cannot be converted to a dictionary.");
			var s = getNamed(options, "startTime");
			if (s != undef()) {
				start = Seed.numeric(s);
				if (!Math.isFinite(start) || start < 0) return error("TypeError", "'" + name + "' cannot have a negative start time.");
			}
			var d = getNamed(options, "detail");
			if (d != undef()) detail = serialized(d);
		}
		return new JsEntry(proto, name, "mark", start, 0, detail);
	}

	static function measure(name:String, first:Dynamic, endMark:Dynamic, now:Void->Float):JsEntry {
		var options:Dynamic = null;
		if (isObject(first) && first != null) {
			options = first;
			var given = [for (k in ["start", "end", "duration", "detail"]) if (getNamed(first, k) != undef()) k];
			if (given.length > 0) {
				if (endMark != undef()) return error("TypeError", "If a non-empty PerformanceMeasureOptions object was passed, |end_mark| must not be passed.");
				if (!given.contains("start") && !given.contains("end")) return error("TypeError", "If a non-empty PerformanceMeasureOptions object was passed, at least one of its 'start' or 'end' properties must be present.");
				if (given.contains("start") && given.contains("end") && given.contains("duration")) return error("TypeError", "If a non-empty PerformanceMeasureOptions object was passed, it must not have all of its 'start', 'duration', and 'end' properties defined");
			} else options = null;
		}
		inline function opt(k:String):Dynamic
			return options == null ? undef() : getNamed(options, k);
		var end = if (endMark != undef()) time(endMark, false) else if (opt("end") != undef()) time(opt("end"), true) else if (opt("start") != undef()
			&& opt("duration") != undef()) time(opt("start"), true) + Seed.numeric(opt("duration")) else now();
		var start = if (opt("start") != undef()) time(opt("start"), true) else if (opt("duration") != undef() && opt("end") != undef()) end
			- Seed.numeric(opt("duration")) else if (first != undef() && first != null && !isObject(first)) time(first, false) else 0.0;
		var d = opt("detail");
		return new JsEntry(measureProto, name, "measure", start, end - start, d == undef() || d == null ? null : serialized(d));
	}

	// (a detail structured-cloned; one that cannot be a DOMException's DataCloneError where the DOM is installed)
	static function serialized(v:Dynamic):Dynamic {
		try {
			return Globals.clone(v, new haxe.ds.ObjectMap());
		} catch (e:Dynamic) {
			var c = Builtins.globals.get("DOMException");
			if (c == null) throw e;
			throw construct(c, ["The detail cannot be structured-cloned.", "DataCloneError"], c);
		}
	}

	// (a DOMException where the DOM is installed, else ECMAScript's error)
	static function domError(kind:String, message:String):Dynamic {
		var c = Builtins.globals.get("DOMException");
		if (c == null) return error(kind == "SyntaxError" ? "SyntaxError" : "Error", message);
		throw construct(c, [message, kind], c);
	}

	// (a mark's name: its last mark's start; a number when allowed: itself, not negative)
	static function time(v:Dynamic, allowNumber:Bool):Float {
		if (!allowNumber || Std.isOfType(v, String)) {
			var name:String = Seed.text(v);
			var i = entries.length;
			while (--i >= 0) if (entries[i].type == "mark" && entries[i].name == name) return entries[i].start;
			if (ZERO_TIMING.contains(name))
				return domError("InvalidAccessError", "Failed to execute 'measure' on 'Performance': The mark '" + name + "' is not available.");
			if (RESERVED.contains(name)) return 0;
			return domError("SyntaxError", "Failed to execute 'measure' on 'Performance': The mark '" + name + "' does not exist.");
		}
		var t = Seed.numeric(v);
		if (!Math.isFinite(t) || t < 0) return error("TypeError", "Failed to execute 'measure' on 'Performance': '" + t + "' is a negative time.");
		return t;
	}
}
