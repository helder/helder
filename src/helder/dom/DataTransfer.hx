package helder.dom;

// HTML's DataTransfer, its data store's strings by format (text/plain,
// text/html...): what a copy, cut or paste carries (ClipboardEvent), and
// drag and drop's later
class DataTransfer {
	public var dropEffect = "none";
	public var effectAllowed = "uninitialized";
	public var types(get, never):Array<String>;
	// (a script's object for this one: helder.typescript's bindings)
	@:noCompletion public var script:Null<Any> = null;

	final data:Array<{type:String, value:String}> = [];

	public function new() {}

	function get_types():Array<String>
		return [for (d in data) d.type];

	static function normal(format:String):String {
		var f = format.toLowerCase();
		return f == "text" ? "text/plain" : f == "url" ? "text/uri-list" : f;
	}

	public function getData(format:String):String {
		var f = normal(format);
		for (d in data) if (d.type == f) return d.value;
		return "";
	}

	public function setData(format:String, value:String) {
		var f = normal(format);
		for (d in data) if (d.type == f) {
			d.value = value;
			return;
		}
		data.push({type: f, value: value});
	}

	public function clearData(?format:String) {
		if (format == null) data.resize(0);
		else {
			var f = normal(format);
			for (d in data.copy()) if (d.type == f) data.remove(d);
		}
	}
}
