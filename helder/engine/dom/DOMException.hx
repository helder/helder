package helder.engine.dom;

// The DOM's DOMException: name is the error's kind as the spec names it
// ("HierarchyRequestError", "NotFoundError", "InvalidCharacterError",
// "NamespaceError", "InUseAttributeError", "IndexSizeError",
// "NotSupportedError", "SyntaxError", "NoModificationAllowedError").
class DOMException extends haxe.Exception {
	public final name:String;
	public var code(get, never):Int;

	public function new(message = "", name = "Error") {
		super(message);
		this.name = name;
	}

	// (the legacy codes, for the names that have one: WebIDL's table)
	function get_code():Int
		return switch name {
			case "IndexSizeError": 1;
			case "HierarchyRequestError": 3;
			case "WrongDocumentError": 4;
			case "InvalidCharacterError": 5;
			case "NoModificationAllowedError": 7;
			case "NotFoundError": 8;
			case "NotSupportedError": 9;
			case "InUseAttributeError": 10;
			case "InvalidStateError": 11;
			case "SyntaxError": 12;
			case "InvalidModificationError": 13;
			case "NamespaceError": 14;
			case "InvalidAccessError": 15;
			case "TypeMismatchError": 17;
			case "SecurityError": 18;
			case "NetworkError": 19;
			case "AbortError": 20;
			case "URLMismatchError": 21;
			case "QuotaExceededError": 22;
			case "TimeoutError": 23;
			case "InvalidNodeTypeError": 24;
			case "DataCloneError": 25;
			case _: 0;
		}

	override function toString():String
		return '$name: $message';
}
