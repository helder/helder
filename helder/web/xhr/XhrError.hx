package helder.web.xhr;

import haxe.Exception;

// Errors thrown by XMLHttpRequest and FormData operations, carrying the
// standard DOMException name and legacy numeric code (or TypeError).
@:typescript
class XhrError extends Exception {
	public final name:String;
	public final code:Int;

	public function new(name:String, message:String, code = 0) {
		super(message);
		this.name = name;
		this.code = code;
	}

	public static inline function invalidState(message:String):XhrError
		return new XhrError("InvalidStateError", message, 11);

	public static inline function syntax(message:String):XhrError
		return new XhrError("SyntaxError", message, 12);

	public static inline function invalidAccess(message:String):XhrError
		return new XhrError("InvalidAccessError", message, 15);

	public static inline function security(message:String):XhrError
		return new XhrError("SecurityError", message, 18);

	public static inline function network(message:String):XhrError
		return new XhrError("NetworkError", message, 19);

	public static inline function abort(message:String):XhrError
		return new XhrError("AbortError", message, 20);

	public static inline function timeout(message:String):XhrError
		return new XhrError("TimeoutError", message, 23);

	public static inline function typeError(message:String):XhrError
		return new XhrError("TypeError", message, 0);

	override public function toString():String
		return '$name: $message';
}
