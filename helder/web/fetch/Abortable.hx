package helder.web.fetch;

import haxe.Exception;

// The kind of error a Fetch operation throws, mapped to JS error types
// (TypeError, RangeError, SyntaxError, AbortError / abort reason) by WebBind.
enum abstract FetchErrorKind(String) to String {
	var Type = "TypeError";
	var Range = "RangeError";
	var Syntax = "SyntaxError";
	var Abort = "AbortError";
}

// A cancellation signal Fetch accepts: helder.engine.dom.AbortSignal implements
// this interface without helder.web importing helder.engine; Haxe callers
// without DOM can use AbortSource.
@:typescript
interface Abortable {
	public var aborted(get, never):Bool;
	public var reason(default, null):Dynamic;
	@:noCompletion public function onAbort(step:() -> Void):() -> Void;
}

// A lightweight standalone abort signal for Haxe callers of Fetch.fetch.
@:typescript
class AbortSource implements Abortable {
	public var aborted(get, never):Bool;
	public var reason(default, null):Dynamic = null;

	var done = false;
	var listeners:Array<() -> Void> = [];

	public function new() {}

	function get_aborted():Bool
		return done;

	public function abort(?reason:Dynamic):Void {
		if (done) return;
		done = true;
		this.reason = reason ?? FetchError.abort();
		var steps = listeners;
		listeners = [];
		for (step in steps)
			step();
	}

	@:noCompletion public function onAbort(step:() -> Void):() -> Void {
		if (done) {
			step();
			return () -> {};
		}
		listeners.push(step);
		return () -> listeners.remove(step);
	}
}

// Errors thrown by Headers, Request, Response, and Fetch.
@:typescript
class FetchError extends Exception {
	public final kind:FetchErrorKind;
	public final cause:Dynamic;

	public function new(kind:FetchErrorKind, message:String, ?cause:Dynamic) {
		super(message);
		this.kind = kind;
		this.cause = cause;
	}

	public static inline function typeError(message:String):FetchError
		return new FetchError(Type, message);

	public static inline function rangeError(message:String):FetchError
		return new FetchError(Range, message);

	public static inline function syntaxError(message:String):FetchError
		return new FetchError(Syntax, message);

	public static function abort(?reason:Dynamic):FetchError {
		var msg = reason == null ? "The operation was aborted." : Std.string(reason);
		return new FetchError(Abort, msg, reason);
	}
}
