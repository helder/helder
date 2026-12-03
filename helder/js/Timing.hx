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

// User Timing (W3C, level 3) on performance: mark and measure, their
// entries (PerformanceMark, PerformanceMeasure, PerformanceEntry) in the
// performance timeline's buffer, getEntries, getEntriesByName and
// getEntriesByType in start time order, clearMarks and clearMeasures.
// A mark's detail is structured-cloned; a measure's ends a mark's name or
// a time, as its options or its arguments give them.
@:access(helder.js.Builtins)
@:access(helder.js.Globals)
class Timing {
	static final entries:Array<JsEntry> = [];
	static var markProto:JsObject;
	static var measureProto:JsObject;
	// (the navigation timing's names: no mark is called one)
	static final RESERVED = ["navigationStart", "unloadEventStart", "unloadEventEnd", "redirectStart", "redirectEnd", "fetchStart", "domainLookupStart",
		"domainLookupEnd", "connectStart", "connectEnd", "secureConnectionStart", "requestStart", "responseStart", "responseEnd", "domLoading",
		"domInteractive", "domContentLoadedEventStart", "domContentLoadedEventEnd", "domComplete", "loadEventStart", "loadEventEnd"];

	public static function setup(performance:JsObject, now:Void->Float) {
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

		Builtins.method(performance, "mark", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'mark' on 'Performance': 1 argument required, but only 0 present.");
			var m = mark(markProto, Seed.text(a[0]), arg(a, 1), now);
			entries.push(m);
			return m;
		});
		Builtins.method(performance, "measure", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'measure' on 'Performance': 1 argument required, but only 0 present.");
			var m = measure(Seed.text(a[0]), arg(a, 1), arg(a, 2), now);
			entries.push(m);
			return m;
		});
		Builtins.method(performance, "getEntries", 0, (_, _, _) -> list(e -> true));
		Builtins.method(performance, "getEntriesByType", 1, (_, a, _) -> {
			var type = Seed.text(arg(a, 0));
			return list(e -> e.type == type);
		});
		Builtins.method(performance, "getEntriesByName", 1, (_, a, _) -> {
			var name = Seed.text(arg(a, 0)), type = arg(a, 1) == undef() ? null : Seed.text(a[1]);
			return list(e -> e.name == name && (type == null || e.type == type));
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

	// (the buffer's entries a filter keeps, by start time, stable)
	static function list(keep:JsEntry->Bool):Dynamic {
		var out = entries.filter(keep);
		haxe.ds.ArraySort.sort(out, (a, b) -> a.start < b.start ? -1 : a.start > b.start ? 1 : 0);
		return array(cast out);
	}

	static function mark(proto:JsObject, name:String, options:Dynamic, now:Void->Float):JsEntry {
		if (RESERVED.contains(name)) return syntax("'" + name + "' is part of the PerformanceTiming interface, and cannot be used as a mark name.");
		var start = now(), detail:Dynamic = null;
		if (options != undef() && options != null) {
			var s = getNamed(options, "startTime");
			if (s != undef()) {
				start = Seed.numeric(s);
				if (start < 0) return error("TypeError", "'" + name + "' cannot have a negative start time.");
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
		var end = if (endMark != undef()) time(endMark) else if (opt("end") != undef()) time(opt("end")) else if (opt("start") != undef()
			&& opt("duration") != undef()) time(opt("start")) + Seed.numeric(opt("duration")) else now();
		var start = if (opt("start") != undef()) time(opt("start")) else if (opt("duration") != undef() && opt("end") != undef()) end
			- Seed.numeric(opt("duration")) else if (first != undef() && first != null && !isObject(first)) time(first) else 0.0;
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

	// (a DOMException's SyntaxError where the DOM is installed, else ECMAScript's)
	static function syntax(message:String):Dynamic {
		var c = Builtins.globals.get("DOMException");
		if (c == null) return error("SyntaxError", message);
		throw construct(c, [message, "SyntaxError"], c);
	}

	// (a mark's name: its last mark's start; a number: itself, not negative)
	static function time(v:Dynamic):Float {
		if (Std.isOfType(v, String)) {
			var name:String = v;
			var i = entries.length;
			while (--i >= 0) if (entries[i].type == "mark" && entries[i].name == name) return entries[i].start;
			if (RESERVED.contains(name)) return 0;
			return syntax("Failed to execute 'measure' on 'Performance': The mark '" + name + "' does not exist.");
		}
		var t = Seed.numeric(v);
		if (t < 0) return error("TypeError", "Failed to execute 'measure' on 'Performance': '" + t + "' is a negative time.");
		return t;
	}
}
