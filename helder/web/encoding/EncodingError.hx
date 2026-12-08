package helder.web.encoding;

// Typed error raised by TextDecoder on unknown/unsupported encoding labels
// (RangeError) or fatal decoding failures (TypeError).
class EncodingError {
	public final name:String;
	public final message:String;

	public function new(name:String, message:String) {
		this.name = name;
		this.message = message;
	}

	public static inline function rangeError(message:String):EncodingError
		return new EncodingError("RangeError", message);

	public static inline function typeError(message:String):EncodingError
		return new EncodingError("TypeError", message);

	public function toString():String
		return name + ": " + message;
}
