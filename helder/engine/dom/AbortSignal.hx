package helder.engine.dom;

// The DOM's AbortSignal (dom.spec.whatwg.org, 3.2): aborted once, its
// algorithms run, then its abort event.
@:allow(helder.engine.dom)
class AbortSignal extends EventTarget implements helder.web.fetch.Abortable {
	public var aborted(get, never):Bool;
	public var reason(default, null):Dynamic = null;

	var done = false;
	var algorithms:Array<() -> Void> = [];
	// (any()'s: the signals this one follows, and those following it)
	var sources:Array<AbortSignal> = [];
	var dependents:Array<AbortSignal> = [];

	function new() {
		super();
	}

	// (what an abort without a reason gives: the bindings' AbortError)
	@:noCompletion public static var abortError:() -> Dynamic = () -> new DOMException("signal is aborted without reason", "AbortError");

	public static function abort(?reason:Dynamic, ?useDefault:Bool):AbortSignal {
		var s = new AbortSignal();
		s.done = true;
		s.reason = (useDefault == true || (useDefault == null && reason == null)) ? abortError() : reason;
		return s;
	}

	public static function any(signals:Array<AbortSignal>):AbortSignal {
		var s = new AbortSignal();
		for (x in signals)
			if (x.aborted) {
				s.done = true;
				s.reason = x.reason;
				return s;
			}
		for (x in signals) {
			var from = x.sources.length > 0 ? x.sources : [x];
			for (f in from)
				if (s.sources.indexOf(f) < 0) {
					s.sources.push(f);
					f.dependents.push(s);
				}
		}
		return s;
	}

	function get_aborted():Bool
		return done;

	public function throwIfAborted()
		if (done) throw reason;

	@:noCompletion public function signalAbort(?reason:Dynamic, ?useDefault:Bool) {
		if (done) return;
		done = true;
		this.reason = (useDefault == true || (useDefault == null && reason == null)) ? abortError() : reason;
		var follow = [for (d in dependents) if (!d.done) d];
		for (d in follow) {
			d.done = true;
			d.reason = this.reason;
		}
		runAbort();
		for (d in follow) d.runAbort();
	}

	@:noCompletion public function onAbort(step:() -> Void):() -> Void {
		if (done) {
			step();
			return () -> {};
		}
		algorithms.push(step);
		return () -> algorithms.remove(step);
	}

	function runAbort() {
		var steps = algorithms;
		algorithms = [];
		for (a in steps) a();
		var e = new Event("abort");
		e.isTrusted = true;
		dispatch(e);
	}
}
