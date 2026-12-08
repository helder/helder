package helder.web.crypto;

// Errors thrown by Web Crypto operations (W3C Web Cryptography API), matching
// DOMException's names and legacy codes without depending on helder.engine.dom.
@:typescript
class CryptoError extends haxe.Exception {
	public final name:String;
	public var code(get, never):Int;

	public function new(message = "", name = "OperationError") {
		super(message);
		this.name = name;
	}

	function get_code():Int
		return switch name {
			case "NotSupportedError": 9;
			case "InvalidStateError": 11;
			case "SyntaxError": 12;
			case "InvalidAccessError": 15;
			case "TypeMismatchError": 17;
			case "QuotaExceededError": 22;
			case _: 0;
		}

	@:noCompletion public static inline function notSupported(message = "The algorithm is not supported"):CryptoError
		return new CryptoError(message, "NotSupportedError");

	@:noCompletion public static inline function dataError(message = "Data provided to an operation does not meet requirements"):CryptoError
		return new CryptoError(message, "DataError");

	@:noCompletion public static inline function invalidAccess(message = "The key is not authorized for this operation"):CryptoError
		return new CryptoError(message, "InvalidAccessError");

	@:noCompletion public static inline function operationError(message = "The operation failed for an operation-specific reason"):CryptoError
		return new CryptoError(message, "OperationError");

	@:noCompletion public static inline function syntaxError(message = "Invalid syntax"):CryptoError
		return new CryptoError(message, "SyntaxError");

	@:noCompletion public static inline function quotaExceeded(message = "The quota has been exceeded"):CryptoError
		return new CryptoError(message, "QuotaExceededError");

	@:noCompletion public static inline function typeMismatch(message = "Type mismatch"):CryptoError
		return new CryptoError(message, "TypeMismatchError");

	@:noCompletion public static inline function typeError(message = "Invalid type"):CryptoError
		return new CryptoError(message, "TypeError");

	override function toString():String
		return '$name: $message';
}
