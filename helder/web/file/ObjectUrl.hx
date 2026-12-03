package helder.web.file;

// W3C File API §7: in-memory Blob URL store (blob:<origin>/<uuid>).
@:typescript
class ObjectUrl {
	static final store = new Map<String, Blob>();
	static var seq:Int = 0;

	public static function create(blob:Blob, ?origin:String):String {
		var orig = origin != null && origin != "" ? origin : "null";
		var url = 'blob:$orig/${uuidV4()}';
		store.set(url, blob);
		return url;
	}

	public static function revoke(url:String):Void {
		if (url == null || url == "") return;
		store.remove(stripFragment(url));
	}

	public static function resolve(url:String):Null<Blob> {
		if (url == null || url == "") return null;
		return store.get(stripFragment(url));
	}

	@:noCompletion public static function clear():Void
		store.clear();

	static function stripFragment(url:String):String {
		var hash = url.indexOf("#");
		return hash >= 0 ? url.substr(0, hash) : url;
	}

	static function uuidV4():String {
		seq++;
		var bytes = new Array<Int>();
		for (i in 0...16) {
			var r = Std.int(Math.random() * 256) ^ ((seq * 31 + i * 17) & 0xFF);
			bytes.push(r & 0xFF);
		}
		bytes[6] = (bytes[6] & 0x0F) | 0x40;
		bytes[8] = (bytes[8] & 0x3F) | 0x80;
		var hex = "0123456789abcdef";
		var buf = new StringBuf();
		for (i in 0...16) {
			if (i == 4 || i == 6 || i == 8 || i == 10) buf.addChar('-'.code);
			var b = bytes[i];
			buf.addChar(StringTools.fastCodeAt(hex, (b >> 4) & 0xF));
			buf.addChar(StringTools.fastCodeAt(hex, b & 0xF));
		}
		return buf.toString();
	}
}
